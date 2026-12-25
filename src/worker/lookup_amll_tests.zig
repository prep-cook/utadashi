//! AMLL's lyrics in place of a service's. The files are made up, in the shape of the real ones.

const std = @import("std");
const testing = std.testing;
const types = @import("types");
const preferences = @import("preferences");
const source = @import("source");
const fixtures = @import("lookup_tests.zig");

const Bench = fixtures.Bench;
const Reply = fixtures.Reply;
const gpa = testing.allocator;
const playing = fixtures.playing;

const github = "raw.githubusercontent.com";
const jsdelivr = "cdn.jsdelivr.net";

/// What the bench was asked of AMLL, in its arena.
pub const Asked = struct {
    urls: std.ArrayList([]const u8) = .empty,
    limits: std.ArrayList(c_long) = .empty,
    /// Kept from one lookup to the next, as the worker does.
    rests: types.Ms = 0,
};

/// The bench's answer to a request to AMLL: without a reply of its own, 404.
pub fn send(bench: *Bench, allocator: std.mem.Allocator, request: source.http.Request) anyerror![]u8 {
    try bench.amll.urls.append(bench.arena.allocator(), try bench.arena.allocator().dupe(u8, request.url));
    if (request.timeout_ms) |limit| try bench.amll.limits.append(bench.arena.allocator(), limit);
    return bench.reply(allocator, request.url, error.NotFound);
}

/// A duet with background vocals; unprefixed `div` as the database writes it.
fn file(comptime first: []const u8, comptime second: []const u8) []const u8 {
    return "<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:ttm=\"http://www.w3.org/ns/ttml#metadata\"><head><metadata xmlns=\"\">" ++
        "<ttm:agent type=\"person\" xml:id=\"v1\"/><ttm:agent type=\"other\" xml:id=\"v2\"/></metadata></head>" ++
        "<body dur=\"00:09.000\"><div xmlns=\"\" begin=\"00:01.100\" end=\"00:09.000\">" ++
        "<p begin=\"00:01.100\" end=\"00:03.000\" ttm:agent=\"v1\"><span begin=\"00:01.100\" end=\"00:02.000\">paper</span> " ++
        "<span begin=\"00:02.000\" end=\"00:03.000\">boats</span>" ++ first ++
        "<span ttm:role=\"x-bg\"><span begin=\"00:02.500\" end=\"00:03.000\">(float)</span></span></p>" ++
        "<p begin=\"00:05.000\" end=\"00:09.000\" ttm:agent=\"v2\"><span begin=\"00:05.000\" end=\"00:09.000\">drift</span>" ++ second ++ "</p>" ++
        "</div></body></tt>";
}

fn translated(comptime text: []const u8) []const u8 {
    return "<span ttm:role=\"x-translation\" xml:lang=\"zh-CN\">" ++ text ++ "</span><span ttm:role=\"x-roman\">ro ma</span>";
}

const hand: Reply = .{ .at = github, .body = file(translated("纸船"), translated("漂")) };
const bare: Reply = .{ .at = github, .body = file("", "") };

fn expectLines(bench: *Bench, track: types.Track, first: []const u8, translation: ?[]const u8) !void {
    var answer = try bench.lookUp(track);
    try testing.expect(answer == .lyrics);
    defer answer.lyrics.deinit(gpa);
    const line = answer.lyrics.lines[0];
    try testing.expectEqualStrings(first, line.text);
    if (translation) |want| try testing.expectEqualStrings(want, line.translation.?) else try testing.expectEqual(null, line.translation);
}

test "AMLL's words and translation replace the service's, under the service's song, and are kept" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ fixtures.netease_one, fixtures.netease_words, hand };
    // From AMLL, then from the cache.
    for ([_]usize{ 1, 0 }) |requests| {
        var answer = try bench.lookUp(playing);
        defer answer.lyrics.deinit(gpa);
        try testing.expectEqual(requests, bench.amll.urls.items.len);
        try testing.expectEqualDeep(types.SongId{ .provider = .netease, .id = "1" }, answer.lyrics.song.?);
        const line = answer.lyrics.lines[0];
        try testing.expectEqualStrings("paper boats", line.text);
        try testing.expectEqual(2, line.words.len);
        try testing.expectEqual(1100, line.start);
        try testing.expectEqualStrings("纸船", line.translation.?);
        try testing.expectEqualStrings("漂", answer.lyrics.lines[1].translation.?);
    }
}

test "without a translation of AMLL's the service's goes beside the lines it fits" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ fixtures.netease_one, fixtures.netease_words, bare };
    // The service's line at 1.0 s is within reach of AMLL's at 1.1 s, and of no other.
    for (0..2) |_| {
        var answer = try bench.lookUp(playing);
        defer answer.lyrics.deinit(gpa);
        try testing.expectEqualStrings("译文", answer.lyrics.lines[0].translation.?);
        try testing.expectEqual(null, answer.lyrics.lines[1].translation);
    }
}

test "a song AMLL lacks, or has without word times, keeps the service's text and is not asked again" {
    const empty: Reply = .{ .at = github, .body = "<tt><body></body></tt>" };
    for ([_][]const Reply{
        &.{ fixtures.netease_one, fixtures.netease_words },
        &.{ fixtures.netease_one, fixtures.netease_words, empty },
    }) |replies| {
        var bench: Bench = undefined;
        try bench.init();
        defer bench.deinit();
        bench.replies = replies;
        for ([_]usize{ 1, 0 }) |requests| {
            try expectLines(&bench, playing, "words", "译文");
            try testing.expectEqual(requests, bench.amll.urls.items.len);
        }
    }
}

