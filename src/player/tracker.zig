//! What is known about every player, and which of them is followed. No D-Bus.

const std = @import("std");
const types = @import("types");
const selection = @import("selection.zig");
const pairing = @import("pair.zig");
const Clock = @import("clock.zig").Clock;

const Ms = types.Ms;
const Track = types.Track;

/// One read of a player's properties. The slices are copied by `apply`.
pub const Snapshot = struct {
    status: selection.Status = .stopped,
    track: Track = .{ .title = "" },
    position: ?Ms = null,
    rate: f64 = 1,
    /// `mpris:trackid`, empty when not told.
    id: []const u8 = "",
    /// `mpris:artUrl`, empty when not told.
    cover: []const u8 = "",
    /// The process of the browser a bridge speaks for, 0 when not told.
    process: u32 = 0,
};

/// What a player announces that is acted on before the read that follows.
pub const Announcement = struct { status: ?selection.Status = null, rate: ?f64 = null };

/// Some players report how long the session has played as the song's length, which
/// then grows at each new song by the time that passed, while the position carries on
/// from song to song. Twice in a row and the length is not believed, until it does
/// otherwise.
const Lengths = struct {
    /// Of the newest song that told one, and when it did.
    length: ?Ms = null,
    at: Ms = 0,
    strikes: u2 = 0,
    /// The song playing has not told its length yet.
    awaited: bool = false,

    /// How far the growth may be from the time that passed.
    const tolerance_ms = 20_000;
    const believed_below = 2;

    /// `carried`: the position of this song goes on from the one before.
    fn count(self: *Lengths, length: Ms, carried: bool, now: Ms) void {
        const grew = if (self.length) |before|
            length > before and @abs(length - before - (now - self.at)) <= tolerance_ms
        else
            false;
        self.strikes = if (carried and grew) @min(self.strikes + 1, believed_below) else 0;
        self.length = length;
        self.at = now;
        self.awaited = false;
    }
};

/// The waits before a first read that failed is tried again. A read fails after 5 s at
/// the latest, so the last try still starts within half a minute of the first.
const first_read_waits = [_]Ms{ 500, 1000, 2000, 4000 };

pub const Player = struct {
    name: []const u8,
    /// The unique name that signals come from; empty until the daemon has told it.
    owner: []const u8 = "",
    status: selection.Status = .stopped,
    track: Track = .{ .title = "" },
    /// The `mpris:trackid` told with `track`.
    id: []const u8 = "",
    /// The `mpris:artUrl` of `track`. It is no part of the track, which is copied about:
    /// some players put the whole picture into it.
    cover: []const u8 = "",
    since: Ms = 0,
    clock: Clock = .{},
    /// The clock as it was before a jump told while the song was being read.
    before_jump: ?Clock = null,
    lengths: Lengths = .{},
    process: u32 = 0,
    /// The hash of the title that a browser gave its page while paused, see `pair.zig`.
    page: u64 = 0,
    /// A browser that plays what the followed bridge names: see `pair.zig`.
    paired: bool = false,
    /// The names in `track` are those of a bridge that has left.
    adopted: bool = false,
    /// The length the paired browser told for this song of a bridge.
    true_length: ?Ms = null,
    /// When Position was last asked for.
    polled_at: Ms = 0,
    /// The number of the position read whose reply is awaited, 0 for none.
    poll: u64 = 0,
    /// The number of the newest whole read asked for.
    asked: u64 = 0,
    /// Replies to whole reads numbered up to this are of the past.
    answered: u64 = 0,
    /// A whole read has succeeded.
    was_read: bool = false,
    /// How many of `first_read_waits` have been used.
    retries: u8 = 0,
    /// When the first read is tried again.
    retry_at: ?Ms = null,

    /// A player that has never been read is asked again: it may not have been ready,
    /// and need not announce anything by itself.
    pub fn readFailed(self: *Player, now: Ms) void {
        if (self.was_read or self.retries == first_read_waits.len) return;
        self.retry_at = now + first_read_waits[self.retries];
    }

    pub fn readSucceeded(self: *Player) void {
        self.was_read = true;
        self.retry_at = null;
    }

    /// Whether the time to read again has come.
    pub fn takeRetry(self: *Player, now: Ms) bool {
        if (now < (self.retry_at orelse return false)) return false;
        self.retry_at = null;
        self.retries += 1;
        return true;
    }

    /// The track as far as it is to be believed: without its length when that
    /// counts the session.
    pub fn believed(self: Player) Track {
        var track = self.track;
        if (self.lengths.strikes >= Lengths.believed_below) track.duration = null;
        if (self.true_length) |length| track.duration = length;
        return track;
    }
};

