//! What one lookup may ask of the services and take from them: the most requests,
//! copies of refused lyrics, and the time the sources after a find are given.

const std = @import("std");
const testing = std.testing;
const types = @import("types");
const preferences = @import("preferences");
const fixtures = @import("lookup_tests.zig");
const qqmusic_fixtures = @import("lookup_qqmusic_tests.zig");

const gpa = testing.allocator;
const Bench = fixtures.Bench;
const netease_none = fixtures.netease_none;
const netease_one = fixtures.netease_one;
const netease_words = fixtures.netease_words;
const netease_line = fixtures.netease_line;
const netease_nothing = fixtures.netease_nothing;
const neteaseSong = fixtures.neteaseSong;
const neteaseFound = fixtures.neteaseFound;
const kugou_download = fixtures.kugou_download;
const kugou_one = fixtures.kugou_one;
const kugou_none = fixtures.kugou_none;
const kugou_words = fixtures.kugou_words;
const kugou_line = fixtures.kugou_line;
const kugouSong = fixtures.kugouSong;
const kugouFound = fixtures.kugouFound;
const lrclib_search = fixtures.lrclib_search;
const lrclib_lyrics = fixtures.lrclib_lyrics;
const lrclib_none = fixtures.lrclib_none;
const lrclib_one = fixtures.lrclib_one;
const lrclibSong = fixtures.lrclibSong;
const playing = fixtures.playing;
const traditional = fixtures.traditional;

/// Three results that fit at every service, none with lyrics, and for `traditional`
/// nothing for the query as written. The URL names a song too.
fn expectMost(bench: *Bench, comptime count: usize, requests: usize) !void {
    comptime var netease: []const u8 = neteaseSong("1", "270000") ++ "";
    comptime var kugou: []const u8 = kugouSong("1") ++ "";
    comptime var qqmusic: []const u8 = qqmusic_fixtures.song("1") ++ "";
    comptime var lrclib: []const u8 = lrclibSong("1") ++ "";
    inline for (2..count + 1) |i| {
        const id = std.fmt.comptimePrint("{d}", .{i});
        netease = netease ++ "," ++ comptime neteaseSong(id, "270000");
        kugou = kugou ++ "," ++ comptime kugouSong(id);
        qqmusic = qqmusic ++ "," ++ comptime qqmusic_fixtures.song(id);
        lrclib = lrclib ++ "," ++ comptime lrclibSong(id);
    }
    bench.sources = (preferences.Search{}).sources;
    bench.replies = &.{
        .{ .at = "s=%E6%99%B4%E5%A4%A9%20%E5%91%A8%E6%9D%B0%E5%80%AB", .body = netease_none.body },
        .{ .at = "keyword=%E5%91%A8%E6%9D%B0%E5%80%AB%20-%20%E6%99%B4%E5%A4%A9", .body = kugou_none.body },
        .{ .at = "key=%E6%99%B4%E5%A4%A9%20%E5%91%A8%E6%9D%B0%E5%80%AB", .body = qqmusic_fixtures.found("{\"id\":\"77\"}").body },
        .{ .at = "%5B77%5D", .body = qqmusic_fixtures.details("{\"id\":77,\"name\":\"x\"}").body },
        .{ .at = "q=%E6%99%B4%E5%A4%A9%20%E5%91%A8%E6%9D%B0%E5%80%AB", .body = lrclib_none.body },
        neteaseFound(netease),
        netease_nothing,
        kugouFound(kugou),
        .{ .at = kugou_download, .body = "{\"status\":200}" },
        qqmusic_fixtures.suggested,
        qqmusic_fixtures.details(qqmusic),
        .{ .at = qqmusic_fixtures.words_at, .body = "{\"code\":0,\"lyric\":{\"code\":0,\"data\":{\"lyric\":\"\"}}}" },
        .{ .at = lrclib_search, .body = "[" ++ lrclib ++ "]" },
        .{ .at = lrclib_lyrics, .body = "{}" },
    };
    var track = traditional;
    track.url = "https://music.163.com/#/song?id=99";
    try bench.expectNone(track, .missing, requests);
}

test "one song causes at most 19 requests, and 43 once lyrics were refused" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    try expectMost(&bench, 3, 19);
    var track = traditional;
    track.url = "https://music.163.com/#/song?id=99";
    // Any refusal; the answers without lyrics are forgotten with the old store.
    bench.deinit();
    try bench.init();
    try bench.store.refuse(gpa, track, .{ .provider = .local, .id = "" });
    try expectMost(&bench, 9, 43);
}

/// A download of LRC with one line, "copy" at 1 s, under a header of its own.
const kugou_copy = "{\"status\":200,\"content\":\"W3RpOnhdClswMDowMS4wMF1jb3B5Cg==\"}";

