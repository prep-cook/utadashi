//! `player.Player` against fake players on a `dbus-daemon` of its own, never the desktop's.

const std = @import("std");
const bus = @import("bus");
const lyrics = @import("lyrics");
const Player = @import("player").Player;
const options = @import("options");

/// How long anything may take to show before the test fails.
const deadline_ms = 10_000;
/// Allowed between the estimate and the fake player's clock.
const tolerance_ms = 100;

const Daemon = struct {
    child: std.process.Child,
    address: [:0]u8,

    fn start() !Daemon {
        const io = std.testing.io;
        var child = try std.process.spawn(io, .{
            // The shell ends the daemon when its stdin closes, so that a test which
            // crashes, and runs no `defer`, leaves none behind.
            .argv = &.{ "sh", "-c", "XDG_RUNTIME_DIR=/nonexistent dbus-daemon --session --nofork --print-address=1 --address=unix:tmpdir=/tmp & read _; kill $!; wait" },
            .stdin = .pipe,
            .stdout = .pipe,
        });
        errdefer child.kill(io);
        var buffer: [512]u8 = undefined;
        var reader = child.stdout.?.reader(io, &buffer);
        const line = try reader.interface.takeDelimiterExclusive('\n');
        return .{ .child = child, .address = try std.testing.allocator.dupeSentinel(u8, line, 0) };
    }

    fn stop(self: *Daemon) void {
        const io = std.testing.io;
        self.child.stdin.?.close(io);
        self.child.stdin = null;
        _ = self.child.wait(io) catch |err| std.log.warn("stopping dbus-daemon: {t}", .{err});
        std.testing.allocator.free(self.address);
    }
};

/// The fake player's clock at the moment it did a command.
const Mark = struct {
    t: i64,
    pos: i64,

    /// The true position at `now` of a song playing at normal speed since.
    fn at(self: Mark, now: i64) i64 {
        return self.pos + now - self.t;
    }
};

const Fake = struct {
    child: std.process.Child,

    fn start(daemon: Daemon, name: []const u8) !Fake {
        return .{ .child = try std.process.spawn(std.testing.io, .{
            .argv = &.{ options.fake_player, name, "--address", daemon.address },
            .stdin = .pipe,
            .stdout = .pipe,
        }) };
    }

    fn stop(self: *Fake) void {
        self.child.kill(std.testing.io);
    }

    /// Runs one command and waits until the player says it has done it.
    fn do(self: *Fake, command: []const u8) !Mark {
        const stdin = self.child.stdin.?;
        try stdin.writeStreamingAll(std.testing.io, command);
        try stdin.writeStreamingAll(std.testing.io, "\n");
        var buffer: [1024]u8 = undefined;
        var filled: usize = 0;
        // A byte at a time, so that a `held` line after the answer stays in the pipe.
        while (filled == 0 or buffer[filled - 1] != '\n') {
            var fds = [_]std.posix.pollfd{.{ .fd = self.child.stdout.?.handle, .events = std.posix.POLL.IN, .revents = 0 }};
            if (try std.posix.poll(&fds, deadline_ms) == 0) return error.FakePlayerSilent;
            const count = try std.posix.read(fds[0].fd, buffer[filled..][0..1]);
            if (count == 0) return error.FakePlayerGone;
            filled += count;
        }
        var words = std.mem.tokenizeAny(u8, buffer[0..filled], " =\n");
        _ = words.next();
        const t = try std.fmt.parseInt(i64, words.next() orelse return error.BadAnswer, 10);
        _ = words.next();
        const pos = words.next() orelse return error.BadAnswer;
        return .{ .t = t, .pos = try std.fmt.parseInt(i64, pos, 10) };
    }

    fn all(self: *Fake, commands: []const []const u8) !Mark {
        var mark: Mark = undefined;
        for (commands) |command| mark = try self.do(command);
        return mark;
    }
};