pub const Tracker = struct {
    gpa: std.mem.Allocator,
    players: std.ArrayList(Player) = .empty,
    candidates: std.ArrayList(selection.Candidate) = .empty,
    current: ?usize = null,

    pub fn deinit(self: *Tracker) void {
        for (self.players.items) |player| self.release(player);
        self.players.deinit(self.gpa);
        self.candidates.deinit(self.gpa);
    }

    pub fn find(self: *Tracker, name: []const u8) ?*Player {
        for (self.players.items) |*player| {
            if (std.mem.eql(u8, player.name, name)) return player;
        }
        return null;
    }

    pub fn followed(self: *Tracker) ?*Player {
        return if (self.current) |i| &self.players.items[i] else null;
    }

    /// The player whose clock and rate are those of the followed track.
    pub fn timing(self: *Tracker) ?*Player {
        const named = self.followed() orelse return null;
        const browser = self.partner() orelse return named;
        return if (pairing.countsRight(named.*, browser.*)) named else browser;
    }

    fn partner(self: *Tracker) ?*Player {
        for (self.players.items) |*player| {
            if (player.paired) return player;
        }
        return null;
    }

    pub fn add(self: *Tracker, name: []const u8) !*Player {
        if (self.find(name)) |player| return player;
        try self.players.ensureUnusedCapacity(self.gpa, 1);
        try self.candidates.ensureTotalCapacity(self.gpa, self.players.items.len + 1);
        self.players.appendAssumeCapacity(.{
            .name = try self.gpa.dupe(u8, name),
            .clock = .{ .counts_pauses = selection.isBrowser(name) },
        });
        return &self.players.items[self.players.items.len - 1];
    }

    pub fn remove(self: *Tracker, name: []const u8) !void {
        const player = self.find(name) orelse return;
        // The browser goes on with the song under the names it was looked up by.
        if (player == self.followed()) {
            if (self.partner()) |heir| try self.adopt(heir, player.believed());
        }
        const index = player - self.players.items.ptr;
        self.release(player.*);
        _ = self.players.orderedRemove(index);
        if (self.current) |i| {
            self.current = if (i == index) null else if (i > index) i - 1 else i;
        }
        self.reselect();
    }

    pub fn setOwner(self: *Tracker, player: *Player, owner: []const u8) !void {
        const copy = try self.gpa.dupe(u8, owner);
        self.gpa.free(player.owner);
        player.owner = copy;
    }

    fn adopt(self: *Tracker, heir: *Player, from: Track) !void {
        var track = from;
        track.duration = heir.track.duration orelse from.duration;
        const copy = try copyTrack(self.gpa, track);
        freeTrack(self.gpa, heir.track);
        heir.track = copy;
        heir.adopted = true;
    }

    pub fn apply(self: *Tracker, player: *Player, told: Snapshot, now: Ms) !void {
        var snapshot = told;
        if (pairing.namesPage(player, told)) {
            snapshot.track = player.track;
        } else if (player.adopted and told.track.title.len > 0) {
            if (pairing.sameSong(player.track, told.track) or pairing.sameLength(player.track, told.track)) {
                snapshot.track = player.track;
                snapshot.track.duration = told.track.duration;
            } else player.adopted = false;
        }
        player.process = snapshot.process;
        const playing = snapshot.status == .playing;
        // Players clear the title for a moment between songs; the old one stays until the next.
        const new = snapshot.track;
        const titled = new.title.len > 0;
        const another = titled and (!continues(player.track, new) or otherRecording(player.*, snapshot));
        // Whether the position carries on is judged without a jump that came with the
        // change: a seek in the new song would pass for a session-long position.
        if (another) if (player.before_jump) |clock| {
            player.clock = clock;
        };
        if (titled) player.before_jump = null;
        if (another and player.track.title.len == 0) player.clock = .{ .playing = playing, .rate = player.clock.rate, .counts_pauses = player.clock.counts_pauses };
        if (titled) {
            const id = try self.gpa.dupe(u8, snapshot.id);
            self.gpa.free(player.id);
            player.id = id;
            const copy = try copyTrack(self.gpa, new);
            freeTrack(self.gpa, player.track);
            player.track = copy;
            // A cover may be told late, and dropped for a moment like an artist.
            if (another or snapshot.cover.len > 0) try self.setCover(player, snapshot.cover);
        } else if (snapshot.status == .stopped) {
            // Nothing plays and nothing is named: the old song is not to come back
            // with the next playback.
            freeTrack(self.gpa, player.track);
            player.track = .{ .title = "" };
            player.adopted = false;
            try self.setCover(player, "");
        }
        setStatus(player, snapshot.status, now);
        player.clock.setRate(snapshot.rate, now);
        if (another) {
            // The song that ends must still carry on for its count to stand: a
            // position that was merely stale has been rewound by now.
            if (player.clock.offset == 0) player.lengths.strikes = 0;
            player.clock.newTrack(snapshot.position, now);
            player.lengths.awaited = true;
            player.true_length = null;
        } else if (snapshot.position) |report| player.clock.sample(report, now);
        if (titled and player.lengths.awaited) {
            if (new.duration) |length| player.lengths.count(length, player.clock.offset != 0, now);
        }
        self.reselect();
        self.compare(now);
    }

    /// Takes from the paired browser what the bridge may tell wrongly, to keep it
    /// should the browser leave.
    fn compare(self: *Tracker, now: Ms) void {
        const followed_player = self.followed() orelse return;
        const browser = self.partner() orelse return;
        if (browser.track.duration) |length| followed_player.true_length = length;
        if (self.timing() == followed_player) {
            followed_player.clock.offset = 0;
            return;
        }
        followed_player.clock.alignTo(browser.clock.position(now).?, now);
    }

    fn setCover(self: *Tracker, player: *Player, cover: []const u8) !void {
        const copy = try self.gpa.dupe(u8, cover);
        self.gpa.free(player.cover);
        player.cover = copy;
    }

    pub fn announce(self: *Tracker, player: *Player, announced: Announcement, now: Ms) void {
        if (announced.status) |status| setStatus(player, status, now);
        if (announced.rate) |rate| player.clock.setRate(rate, now);
        self.reselect();
    }

    fn setStatus(player: *Player, status: selection.Status, now: Ms) void {
        if (status == .playing and player.status != .playing) player.since = now;
        player.status = status;
        player.clock.setPlaying(status == .playing, now);
    }

    /// Applies a Seeked signal from the connection `owner`.
    pub fn seeked(self: *Tracker, owner: []const u8, report: Ms, now: Ms) void {
        for (self.players.items) |*player| {
            if (!std.mem.eql(u8, player.owner, owner)) continue;
            // A read is out, so the jump may belong to a song not yet known.
            if (player.asked > player.answered and player.before_jump == null) player.before_jump = player.clock;
            player.clock.seek(report, now);
            // A position asked for before may be the one left behind.
            player.poll = 0;
        }
    }

    fn reselect(self: *Tracker) void {
        // Also before the choice: a browser paired with the followed bridge is the
        // same playback, and must not take over when it pauses a moment later.
        self.pair();
        self.candidates.clearRetainingCapacity();
        for (self.players.items) |player| self.candidates.appendAssumeCapacity(.{
            .name = player.name,
            .status = player.status,
            .has_title = player.track.title.len > 0 and !player.paired,
            .has_artist = player.track.artist.len > 0,
            .since = player.since,
        });
        self.current = selection.select(self.candidates.items, self.current);
        self.pair();
    }

    fn pair(self: *Tracker) void {
        const chosen = if (self.followed()) |player| pairing.choose(player, self.players.items) else null;
        for (self.players.items, 0..) |*player, i| player.paired = i == chosen;
        // A browser's own positions are right: none of them counts a session.
        if (chosen) |i| self.players.items[i].clock.offset = 0;
    }

    fn release(self: *Tracker, player: Player) void {
        self.gpa.free(player.name);
        self.gpa.free(player.owner);
        self.gpa.free(player.id);
        self.gpa.free(player.cover);
        freeTrack(self.gpa, player.track);
    }
};

