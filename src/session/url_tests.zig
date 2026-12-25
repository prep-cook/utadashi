//! What the session makes of a URL, which a player may tell late, hold over or renew.

const std = @import("std");
const types = @import("types");
const Session = @import("session.zig").Session;
const oneLine = @import("tests.zig").oneLine;

const Track = types.Track;
const testing = std.testing;

test "the URL of the song before is not taken for the next one" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    var track: Track = .{ .title = "a", .artist = "x", .url = "u1" };
    try testing.expectEqual(1, try session.follow(track));
    track.title = "b";
    try testing.expectEqual(2, try session.follow(track));
    try testing.expectEqualStrings("", session.track.?.url);
    try testing.expectEqual(null, try session.follow(track));
    // The new song's own URL, told late.
    track.url = "u2";
    try testing.expectEqual(null, try session.follow(track));
    try testing.expectEqualStrings("u2", session.track.?.url);
    // The artist alone changes first: still the next song.
    track.artist = "y";
    try testing.expectEqual(3, try session.follow(track));
    try testing.expectEqualStrings("", session.track.?.url);
    // Played again later, and repeated, a song has its URL.
    _ = try session.follow(.{ .title = "a", .artist = "x", .url = "u1" });
    _ = try session.follow(null);
    _ = try session.follow(.{ .title = "a", .artist = "x", .url = "u1" });
    try testing.expectEqualStrings("u1", session.track.?.url);
}

test "an artist told after the URL leaves the song its URL" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    var track: Track = .{ .title = "a", .url = "u1" };
    _ = try session.follow(track);
    track.artist = "x";
    try testing.expectEqual(2, try session.follow(track));
    try testing.expectEqualStrings("u1", session.track.?.url);
}

test "a file whose title is told late keeps its URL" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    _ = try session.follow(.{ .title = "01 a.flac", .url = "file:///01%20a.flac" });
    try testing.expectEqual(2, try session.follow(.{ .title = "a", .artist = "x", .url = "file:///01%20a.flac" }));
    try testing.expectEqualStrings("file:///01%20a.flac", session.track.?.url);
}

test "an album or URL told late leaves the lyrics on screen" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    var track: Track = .{ .title = "a", .artist = "x" };
    const sequence = (try session.follow(track)).?;
    _ = session.deliver(sequence, .{ .lyrics = try oneLine("la") });
    track.url = "u";
    track.album = "b";
    try testing.expectEqual(null, try session.follow(track));
    try testing.expectEqualStrings("u", session.track.?.url);
    try testing.expectEqualStrings("b", session.track.?.album);
}

test "a URL told anew for the same recording restarts nothing and is kept" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    var track: Track = .{ .title = "a", .artist = "x", .url = "https://example.test/a?key=1" };
    const sequence = (try session.follow(track)).?;
    _ = session.deliver(sequence, .offline);
    session.retryLater(0);
    const due = session.retry_due.?;
    for ([_][]const u8{ "https://example.test/a?key=2", "", "https://example.test/a?key=3" }) |url| {
        track.url = url;
        try testing.expectEqual(null, try session.follow(track));
        try testing.expectEqualStrings(url, session.track.?.url);
        try testing.expectEqual(due, session.retry_due.?);
        try testing.expectEqual(.offline, std.meta.activeTag(session.at(0).view));
    }
}

test "a URL that names another file or another song of a provider is looked up" {
    const Case = struct { []const u8, []const u8, bool };
    for ([_]Case{
        .{ "file:///a.flac", "file:///b.flac", true },
        .{ "file:///a.flac", "https://example.test/a", true },
        .{ "https://music.163.com/#/song?id=7", "https://music.163.com/#/song?id=8", true },
        .{ "https://music.163.com/#/song?id=7", "https://example.test/a", true },
        .{ "https://music.163.com/#/song?id=7", "https://y.music.163.com/m/song?id=7&from=x", false },
    }) |case| {
        var session: Session = .init(testing.allocator);
        defer session.deinit();
        var track: Track = .{ .title = "a", .artist = "x", .url = case[0] };
        const sequence = (try session.follow(track)).?;
        _ = session.deliver(sequence, .{ .lyrics = try oneLine("la") });
        track.url = case[1];
        try testing.expectEqual(if (case[2]) sequence + 1 else null, try session.follow(track));
        try testing.expectEqualStrings(case[1], session.track.?.url);
    }
}

test "a URL told late that leads to the song's own lyrics is looked up" {
    for ([_][]const u8{ "file:///a.flac", "https://music.163.com/#/song?id=7" }) |url| {
        var session: Session = .init(testing.allocator);
        defer session.deinit();
        var track: Track = .{ .title = "a", .artist = "x" };
        const sequence = (try session.follow(track)).?;
        _ = session.deliver(sequence, .{ .lyrics = try oneLine("la") });
        track.url = url;
        try testing.expectEqual(sequence + 1, try session.follow(track));
    }
}
