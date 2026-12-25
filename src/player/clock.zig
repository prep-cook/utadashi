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

/// A player whose position moves at each poll and then repeats this long has halted: a
/// browser that waits for data still says that it plays. It moved within 0.73 s otherwise.
const halt_wait: Ms = 1000;
/// How many polls in a row must have told a new position for that.
const lively: u8 = 4;
/// How near to the length of a pause a jump must be to be that pause.
const pause_tolerance: Ms = 250;

/// Every `now` is monotonic milliseconds. Reports are raw player positions.
pub const Clock = struct {
    /// The position at `at`, on the player's own timeline; null before the first report.
    anchor: ?Ms = null,
    at: Ms = 0,
    /// The latest report, to tell a repeated value from a new one.
    reported: Ms = 0,
    playing: bool = false,
    rate: f64 = 1,
    /// How many polls in a row told a new position, up to `lively`, and when the last did.
    moves: u8 = 0,
    moved_at: Ms = 0,
    /// The position stands although the player says that it plays.
    halted: bool = false,
    /// Where the current song starts on the player's timeline.
    offset: Ms = 0,
    /// Chrome counts a pause as playback once it goes on, until the page tells it the position
    /// anew. How far its reports are ahead for that reason; the anchor is without it.
    ahead: Ms = 0,
    /// Whether the player may do so: only browsers are known to.
    counts_pauses: bool = false,
    /// When the pause began, while there is one.
    paused: ?Ms = null,
    /// Playback time of the pauses that ended since a report last moved: what it may jump by.
    idle: Ms = 0,

    /// Position within the song at `now`.
    pub fn position(self: Clock, now: Ms) ?Ms {
        const raw = self.running(now) orelse return null;
        return @max(0, raw - self.offset);
    }

    fn running(self: Clock, now: Ms) ?Ms {
        const anchor = self.anchor orelse return null;
        if (!self.playing or self.halted) return anchor;
        return anchor + self.span(now - self.at);
    }

    /// How fast the position moves, null while it stands.
    pub fn speed(self: Clock) ?f64 {
        return if (self.playing and !self.halted) self.rate else null;
    }

    fn rebase(self: *Clock, now: Ms) void {
        if (self.running(now)) |raw| self.anchor = raw;
        self.at = now;
    }

    pub fn setPlaying(self: *Clock, playing: bool, now: Ms) void {
        if (playing == self.playing) return;
        self.rebase(now);
        self.playing = playing;
        self.halted = false;
        self.moved_at = now;
        if (playing) {
            if (self.paused) |since| self.idle += self.span(now - since);
            self.paused = null;
        } else self.paused = now;
    }

    /// What `elapsed` of the clock on the wall is in playback time.
    fn span(self: Clock, elapsed: Ms) Ms {
        return @intFromFloat(@as(f64, @floatFromInt(@max(0, elapsed))) * self.rate);
    }

    /// MPRIS forbids a rate of zero, so it is ignored like any nonsense.
    pub fn setRate(self: *Clock, rate: f64, now: Ms) void {
        if (!(rate > 0 and rate <= 16) or rate == self.rate) return;
        self.rebase(now);
        self.rate = rate;
        self.moves = 0;
    }

    /// Takes a polled or announced position.
    pub fn sample(self: *Clock, raw: Ms, now: Ms) void {
        const estimate = self.running(now) orelse return self.seek(raw, now);
        self.discount(raw, estimate);
        const report = raw - self.ahead;
        const previous = self.reported - self.ahead;
        self.reported = raw;
        if (self.playing) {
            if (report == previous) {
                // Coarse players repeat a value while audio runs on.
                if (self.moves < lively) self.moves = 0;
                if (self.moves == 0 or now - self.moved_at < halt_wait) return;
                self.halted = true;
                self.anchor = report;
                self.at = now;
                return;
            }
            self.moves = if (self.halted) 0 else @min(self.moves + 1, lively);
            self.moved_at = now;
            self.halted = false;
            const went_back = report < previous - seek_threshold;
            if (report < estimate and !went_back and estimate - report < stall_lag) return;
        }
        self.anchor = report;
        self.at = now;
        self.dropStaleOffset(report);
    }

    /// Finds out whether `raw` counts the pauses since the last report that moved.
    fn discount(self: *Clock, raw: Ms, estimate: Ms) void {
        // A repeated report tells nothing new.
        if (raw == self.reported) return;
        // Set right without a word.
        if (@abs(raw - estimate) < @abs(raw - self.ahead - estimate)) self.ahead = 0;
        if (self.idle == 0) return;
        const jump = raw - self.ahead - estimate;
        if (self.counts_pauses and jump > 0 and @abs(jump - self.idle) <= pause_tolerance) self.ahead += jump;
        self.idle = 0;
    }

    /// Takes a position the player states it jumped to.
    pub fn seek(self: *Clock, report: Ms, now: Ms) void {
        self.anchor = report;
        self.reported = report;
        self.at = now;
        self.moved_at = now;
        self.halted = false;
        self.ahead = 0;
        self.idle = 0;
        if (self.paused != null) self.paused = now;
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

test "a song that waits for data stands, and goes on with the player" {
    var clock = playingAt(0);
    // The song before was told anew at each poll.
    for (1..6) |i| clock.sample(@intCast(i * 510), @intCast(i * 500));
    clock.newTrack(0, 3000);
    for (1..29) |i| clock.sample(0, 3000 + @as(Ms, @intCast(i)) * 500);
    try std.testing.expectEqual(0, clock.position(17_250));
    try std.testing.expectEqual(null, clock.speed());
    clock.sample(300, 17_500);
    try std.testing.expectEqual(800, clock.position(18_000));
    try std.testing.expectEqual(1, clock.speed());
    // It halts the next time too, and a late reply does not hide it.
    for ([_]Ms{ 18_000, 18_500, 19_000, 20_100 }) |now| clock.sample(now - 17_200, now);
    clock.sample(2900, 20_600);
    try std.testing.expectEqual(3400, clock.position(20_600));
    clock.sample(2900, 21_100);
    try std.testing.expectEqual(2900, clock.position(21_500));
}

test "a player that tells its position every second or more does not halt, at half the rate either" {
    for ([_]Ms{ 1000, 3000 }) |step| {
        var clock = playingAt(0);
        for (1..60) |i| {
            const now: Ms = @intCast(i * 500);
            clock.sample(@divFloor(now, step) * step, now);
            try std.testing.expectEqual(now, clock.position(now));
        }
        clock.setRate(0.5, 29_500);
        for (60..120) |i| {
            const now: Ms = @intCast(i * 500);
            const place = 29_500 + @divFloor(now - 29_500, 2);
            clock.sample(@divFloor(place, step) * step, now);
            try std.testing.expectEqual(place, clock.position(now));
        }
    }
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

/// Pauses at `now` for `length`, `reported` being what the player tells meanwhile.
fn pause(clock: *Clock, now: Ms, length: Ms, reported: Ms) void {
    clock.setPlaying(false, now);
    clock.sample(reported, now);
    clock.setPlaying(true, now + length);
    // Chrome repeats the paused position once before it jumps.
    clock.sample(reported, now + length + 50);
}

test "a pause that the player counts as playback moves nothing, however often" {
    // Chrome with YouTube Music, recorded on 2026-12-25; the song was at 0.4 s of these.
    var clock = playingAt(83_899);
    clock.counts_pauses = true;
    pause(&clock, 100, 483, 83_999);
    clock.sample(84_796, 886);
    try std.testing.expectApproxEqAbs(84_302, @as(f64, @floatFromInt(clock.position(886).?)), 60);
    pause(&clock, 1476, 457, 85_299);
    clock.sample(86_146, 2249);
    // 1.0 s and 0.59 s of it were played: 84.9 s and not 86.1 s.
    try std.testing.expectApproxEqAbs(85_108, @as(f64, @floatFromInt(clock.position(2249).?)), 120);
    // The page tells the true position: no jump, and nothing is taken off any more.
    clock.seek(85_208, 2349);
    clock.sample(86_300, 3449);
    try std.testing.expectApproxEqAbs(86_300, @as(f64, @floatFromInt(clock.position(3449).?)), 20);
}

test "a pause is taken off also when the next one comes before a report, and after a long one" {
    var clock = playingAt(10_000);
    clock.counts_pauses = true;
    clock.setPlaying(false, 1000);
    clock.setPlaying(true, 1400);
    pause(&clock, 1600, 30_000, 11_600);
    try std.testing.expectEqual(11_250, clock.position(31_650));
    clock.sample(42_000, 32_000);
    try std.testing.expectEqual(11_600, clock.position(32_000));
    // Set right without a signal.
    clock.sample(12_600, 33_000);
    try std.testing.expectEqual(12_600, clock.position(33_000));
}

test "a repeated report after a second pause keeps what the first one added" {
    var clock = playingAt(10_000);
    clock.counts_pauses = true;
    pause(&clock, 0, 400, 10_000);
    clock.sample(10_900, 900);
    try std.testing.expectEqual(10_500, clock.position(900));
    clock.setPlaying(false, 1000);
    clock.setPlaying(true, 6000);
    clock.sample(10_900, 6250);
    clock.sample(16_750, 6750);
    try std.testing.expectEqual(11_350, clock.position(6750));
}

test "a player that is no browser may jump by the length of a pause" {
    var clock = playingAt(20_000);
    pause(&clock, 0, 5000, 20_000);
    clock.sample(25_500, 5500);
    try std.testing.expectEqual(25_500, clock.position(5500));
}

test "a jump after a pause that is not its length is followed" {
    var clock = playingAt(10_000);
    clock.counts_pauses = true;
    pause(&clock, 1000, 5000, 11_000);
    clock.sample(31_000, 7000);
    try std.testing.expectEqual(31_000, clock.position(7000));
    // A player that counts right goes on as before.
    pause(&clock, 7000, 5000, 31_000);
    clock.sample(32_010, 13_000);
    try std.testing.expectEqual(32_010, clock.position(13_000));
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