/// A missing artist is incomplete metadata, not another song: browsers fill it in a
/// moment after the title, and may drop it for a moment.
fn continues(old: Track, new: Track) bool {
    return std.mem.eql(u8, old.title, new.title) and !differs(old.artist, new.artist);
}

/// Whether the same title and artist now stand for another recording. No sign is
/// enough alone: a player may renew the track id, or change the URL or the album,
/// while a song goes on, and may tell each of them late. So the id has to differ, and
/// the album or the URL with it, each told both times.
fn otherRecording(player: Player, snapshot: Snapshot) bool {
    return differs(player.id, snapshot.id) and
        (differs(player.track.album, snapshot.track.album) or differs(player.track.url, snapshot.track.url));
}

/// Both told, and not the same.
fn differs(old: []const u8, new: []const u8) bool {
    return old.len > 0 and new.len > 0 and !std.mem.eql(u8, old, new);
}

fn copyTrack(gpa: std.mem.Allocator, track: Track) !Track {
    const title = try gpa.dupe(u8, track.title);
    errdefer gpa.free(title);
    const artist = try gpa.dupe(u8, track.artist);
    errdefer gpa.free(artist);
    const album = try gpa.dupe(u8, track.album);
    errdefer gpa.free(album);
    const url = try gpa.dupe(u8, track.url);
    return .{ .title = title, .artist = artist, .album = album, .url = url, .duration = track.duration };
}