/// A `Player` with its poll loop, turned only as far as a condition needs.
const Rig = struct {
    connection: *bus.Bus,
    player: Player,
    log: std.Io.Writer.Allocating,

    fn init(self: *Rig, daemon: Daemon) !void {
        const gpa = std.testing.allocator;
        self.connection = try bus.Bus.open(gpa, daemon.address);
        errdefer self.connection.close();
        self.player = .init(gpa, self.connection);
        self.log = .init(gpa);
        errdefer self.deinit();
        self.player.log = &self.log.writer;
        try self.player.start();
    }

    fn deinit(self: *Rig) void {
        self.player.deinit();
        self.connection.close();
        self.log.deinit();
    }

    fn forget(self: *Rig) void {
        self.log.clearRetainingCapacity();
    }

    /// Turns the loop until `condition` holds.
    fn until(self: *Rig, condition: anytype) !void {
        const end = bus.monotonicMs() + deadline_ms;
        while (true) {
            const now = bus.monotonicMs();
            try self.player.update(now);
            if (condition.holds(self)) return;
            if (now >= end) return error.Deadline;
            var buffer: [4]std.posix.pollfd = undefined;
            const fds = self.connection.pollFds(&buffer);
            var wait: i64 = 20;
            if (self.connection.timeoutMs()) |limit| wait = @min(wait, limit);
            if (self.player.timeoutMs(now)) |limit| wait = @min(wait, limit);
            _ = try std.posix.poll(fds, @intCast(wait));
            try self.connection.dispatch(fds);
        }
    }

    fn expectPosition(self: *Rig, mark: Mark) !void {
        const now = bus.monotonicMs();
        const position = self.player.position(now) orelse return error.NoPosition;
        try std.testing.expectApproxEqAbs(@as(f64, @floatFromInt(mark.at(now))), @as(f64, @floatFromInt(position)), tolerance_ms);
    }

    /// How far the estimate moves over `ms` of time, without waiting for it.
    fn advance(self: *Rig, ms: i64) ?i64 {
        const now = bus.monotonicMs();
        const from = self.player.position(now) orelse return null;
        return (self.player.position(now + ms) orelse return null) - from;
    }
};

const Titled = struct {
    title: []const u8,
    playing: bool = true,

    fn holds(self: Titled, rig: *Rig) bool {
        const track = rig.player.track() orelse return false;
        return std.mem.eql(u8, track.title, self.title) and rig.player.playing() == self.playing;
    }
};

/// The followed track has this URL; Chrome tells none, the bridge does.
const Url = struct {
    url: []const u8,

    fn holds(self: Url, rig: *Rig) bool {
        const track = rig.player.track() orelse return false;
        return rig.player.playing() and std.mem.eql(u8, track.url, self.url);
    }
};

const Silent = struct {
    fn holds(_: Silent, rig: *Rig) bool {
        return rig.player.track() == null;
    }
};

const Near = struct {
    mark: Mark,

    fn holds(self: Near, rig: *Rig) bool {
        const now = bus.monotonicMs();
        const position = rig.player.position(now) orelse return false;
        const expected = if (rig.player.playing()) self.mark.at(now) else self.mark.pos;
        return @abs(position - expected) <= tolerance_ms;
    }
};

const Rate = struct {
    per_second: i64,

    fn holds(self: Rate, rig: *Rig) bool {
        return rig.advance(1000) == self.per_second;
    }
};

/// Position polls answered since the last `forget`.
const Polls = struct {
    count: usize,

    fn holds(self: Polls, rig: *Rig) bool {
        return std.mem.count(u8, rig.log.written(), "\"event\":\"position\"") >= self.count;
    }
};

const Logged = struct {
    text: []const u8,

    fn holds(self: Logged, rig: *Rig) bool {
        return std.mem.find(u8, rig.log.written(), self.text) != null;
    }
};

/// The fake player says that it keeps a reply back.
const Held = struct {
    fake: *Fake,

    fn holds(self: Held, _: *Rig) bool {
        var fds = [_]std.posix.pollfd{.{ .fd = self.fake.child.stdout.?.handle, .events = std.posix.POLL.IN, .revents = 0 }};
        return (std.posix.poll(&fds, 0) catch 0) == 1;
    }

    /// Takes the line that says so, after `holds`.
    fn take(self: Held) !void {
        var buffer: [16]u8 = undefined;
        const count = try std.posix.read(self.fake.child.stdout.?.handle, &buffer);
        try std.testing.expectEqualStrings("held\n", buffer[0..count]);
    }
};

/// No call of the player is without its reply.
const Answered = struct {
    fn holds(_: Answered, rig: *Rig) bool {
        return rig.connection.calls.items.len == 0;
    }
};

/// Turns the loop until `fake`, told `commands`, has a reply of the player's in its hand.
fn stall(rig: *Rig, fake: *Fake, commands: []const []const u8) !void {
    // A call already under way would be kept back before its time.
    try rig.until(Answered{});
    _ = try fake.all(commands);
    const held: Held = .{ .fake = fake };
    try rig.until(held);
    try held.take();
}

const song = "track Tin Lantern|The Paper Boats|Low Tide|200000|file:///music/lantern.flac|file:///covers/tide.png";