test "after a refusal, copies of the refused lyrics are passed over" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const copies = comptime kugouSong("1") ++ "," ++ kugouSong("2") ++ "," ++ kugouSong("3") ++ "," ++ kugouSong("4");
    bench.replies = &.{
        netease_none,
        kugouFound(copies),
        lrclib_none,
        .{ .at = "id=4&", .body = kugou_line.body },
        .{ .at = kugou_download, .body = kugou_copy },
    };
    // NetEase's search, Kugou's and two downloads; LRCLIB cannot better line times.
    try bench.expect(playing, .kugou, "copy", 4);
    try bench.store.refuse(gpa, playing, .{ .provider = .kugou, .id = "1:k" });
    // The second and third are the first again, and only the fourth differs.
    var answer = try bench.lookUp(playing);
    defer answer.lyrics.deinit(gpa);
    try testing.expectEqualStrings("酷狗一行", answer.lyrics.lines[0].text);
    try testing.expectEqualStrings("4:k", answer.lyrics.song.?.id);
}

test "a copy of refused lyrics is not taken from a doubtful result either" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    var track = playing;
    track.title = "晴天 (Live)";
    try bench.store.saveLyrics(.{ .provider = .kugou, .id = "1:k" }, .{ .format = .lrc, .text = "[00:01.00]copy" }, 0);
    try bench.store.refuse(gpa, track, .{ .provider = .kugou, .id = "1:k" });
    bench.replies = &.{ netease_none, kugouFound("{\"id\":\"2\",\"accesskey\":\"k\",\"song\":\"晴天 (2004 Live)\",\"singer\":\"周杰伦\",\"duration\":270000}"), lrclib_none, .{ .at = kugou_download, .body = kugou_copy } };
    try bench.expectNone(track, .missing, 4);
}

test "once line times are held, the other sources are given only so long" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ netease_one, netease_line, kugou_one, kugou_words };
    try bench.expect(playing, .kugou, "酷狗", 4);
    // The first two before anything was held, at the client's own limit.
    try testing.expectEqualSlices(bool, &.{ false, false, true, true }, bench.limited.items);
    for (bench.limits.items) |limit| try testing.expect(limit > 0 and limit <= 3_000);

    // No time left: what is held is the answer, and nothing more is asked.
    bench.deinit();
    try bench.init();
    bench.replies = &.{ netease_one, netease_line, kugou_one, kugou_words };
    bench.patience = 0;
    try bench.expect(playing, .netease, "网易一行", 2);
}

test "a source that is off is not asked for a person's choice, but the cache is used" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const song: types.SongId = .{ .provider = .netease, .id = "7" };
    _ = try bench.store.choose(gpa, playing, song, .person);
    bench.sources = .{ .{ .provider = .netease, .enabled = false }, .{ .provider = .kugou }, .{ .provider = .qqmusic, .enabled = false }, .{ .provider = .lrclib } };
    bench.replies = &.{netease_words};
    var answer = try bench.lookUp(playing);
    defer if (answer == .lyrics) answer.lyrics.deinit(gpa);
    try testing.expectEqual(.missing, std.meta.activeTag(answer));
    try testing.expectEqual(0, bench.urls.items.len);

    // Fetched while the source is on, then off again: for the choice and for a URL that
    // names the song, the cache serves.
    const off = bench.sources;
    bench.sources = (preferences.Settings{}).sources;
    var fetched = try bench.lookUp(playing);
    defer if (fetched == .lyrics) fetched.lyrics.deinit(gpa);
    bench.sources = off;
    var named = traditional;
    named.url = "https://music.163.com/#/song?id=7";
    for ([_]types.Track{ playing, named }) |track| {
        var cached = try bench.lookUp(track);
        defer if (cached == .lyrics) cached.lyrics.deinit(gpa);
        try testing.expectEqual(.lyrics, std.meta.activeTag(cached));
        try testing.expectEqual(0, bench.urls.items.len);
    }
}

test "with every source off nothing is asked" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.sources = .{ .{ .provider = .netease, .enabled = false }, .{ .provider = .kugou, .enabled = false }, .{ .provider = .qqmusic, .enabled = false }, .{ .provider = .lrclib, .enabled = false } };
    bench.replies = &.{ netease_one, netease_words };
    try bench.expectNone(playing, .missing, 0);
}

test "kept text of nothing but credits counts as no lyrics" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    try bench.store.saveLyrics(.{ .provider = .netease, .id = "1" }, .{ .format = .lrc, .text = "[00:01.00]词：阿岚" }, 0);
    const line: fixtures.Reply = .{ .at = lrclib_lyrics, .body = "{\"syncedLyrics\":\"[00:01.00]line\"}" };
    bench.replies = &.{ netease_one, kugou_none, lrclib_one, line };
    var answer = try bench.lookUp(playing);
    defer answer.lyrics.deinit(testing.allocator);
    try testing.expectEqual(.lrclib, answer.lyrics.song.?.provider);
}
