//! Tests of what is known about the players.

const std = @import("std");
const types = @import("types");
const selection = @import("selection.zig");
const tracking = @import("tracker.zig");

const Ms = types.Ms;
const Tracker = tracking.Tracker;
const Player = tracking.Player;
const Snapshot = tracking.Snapshot;
const first_read_waits = tracking.first_read_waits;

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