test "a player is discovered at start and when it appears later" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var first = try Fake.start(daemon, "spotify");
    defer first.stop();
    const mark = try first.all(&.{ song, "seek 30000", "play" });

    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    try rig.until(Titled{ .title = "Tin Lantern" });
    const track = rig.player.track().?;
    try std.testing.expectEqualStrings("The Paper Boats", track.artist);
    try std.testing.expectEqualStrings("Low Tide", track.album);
    try std.testing.expectEqual(200_000, track.duration);
    try std.testing.expectEqualStrings("file:///music/lantern.flac", track.url);
    try std.testing.expectEqualStrings("file:///covers/tide.png", rig.player.cover());
    try rig.expectPosition(mark);

    _ = try first.do("quit");
    try rig.until(Silent{});

    var second = try Fake.start(daemon, "vlc");
    defer second.stop();
    _ = try second.all(&.{ "track Salt Stairs", "play" });
    try rig.until(Titled{ .title = "Salt Stairs" });
}

test "a player whose first properties read fails is read again" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var fake = try Fake.start(daemon, "spotify");
    defer fake.stop();
    _ = try fake.all(&.{ song, "play", "fail 2" });

    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    // Nothing more is announced, so only asking again finds the song.
    try rig.until(Titled{ .title = "Tin Lantern" });
}

test "the log names the host of a URL and the song it names, and no more" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var fake = try Fake.start(daemon, "spotify");
    defer fake.stop();
    _ = try fake.all(&.{ "track One|||0|https://me:pw@media.example.test/private/a.mp3?key=s3cret", "play" });

    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    try rig.until(Titled{ .title = "One" });
    _ = try fake.do("track Two|||0|https://music.163.com/#/song?id=7&userid=99");
    try rig.until(Titled{ .title = "Two" });
    _ = try fake.do("track Three|||0|file:///home/someone/three.flac");
    try rig.until(Titled{ .title = "Three" });

    const written = rig.log.written();
    for ([_][]const u8{ "\"host\":\"media.example.test\"", "\"host\":\"music.163.com\",\"song\":\"7\"", "\"host\":\"file\"" }) |said| {
        try std.testing.expect(std.mem.find(u8, written, said) != null);
    }
    for ([_][]const u8{ "s3cret", "private", "pw@", "userid", "someone" }) |kept| {
        try std.testing.expectEqual(null, std.mem.find(u8, written, kept));
    }
}

test "track changes, pause, resume, seek and rate reach the clock" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    var fake = try Fake.start(daemon, "spotify");
    defer fake.stop();
    _ = try fake.all(&.{ song, "seek 30000", "play" });
    try rig.until(Titled{ .title = "Tin Lantern" });

    const changed = try fake.do("track Second Verse|The Paper Boats");
    try rig.until(Titled{ .title = "Second Verse" });
    try rig.expectPosition(changed);

    const paused = try fake.do("pause");
    try rig.until(Titled{ .title = "Second Verse", .playing = false });
    try rig.until(Near{ .mark = paused });
    try std.testing.expectEqual(0, rig.advance(5000));

    // Nothing polls a paused player and `seek` changes no property: only Seeked can tell.
    const sought = try fake.do("seek 90000");
    try rig.until(Near{ .mark = sought });

    const resumed = try fake.do("play");
    try rig.until(Titled{ .title = "Second Verse" });
    try rig.expectPosition(resumed);
    try std.testing.expectEqual(1000, rig.advance(1000));

    _ = try fake.do("rate 2");
    try rig.until(Rate{ .per_second = 2000 });
}

test "the bridge is followed over the browser while it plays, and hands back" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();

    var chrome = try Fake.start(daemon, "chrome");
    defer chrome.stop();
    _ = try chrome.all(&.{ song, "play" });
    try rig.until(Url{ .url = "" });

    var plasma = try Fake.start(daemon, "plasma");
    defer plasma.stop();
    _ = try plasma.all(&.{ song, "play" });
    try rig.until(Url{ .url = "file:///music/lantern.flac" });

    // Once the browser plays something else, the bridge's pause hands over to it.
    _ = try chrome.do("track Other Song|Someone");
    _ = try plasma.do("pause");
    try rig.until(Url{ .url = "" });
    _ = try plasma.do("play");
    try rig.until(Url{ .url = "file:///music/lantern.flac" });
    _ = try plasma.do("stop");
    try rig.until(Url{ .url = "" });
}