fn freeTrack(gpa: std.mem.Allocator, track: Track) void {
    gpa.free(track.title);
    gpa.free(track.artist);
    gpa.free(track.album);
    gpa.free(track.url);
}

const chrome = selection.prefix ++ "chromium.instance1";
const plasma = selection.prefix ++ "plasma-browser-integration";

fn song(title: []const u8, artist: []const u8, position: Ms) Snapshot {
    return .{ .status = .playing, .track = .{ .title = title, .artist = artist }, .position = position };
}

test "the bridge takes the same song over, and keeps it when the browser leaves" {
    var tracker: Tracker = .{ .gpa = std.testing.allocator };
    defer tracker.deinit();
    try tracker.apply(try tracker.add(chrome), song("a", "x", 5000), 0);
    try tracker.apply(try tracker.add(plasma), song("a", "x", 5100), 100);
    try std.testing.expectEqualStrings(plasma, tracker.followed().?.name);
    try tracker.remove(chrome);
    try std.testing.expectEqualStrings(plasma, tracker.followed().?.name);
}

test "an artist arriving late or dropping out keeps the clock, and an empty title keeps the song" {
    var tracker: Tracker = .{ .gpa = std.testing.allocator };
    defer tracker.deinit();
    const player = try tracker.add(chrome);
    try tracker.apply(player, song("a", "", 100_000), 0);
    // A new track here would take 100_500 for a session-long position.
    try tracker.apply(player, song("a", "x", 100_500), 500);
    try std.testing.expectEqual(100_500, player.clock.position(500));
    try tracker.apply(player, song("a", "", 101_000), 1000);
    try tracker.apply(player, song("a", "x", 101_500), 1500);
    try std.testing.expectEqual(101_500, player.clock.position(1500));
    try tracker.apply(player, song("", "", 102_000), 2000);
    try std.testing.expectEqualStrings("a", player.track.title);
}

test "a cover told late is taken, one dropped for a moment stays, and none is taken from the song before" {
    var tracker: Tracker = .{ .gpa = std.testing.allocator };
    defer tracker.deinit();
    const player = try tracker.add(chrome);
    var told = song("a", "x", 0);
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "a", "", "" },
        .{ "a", "file:///1.png", "file:///1.png" },
        .{ "a", "", "file:///1.png" },
        .{ "a", "file:///2.png", "file:///2.png" },
        .{ "b", "", "" },
    }) |case| {
        told.track.title, told.cover, const expected = case;
        try tracker.apply(player, told, 0);
        try std.testing.expectEqualStrings(expected, player.cover);
    }
}

