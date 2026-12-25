//! The playback position of one player, between and despite its reports.

const std = @import("std");
const Ms = @import("types").Ms;

/// A report this far from the estimate is a seek, not the coarseness of the player.
const seek_threshold: Ms = 350;
/// A moving report that trails the estimate by this much means playback stalled.
const stall_lag: Ms = 1500;
/// A new track that starts at least this far in may be on a session-long timeline.
const carried_min: Ms = 2000;
/// How close its first position must be to where the previous track's clock stood.
const carried_tolerance: Ms = 2000;

/// Every `now` is monotonic milliseconds. Reports are raw player positions.
pub const Clock = struct {
    /// The position at `at`, on the player's own timeline; null before the first report.
    anchor: ?Ms = null,
    at: Ms = 0,
    /// The latest report, to tell a repeated value from a new one.
    reported: Ms = 0,
    playing: bool = false,
    rate: f64 = 1,
    /// Where the current song starts on the player's timeline.
    offset: Ms = 0,

    /// Position within the song at `now`.
    pub fn position(self: Clock, now: Ms) ?Ms {
        const raw = self.running(now) orelse return null;
        return @max(0, raw - self.offset);
    }

    fn running(self: Clock, now: Ms) ?Ms {
        const anchor = self.anchor orelse return null;
        if (!self.playing) return anchor;
        const elapsed: f64 = @floatFromInt(@max(0, now - self.at));
        return anchor + @as(Ms, @intFromFloat(elapsed * self.rate));
    }

    fn rebase(self: *Clock, now: Ms) void {
        if (self.running(now)) |raw| self.anchor = raw;
        self.at = now;
    }

    pub fn setPlaying(self: *Clock, playing: bool, now: Ms) void {
        if (playing == self.playing) return;
        self.rebase(now);
        self.playing = playing;
    }

    /// MPRIS forbids a rate of zero, so it is ignored like any nonsense.
    pub fn setRate(self: *Clock, rate: f64, now: Ms) void {
        if (!(rate > 0 and rate <= 16) or rate == self.rate) return;
        self.rebase(now);
        self.rate = rate;
    }

    /// Takes a polled or announced position.
    pub fn sample(self: *Clock, report: Ms, now: Ms) void {
        const estimate = self.running(now) orelse return self.seek(report, now);
        const previous = self.reported;
        self.reported = report;
        if (self.playing) {
            // Coarse players repeat a value while audio runs on.
            if (report == previous) return;
            const went_back = report < previous - seek_threshold;
            if (report < estimate and !went_back and estimate - report < stall_lag) return;
        }
        self.anchor = report;
        self.at = now;
        self.dropStaleOffset(report);
    }

    /// Takes a position the player states it jumped to.
    pub fn seek(self: *Clock, report: Ms, now: Ms) void {
        self.anchor = report;
        self.reported = report;
        self.at = now;
        self.dropStaleOffset(report);
    }

    /// A position before the song's start proves the offset wrong: the report it
    /// came from still belonged to the previous track.
    fn dropStaleOffset(self: *Clock, report: Ms) void {
        if (report < self.offset - seek_threshold) self.offset = 0;
    }

    /// Takes the place in the song from a clock known to be right, so that this one
    /// still counts from there once the other is gone.
    pub fn alignTo(self: *Clock, true_position: Ms, now: Ms) void {
        const raw = self.running(now) orelse return;
        const ahead = raw - true_position;
        self.offset = if (ahead >= carried_min) ahead else 0;
    }

    /// Starts over for another song. A position that carries on from the previous
    /// one belongs to a player that counts the whole session, so it becomes the offset.
    pub fn newTrack(self: *Clock, report: ?Ms, now: Ms) void {
        const expected = self.running(now);
        self.offset = 0;
        self.anchor = null;
        const first = report orelse return;
        if (expected) |previous| {
            if (first >= carried_min and @abs(first - previous) <= carried_tolerance) self.offset = first;
        }
        self.seek(first, now);
    }
};

fn playingAt(position: Ms) Clock {
    var clock: Clock = .{ .playing = true };
    clock.seek(position, 0);
    return clock;
}

test "interpolates while playing and stays put while paused" {
    var clock = playingAt(10_000);
    try std.testing.expectEqual(11_234, clock.position(1234));
    clock.setPlaying(false, 2000);
    try std.testing.expectEqual(12_000, clock.position(9000));
    clock.setPlaying(true, 9000);
    try std.testing.expectEqual(12_500, clock.position(9500));
}

test "a repeated report neither freezes nor rolls back the clock" {
    var clock = playingAt(10_000);
    for ([_]Ms{ 500, 1000, 3000 }) |now| clock.sample(10_000, now);
    try std.testing.expectEqual(14_000, clock.position(4000));
}

test "a coarse report that trails the estimate is ignored" {
    var clock = playingAt(10_000);
    clock.sample(10_600, 1000);
    try std.testing.expectEqual(11_000, clock.position(1000));
}

test "a report ahead of the estimate is followed" {
    var clock = playingAt(10_000);
    clock.sample(11_100, 1000);
    try std.testing.expectEqual(11_100, clock.position(1000));
}

test "a backward seek and a stall are followed" {
    var seeked = playingAt(10_000);
    seeked.sample(9500, 100);
    try std.testing.expectEqual(9500, seeked.position(100));
    var stalled = playingAt(10_000);
    stalled.sample(10_100, 2000);
    try std.testing.expectEqual(10_100, stalled.position(2000));
}

test "the paused position is the player's, not the estimate" {
    var clock = playingAt(10_000);
    clock.setPlaying(false, 2400);
    clock.sample(10_200, 2400);
    try std.testing.expectEqual(10_200, clock.position(5000));
}

test "the rate scales interpolation and nonsense rates are ignored" {
    var clock = playingAt(0);
    clock.setRate(2, 1000);
    try std.testing.expectEqual(3000, clock.position(2000));
    for ([_]f64{ 0, -1, 100, std.math.nan(f64) }) |rate| clock.setRate(rate, 2000);
    try std.testing.expectEqual(5000, clock.position(3000));
}

test "a session-long position is counted from where the song starts" {
    var clock = playingAt(200_000);
    clock.newTrack(203_000, 3000);
    try std.testing.expectEqual(0, clock.position(3000));
    clock.sample(204_000, 4000);
    try std.testing.expectEqual(1000, clock.position(4000));
}

test "a stale position at a track change is dropped once the player rewinds" {
    var clock = playingAt(200_000);
    clock.newTrack(200_100, 100);
    clock.sample(400, 600);
    try std.testing.expectEqual(400, clock.position(600));
}

test "a track joined mid-way or started at zero has no offset" {
    var joined = playingAt(30_000);
    joined.newTrack(600_000, 100);
    try std.testing.expectEqual(600_000, joined.position(100));
    var started = playingAt(500);
    started.newTrack(1500, 1000);
    try std.testing.expectEqual(1500, started.position(1000));
}

test "a new track never keeps the old correction" {
    var clock = playingAt(200_000);
    clock.newTrack(200_000, 0);
    clock.newTrack(500_000, 0);
    try std.testing.expectEqual(500_000, clock.position(0));
    clock.newTrack(null, 0);
    try std.testing.expectEqual(null, clock.position(0));
}