test "the second base is asked only when the first cannot be reached" {
    const mirror: Reply = .{ .at = jsdelivr, .body = hand.body };
    for ([_]anyerror{ error.Offline, error.Timeout, error.TransferFailed }) |err| {
        var bench: Bench = undefined;
        try bench.init();
        defer bench.deinit();
        bench.replies = &.{ fixtures.netease_one, fixtures.netease_words, .{ .at = github, .fails = err }, mirror };
        try expectLines(&bench, playing, "paper boats", "纸船");
        try testing.expectEqual(2, bench.amll.urls.items.len);
    }
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ fixtures.netease_one, fixtures.netease_words, .{ .at = github, .fails = error.Refused }, mirror };
    try expectLines(&bench, playing, "words", "译文");
    try testing.expectEqual(1, bench.amll.urls.items.len);
}

test "once neither base could be reached AMLL is left alone for a while" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ fixtures.netease_one, fixtures.netease_words, .{ .at = github, .fails = error.Offline }, .{ .at = jsdelivr, .fails = error.Timeout } };
    for ([_]usize{ 2, 0 }) |requests| {
        try expectLines(&bench, playing, "words", "译文");
        try testing.expectEqual(requests, bench.amll.urls.items.len);
    }
    bench.amll.rests = 0;
    bench.replies = &.{hand};
    try expectLines(&bench, playing, "paper boats", "纸船");
}

test "a request that failed, or a reply that is no TTML, is asked again and fails nothing" {
    const offline = [_]Reply{ fixtures.netease_one, fixtures.netease_words, .{ .at = github, .fails = error.Offline }, .{ .at = jsdelivr, .fails = error.Refused } };
    const portal = [_]Reply{ fixtures.netease_one, fixtures.netease_words, .{ .at = github, .body = "<html><p>sign in" } };
    for ([_][]const Reply{ &offline, &portal }, [_]usize{ 2, 1 }) |replies, requests| {
        var bench: Bench = undefined;
        try bench.init();
        defer bench.deinit();
        bench.replies = replies;
        for (0..2) |_| {
            try expectLines(&bench, playing, "words", "译文");
            try testing.expectEqual(requests, bench.amll.urls.items.len);
        }
    }
}

test "a change of song during the request to AMLL ends the lookup" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ fixtures.netease_one, fixtures.netease_words, .{ .at = github, .fails = error.Cancelled } };
    try testing.expectError(error.Cancelled, bench.lookUp(playing));
}

test "AMLL has its own time, also when the search's patience is spent" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.patience = 0;
    bench.replies = &.{ fixtures.netease_one, fixtures.netease_line, .{ .at = github, .fails = error.Timeout }, .{ .at = jsdelivr, .body = hand.body } };
    try expectLines(&bench, playing, "paper boats", "纸船");
    const limits = bench.amll.limits.items;
    try testing.expectEqual(2, limits.len);
    try testing.expect(limits[0] > 500 and limits[0] <= 1_000);
    try testing.expect(limits[1] > 1_000 and limits[1] <= 1_500);
}

test "QQ Music's song is asked for in its own folder, another source's not at all" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ fixtures.kugou_one, fixtures.kugou_line, hand };
    bench.sources = .{ .{ .provider = .kugou }, .{ .provider = .netease, .enabled = false }, .{ .provider = .qqmusic, .enabled = false }, .{ .provider = .lrclib, .enabled = false } };
    var answer = try bench.lookUp(playing);
    answer.lyrics.deinit(gpa);
    try testing.expectEqual(0, bench.amll.urls.items.len);

    _ = try bench.store.choose(gpa, playing, .{ .provider = .qqmusic, .id = "3" }, .person);
    try bench.store.saveLyrics(.{ .provider = .qqmusic, .id = "3" }, .{ .format = .lrc, .text = "[00:01.00]qq" }, 1);
    bench.sources = (preferences.Search{}).sources;
    try expectLines(&bench, playing, "paper boats", "纸船");
    try testing.expect(std.mem.endsWith(u8, bench.amll.urls.items[0], "/qq-lyrics/3.ttml"));
}

test "a source that is off asks nothing of AMLL for its cached song" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    _ = try bench.store.choose(gpa, playing, .{ .provider = .netease, .id = "1" }, .person);
    try bench.store.saveLyrics(.{ .provider = .netease, .id = "1" }, .{ .format = .lrc, .text = "[00:01.00]kept" }, 1);
    bench.sources = .{ .{ .provider = .netease, .enabled = false }, .{ .provider = .kugou }, .{ .provider = .qqmusic }, .{ .provider = .lrclib } };
    bench.replies = &.{hand};
    try expectLines(&bench, playing, "kept", null);
    try testing.expectEqual(0, bench.amll.urls.items.len);
}

test "an adjustment set on the song stays on it, whichever text is shown" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ fixtures.netease_one, fixtures.netease_words, hand };
    try bench.store.adjust(gpa, playing, .{ .provider = .netease, .id = "1" }, 700);
    var answer = try bench.lookUp(playing);
    defer answer.lyrics.deinit(gpa);
    try testing.expectEqualStrings("paper boats", answer.lyrics.lines[0].text);
    try testing.expectEqual(700, answer.lyrics.adjustment);
}