test "a browser on the bridge's song is polled for the position and counts it" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();

    var plasma = try Fake.start(daemon, "plasma");
    defer plasma.stop();
    _ = try plasma.all(&.{ song, "play", "seek 200000" });
    try rig.until(Url{ .url = "file:///music/lantern.flac" });
    var chrome = try Fake.start(daemon, "chrome");
    defer chrome.stop();
    const started = try chrome.all(&.{ song, "play", "seek 30000" });
    try rig.until(Near{ .mark = started });
    rig.forget();
    try rig.until(Logged{ .text = "\"event\":\"position\",\"service\":\"org.mpris.MediaPlayer2.chromium" });
}

test "positions counted over a session are counted from where the song starts" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    var fake = try Fake.start(daemon, "plasma");
    defer fake.stop();
    _ = try fake.all(&.{ "carry", song, "play" });
    try rig.until(Titled{ .title = "Tin Lantern" });
    const sought = try fake.do("seek 200000");
    try rig.until(Near{ .mark = sought });
    // A seek with a read still out would belong to the song that the read finds.
    try rig.until(Answered{});

    const changed = try fake.do("track Second Verse|The Paper Boats");
    try std.testing.expect(changed.pos >= 200_000);
    try rig.until(Titled{ .title = "Second Verse" });
    const start: Mark = .{ .t = changed.t, .pos = 0 };
    try rig.expectPosition(start);
    // Polls keep reporting the session's position; the offset must survive them.
    rig.forget();
    try rig.until(Polls{ .count = 1 });
    try rig.expectPosition(start);
}

test "another recording of a song starts its own clock on a session timeline" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    var fake = try Fake.start(daemon, "plasma");
    defer fake.stop();
    _ = try fake.all(&.{ "carry", song, "seek 200000", "play" });
    try rig.until(Url{ .url = "file:///music/lantern.flac" });
    try rig.until(Answered{});

    const changed = try fake.do("track Tin Lantern|The Paper Boats|Encore|170000|file:///music/encore.flac");
    try rig.until(Url{ .url = "file:///music/encore.flac" });
    try rig.expectPosition(.{ .t = changed.t, .pos = 0 });
}

test "a seek during a song change is not taken for a position counted over a session" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    var fake = try Fake.start(daemon, "spotify");
    defer fake.stop();
    _ = try fake.all(&.{ song, "seek 5000", "play" });
    try rig.until(Titled{ .title = "Tin Lantern" });
    try rig.until(Answered{});

    // Seeked arrives while the new song is still being asked about.
    const sought = try fake.all(&.{ "track Second Verse|The Paper Boats", "seek 90000" });
    try rig.until(Titled{ .title = "Second Verse" });
    rig.forget();
    try rig.until(Polls{ .count = 1 });
    try rig.expectPosition(sought);
}

test "a repeated position neither freezes nor rolls back the clock" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    var fake = try Fake.start(daemon, "spotify");
    defer fake.stop();
    _ = try fake.all(&.{ song, "seek 10000", "play" });
    try rig.until(Titled{ .title = "Tin Lantern" });
    const held = try fake.do("hold");
    rig.forget();
    // Four polls take longer than the lag at which a moving report counts as a stall.
    try rig.until(Polls{ .count = 4 });
    try rig.expectPosition(held);
}

test "a late reply of an older request does not bring the previous song back" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    var fake = try Fake.start(daemon, "spotify");
    defer fake.stop();
    _ = try fake.all(&.{ song, "play" });
    try rig.until(Titled{ .title = "Tin Lantern" });

    try stall(&rig, &fake, &.{ "stall GetAll", "rate 1" });
    _ = try fake.do("track Second Verse|The Paper Boats");
    try rig.until(Titled{ .title = "Second Verse" });
    _ = try fake.do("release");
    try rig.until(Answered{});
    try std.testing.expectEqualStrings("Second Verse", rig.player.track().?.title);
}

test "an announced status and speed apply at once, and no older reply undoes them" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    var fake = try Fake.start(daemon, "spotify");
    defer fake.stop();
    _ = try fake.all(&.{ song, "play" });
    try rig.until(Titled{ .title = "Tin Lantern" });

    // The reads that follow these two are kept back.
    for ([_][]const u8{ "rate 2", "pause" }) |command| {
        try stall(&rig, &fake, &.{ "stall GetAll", command });
        if (std.mem.eql(u8, command, "pause")) {
            try rig.until(Titled{ .title = "Tin Lantern", .playing = false });
        } else try rig.until(Rate{ .per_second = 2000 });
        _ = try fake.do("release");
    }

    // A reply made while it played arrives after the word of a pause.
    _ = try fake.do("play");
    // Heard, so that the read which follows it is not the one kept back below.
    try rig.until(Titled{ .title = "Tin Lantern" });
    try stall(&rig, &fake, &.{ "stall GetAll", "rate 1" });
    _ = try fake.do("pause");
    rig.forget();
    _ = try fake.do("release");
    try rig.until(Answered{});
    const undone = "\"event\":\"properties\",\"service\":\"org.mpris.MediaPlayer2.spotify\",\"status\":\"playing\"";
    try std.testing.expectEqual(null, std.mem.find(u8, rig.log.written(), undone));
}