test "the same name is another recording only with a new id and another album or URL" {
    var tracker: Tracker = .{ .gpa = std.testing.allocator };
    defer tracker.deinit();
    const Told = struct { []const u8, []const u8, []const u8 };
    const first: Told = .{ "/1", "A", "u" };
    for ([_]struct { Told, Told, bool }{
        .{ first, .{ "/2", "B", "u" }, true },
        .{ first, .{ "/2", "A", "v" }, true },
        // The id renewed, or the rest changed, while the song goes on.
        .{ first, .{ "/2", "A", "u" }, false },
        .{ first, .{ "/1", "B", "v" }, false },
        // Told late or dropped for a moment.
        .{ .{ "/1", "", "" }, .{ "/2", "B", "v" }, false },
        .{ first, .{ "/2", "", "" }, false },
        .{ .{ "", "A", "u" }, .{ "/2", "B", "v" }, false },
    }) |case| {
        try tracker.remove(chrome);
        const player = try tracker.add(chrome);
        for ([_]Told{ case[0], case[1] }, [_]Ms{ 100_000, 100_500 }, [_]Ms{ 0, 500 }) |told, position, now| {
            var snapshot = song("a", "x", position);
            snapshot.id, snapshot.track.album, snapshot.track.url = told;
            try tracker.apply(player, snapshot, now);
        }
        // Another recording takes the carried-on position for where it starts.
        try std.testing.expectEqual(@as(Ms, if (case[2]) 0 else 100_500), player.clock.position(500));
    }
}

test "a song stopped with empty metadata does not come back" {
    var tracker: Tracker = .{ .gpa = std.testing.allocator };
    defer tracker.deinit();
    const player = try tracker.add(chrome);
    try tracker.apply(player, song("a", "x", 120_000), 0);
    try tracker.apply(player, .{ .status = .stopped, .position = 0 }, 500);
    try tracker.apply(player, .{ .status = .playing, .position = 0 }, 1000);
    try std.testing.expectEqualStrings("", player.track.title);
    try std.testing.expectEqualStrings("", player.track.artist);
}

/// One song as a player announces it, and the length to be believed then.
const Announced = struct { []const u8, ?Ms, Ms, Ms, ?Ms };

/// Plays `songs` of title, length, position and time on `player`.
fn expectLengths(tracker: *Tracker, player: *Player, songs: []const Announced) !void {
    for (songs) |case| {
        var snapshot = song(case[0], "x", case[2]);
        snapshot.track.duration = case[1];
        try tracker.apply(player, snapshot, case[3]);
        try std.testing.expectEqual(case[4], player.believed().duration);
    }
}

test "a length that grows with the clock while the position carries on is not believed" {
    var tracker: Tracker = .{ .gpa = std.testing.allocator };
    defer tracker.deinit();
    _ = try tracker.add(chrome);
    _ = try tracker.add(plasma);
    const counting = tracker.find(plasma).?;
    try expectLengths(&tracker, counting, &.{
        .{ "a", 200_000, 0, 0, 200_000 },
        // Once may be chance.
        .{ "b", 440_000, 240_000, 240_000, 440_000 },
    });
    // Another player's songs are not part of the count.
    try expectLengths(&tracker, tracker.find(chrome).?, &.{.{ "z", 100_000, 0, 300_000, 100_000 }});
    try expectLengths(&tracker, counting, &.{
        .{ "c", 650_000, 455_000, 455_000, null },
        .{ "d", 900_000, 700_000, 700_000, null },
        // Grown by the time that passed, but the song begins at its own start.
        .{ "x", 1_100_000, 0, 900_000, 1_100_000 },
        // The counter started over.
        .{ "e", 250_000, 0, 1_100_000, 250_000 },
        // Carried on, but longer by less than the time that passed.
        .{ "f", 300_000, 200_000, 1_300_000, 300_000 },
        .{ "g", 310_000, 500_000, 1_600_000, 310_000 },
    });
}

