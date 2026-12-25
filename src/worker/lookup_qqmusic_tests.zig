//! QQ Music among the sources of a lookup, and its replies.

const std = @import("std");
const testing = std.testing;
const types = @import("types");
const preferences = @import("preferences");
const lyrics = @import("lyrics");
const fixtures = @import("lookup_tests.zig");

const Bench = fixtures.Bench;
const Reply = fixtures.Reply;

const search = "c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg";
pub const songs_at = "u.y.qq.com/cgi-bin/musicu.fcg?data=";
/// Also in `songs_at`, whose reply has to come before.
pub const words_at = "u.y.qq.com/cgi-bin/musicu.fcg";

pub fn song(comptime id: []const u8) []const u8 {
    return "{\"id\":" ++ id ++ ",\"name\":\"晴天\",\"singer\":[{\"name\":\"周杰伦\"}],\"interval\":270}";
}

/// What the search field suggests: one entry for songs told by `details`, or none.
pub fn found(comptime entry: []const u8) Reply {
    return .{ .at = search, .body = "{\"code\":0,\"data\":{\"song\":{\"itemlist\":[" ++ entry ++ "]}}}" };
}

pub const suggested = found("{\"id\":\"1\"}");

pub fn details(comptime songs: []const u8) Reply {
    return .{ .at = songs_at, .body = "{\"code\":0,\"songs\":{\"code\":0,\"data\":{\"tracks\":[" ++ songs ++ "]}}}" };
}

test "word times and the translation of QQ Music win over line times" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const arena = bench.arena.allocator();
    bench.sources = (preferences.Search{}).sources;
    const words = try arena.print("{{\"code\":0,\"lyric\":{{\"code\":0,\"data\":{{\"lyric\":\"{s}\",\"trans\":\"{s}\"}}}}}}", .{
        try lyrics.qrc.encode(arena, "<?xml?><Lyric_1 LyricContent=\"[1000,900]QQ(1000,500)行(1500,400)\n\"/>"),
        try lyrics.qrc.encode(arena, "[00:01.00]譯文"),
    });
    bench.replies = &.{ fixtures.netease_one, fixtures.netease_line, fixtures.kugou_one, fixtures.kugou_line, suggested, details(song("3")), .{ .at = words_at, .body = words } };
    // From the service, then from the cache.
    for ([_]usize{ 7, 0 }) |requests| {
        var answer = try bench.lookUp(fixtures.playing);
        defer answer.lyrics.deinit(testing.allocator);
        const line = answer.lyrics.lines[0];
        try testing.expectEqualStrings("QQ行", line.text);
        try testing.expectEqual(2, line.words.len);
        try testing.expectEqualStrings("譯文", line.translation.?);
        try testing.expectEqualDeep(types.SongId{ .provider = .qqmusic, .id = "3" }, answer.lyrics.song.?);
        try testing.expectEqual(requests, bench.urls.items.len);
    }
}

test "a source that fails while others answer is left alone for a while, and nothing found is no lost connection" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.sources = (preferences.Search{}).sources;
    bench.replies = &.{ fixtures.netease_none, fixtures.kugou_none, fixtures.lrclib_none };
    try bench.expectNone(fixtures.playing, .missing, 4);
    try bench.expectNone(fixtures.playing, .missing, 3);
    // It is asked again after its rest.
    bench.rests.set(.qqmusic, 0);
    bench.replies = &.{ fixtures.netease_none, fixtures.kugou_none, found(""), fixtures.lrclib_none };
    try bench.expectNone(fixtures.playing, .missing, 4);
}

test "sources that fail after the last answer do not rest: the network may have gone" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.sources = (preferences.Search{}).sources;
    bench.replies = &.{fixtures.netease_none};
    for (0..2) |_| try bench.expectNone(fixtures.playing, .missing, 4);
}

test "when no source answers it is the network, and each is asked again the next time" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.sources = (preferences.Search{}).sources;
    for (0..2) |_| try bench.expectNone(fixtures.playing, .offline, 4);
}