test "a position read from before a seek is ignored" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    var fake = try Fake.start(daemon, "spotify");
    defer fake.stop();
    _ = try fake.all(&.{ song, "seek 10000", "play" });
    try rig.until(Titled{ .title = "Tin Lantern" });

    // Alone, in a poll's reply and then in that of a whole read.
    for ([_][]const []const u8{ &.{"stall Get"}, &.{ "stall GetAll", "rate 1" } }, [_][]const u8{ "seek 90000", "seek 150000" }) |commands, seek| {
        try stall(&rig, &fake, commands);
        const sought = try fake.do(seek);
        try rig.until(Near{ .mark = sought });
        _ = try fake.do("release");
        try rig.until(Answered{});
        try rig.expectPosition(sought);
    }
}

test "a position read from before a track change is ignored" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    var fake = try Fake.start(daemon, "spotify");
    defer fake.stop();
    _ = try fake.all(&.{ song, "seek 100000", "play" });
    try rig.until(Titled{ .title = "Tin Lantern" });

    try stall(&rig, &fake, &.{"stall Get"});
    const changed = try fake.do("track Second Verse|The Paper Boats");
    try rig.until(Titled{ .title = "Second Verse" });
    _ = try fake.do("release");
    try rig.until(Answered{});
    try rig.expectPosition(changed);
}

test "a reply of a former owner of the name is ignored" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    var first = try Fake.start(daemon, "spotify");
    defer first.stop();
    _ = try first.all(&.{ song, "play" });
    try rig.until(Titled{ .title = "Tin Lantern" });
    try stall(&rig, &first, &.{ "stall GetAll", "rate 1" });
    _ = try first.do("leave");

    var second = try Fake.start(daemon, "spotify");
    defer second.stop();
    _ = try second.all(&.{ "track Salt Stairs", "play" });
    // Sent before the player has read a word of the new owner, so it arrives first.
    rig.forget();
    _ = try first.do("release");
    try rig.until(Titled{ .title = "Salt Stairs" });
    try rig.until(Answered{});
    try std.testing.expectEqual(null, std.mem.find(u8, rig.log.written(), "Tin Lantern"));
}

test "a player that leaves the bus is no longer followed" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    var rig: Rig = undefined;
    try rig.init(daemon);
    defer rig.deinit();
    var fake = try Fake.start(daemon, "spotify");
    defer fake.stop();
    _ = try fake.all(&.{ song, "play" });
    try rig.until(Titled{ .title = "Tin Lantern" });

    const waiting = try fake.do("wait 100");
    const quit = try fake.do("quit");
    try std.testing.expect(quit.t - waiting.t >= 100);
    try rig.until(Silent{});
    try std.testing.expectEqual(null, rig.player.position(bus.monotonicMs()));
}

test "the timing files hold the word and line times the manual check relies on" {
    const gpa = std.testing.allocator;
    var words = try lyrics.lrc.parse(gpa, @embedFile("data/words.lrc"));
    defer words.deinit(gpa);
    try std.testing.expectEqual(4, words.lines.len);
    for (words.lines, 0..) |line, i| {
        const start: i64 = 2000 + 4000 * @as(i64, @intCast(i));
        try std.testing.expectEqual(start, line.start);
        try std.testing.expectEqual(4, line.words.len);
        for (line.words, 0..) |word, j| {
            try std.testing.expectEqual(start + 500 * @as(i64, @intCast(j)), word.start);
            try std.testing.expectEqual(word.start + 500, word.end);
        }
    }
    var plain = try lyrics.lrc.parse(gpa, @embedFile("data/plain.lrc"));
    defer plain.deinit(gpa);
    try std.testing.expectEqual(4, plain.lines.len);
    for (plain.lines, 0..) |line, i| {
        try std.testing.expectEqual(2000 + 4000 * @as(i64, @intCast(i)), line.start);
        try std.testing.expectEqual(0, line.words.len);
    }
}