test "ordinary skips never count, also when the old position is reported first" {
    var tracker: Tracker = .{ .gpa = std.testing.allocator };
    defer tracker.deinit();
    const player = try tracker.add(chrome);
    try expectLengths(&tracker, player, &.{
        .{ "a", 260_000, 0, 0, 260_000 },
        .{ "b", 265_000, 0, 1000, 265_000 },
        .{ "c", 270_000, 0, 2000, 270_000 },
        // Ten seconds in, the next song still says where the old one was, then rewinds.
        .{ "d", 280_000, 10_000, 12_000, 280_000 },
        .{ "d", 280_000, 200, 12_500, 280_000 },
        .{ "e", 290_000, 9700, 22_000, 290_000 },
        .{ "e", 290_000, 200, 22_500, 290_000 },
        .{ "f", 300_000, 9700, 32_000, 300_000 },
    });
}

test "a length told late counts for its song, and the same song again keeps the count" {
    var tracker: Tracker = .{ .gpa = std.testing.allocator };
    defer tracker.deinit();
    const player = try tracker.add(plasma);
    try expectLengths(&tracker, player, &.{
        .{ "a", 200_000, 0, 0, 200_000 },
        .{ "b", null, 240_000, 240_000, null },
        .{ "b", 440_000, 241_000, 241_000, 440_000 },
        .{ "c", null, 455_000, 455_000, null },
        .{ "c", 650_000, 456_000, 456_000, null },
    });
    var stopped = song("c", "x", 456_000);
    stopped.status = .stopped;
    stopped.track.duration = 650_000;
    try tracker.apply(player, stopped, 460_000);
    try expectLengths(&tracker, player, &.{.{ "c", 650_000, 456_000, 470_000, null }});
}

test "a jump told while a song is being read says nothing about a session timeline" {
    var tracker: Tracker = .{ .gpa = std.testing.allocator };
    defer tracker.deinit();
    const player = try tracker.add(chrome);
    try tracker.setOwner(player, ":1.5");
    try tracker.apply(player, song("a", "x", 5000), 0);
    // A read is out, and two jumps come before its reply.
    player.asked = 1;
    tracker.seeked(":1.5", 90_000, 0);
    tracker.seeked(":1.5", 90_050, 0);
    player.answered = 1;
    try tracker.apply(player, song("b", "x", 90_100), 100);
    try std.testing.expectEqual(90_100, player.clock.position(100));
    // The read finds the same song: the jump is then part of its timeline.
    player.asked = 2;
    tracker.seeked(":1.5", 200_000, 1000);
    player.answered = 2;
    try tracker.apply(player, song("b", "x", 200_000), 1000);
    try tracker.apply(player, song("c", "x", 203_000), 4000);
    try std.testing.expectEqual(0, player.clock.position(4000));
}

test "a failed first read is tried again with growing waits, then given up" {
    var player: Player = .{ .name = "p" };
    var now: Ms = 0;
    for (first_read_waits) |wait| {
        player.readFailed(now);
        try std.testing.expectEqual(now + wait, player.retry_at.?);
        try std.testing.expect(!player.takeRetry(now + wait - 1));
        try std.testing.expect(player.takeRetry(now + wait));
        try std.testing.expectEqual(null, player.retry_at);
        now += wait;
    }
    player.readFailed(now);
    try std.testing.expectEqual(null, player.retry_at);
}

test "a read that succeeds calls off the retry, and a later failure asks for none" {
    var player: Player = .{ .name = "p" };
    player.readFailed(0);
    player.readSucceeded();
    try std.testing.expectEqual(null, player.retry_at);
    player.readFailed(0);
    try std.testing.expectEqual(null, player.retry_at);
}

test "a seek reaches the player that sent it" {
    var tracker: Tracker = .{ .gpa = std.testing.allocator };
    defer tracker.deinit();
    const player = try tracker.add(chrome);
    try tracker.setOwner(player, ":1.5");
    try tracker.apply(player, song("a", "x", 0), 0);
    tracker.seeked(":1.9", 9000, 0);
    try std.testing.expectEqual(0, player.clock.position(0));
    tracker.seeked(":1.5", 9000, 0);
    try std.testing.expectEqual(9000, player.clock.position(0));
}
