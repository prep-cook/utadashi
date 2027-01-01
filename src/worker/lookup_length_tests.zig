//! Which lyrics win by the length of their song, which of the sources a second query goes
//! to, and songs without words.

const std = @import("std");
const testing = std.testing;
const types = @import("types");
const fixtures = @import("lookup_tests.zig");
const qqmusic_fixtures = @import("lookup_qqmusic_tests.zig");
const lyrics = @import("lyrics");

const Bench = fixtures.Bench;
const Reply = fixtures.Reply;
const gpa = testing.allocator;
const playing = fixtures.playing;
const traditional = fixtures.traditional;
const neteaseSong = fixtures.neteaseSong;
const neteaseFound = fixtures.neteaseFound;
const netease_one = fixtures.netease_one;
const netease_none = fixtures.netease_none;
const netease_words = fixtures.netease_words;
const netease_line = fixtures.netease_line;
const kugou_one = fixtures.kugou_one;
const kugou_none = fixtures.kugou_none;
const kugou_words = fixtures.kugou_words;
const kugou_line = fixtures.kugou_line;
const lrclib_one = fixtures.lrclib_one;
const lrclib_none = fixtures.lrclib_none;
const lrclib_line: Reply = .{ .at = fixtures.lrclib_lyrics, .body = "{\"syncedLyrics\":\"[00:01.00]lrclib line\"}" };
const netease_wordless: Reply = .{ .at = fixtures.netease_lyrics, .body = "{\"code\":200,\"pureMusic\":true,\"lrc\":{\"lyric\":\"\"}}" };

/// 周杰倫, as the first query for `traditional` has it at every source.
const as_written = "%E5%91%A8%E6%9D%B0%E5%80%AB";

fn kugouOf(comptime ms: []const u8) Reply {
    return fixtures.kugouFound("{\"id\":\"9\",\"accesskey\":\"k\",\"song\":\"晴天\",\"singer\":\"周杰伦\",\"duration\":" ++ ms ++ "}");
}

fn expectSong(bench: *Bench, track: types.Track, id: []const u8, requests: usize) !void {
    var answer = try bench.lookUp(track);
    try testing.expect(answer == .lyrics);
    defer answer.lyrics.deinit(gpa);
    try testing.expectEqualStrings(id, answer.lyrics.song.?.id);
    try testing.expectEqual(requests, bench.urls.items.len);
}

test "word times of another length wait for the other sources, and the nearest length wins" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const off = neteaseFound(neteaseSong("1", "273000"));
    bench.replies = &.{ off, netease_words, kugou_none, lrclib_one, lrclib_line };
    try bench.expect(playing, .lrclib, "lrclib line", 5);
    // Nobody has a nearer one.
    bench.deinit();
    try bench.init();
    bench.replies = &.{ off, netease_words, kugou_none, lrclib_none };
    try bench.expect(playing, .netease, "words", 4);
}

test "LRCLIB is asked next once lyrics of another length are held, and word times still win" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ neteaseFound(neteaseSong("1", "273000")), netease_words, lrclib_one, lrclib_line, kugou_one, kugou_words };
    try bench.expect(playing, .kugou, "酷狗", 6);
    try testing.expect(std.mem.find(u8, bench.urls.items[2], fixtures.lrclib_search) != null);
}

test "less than a step apart word times win, and beyond it the nearer line times" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const near = neteaseFound(neteaseSong("1", "270100"));
    bench.replies = &.{ near, netease_line, kugouOf("271400"), kugou_words };
    try bench.expect(playing, .kugou, "酷狗", 4);
    // Kugou's text is asked for, but nothing tells that its line starts with the other's.
    bench.deinit();
    try bench.init();
    var other = playing;
    other.duration = 269_800;
    bench.replies = &.{ near, netease_line, kugouOf("271400"), kugou_words };
    try bench.expect(other, .netease, "网易一行", 4);
}

test "the results of one source are tried from the nearest length on" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const album = ",\"album\":{\"name\":\"叶惠美\"}}";
    const three = comptime "{\"id\":1,\"name\":\"晴天\",\"artists\":[{\"name\":\"周杰伦\"}],\"duration\":276000" ++ album ++ "," ++
        "{\"id\":2,\"name\":\"晴天\",\"artists\":[{\"name\":\"周杰伦\"}],\"duration\":275000" ++ album ++ "," ++ neteaseSong("3", "270000");
    var track = playing;
    track.album = "叶惠美";
    bench.replies = &.{ neteaseFound(three), netease_words };
    try expectSong(&bench, track, "3", 2);
}

test "line times of the player's album are not given up for word times of another" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const two = comptime "{\"id\":1,\"name\":\"晴天\",\"artists\":[{\"name\":\"周杰伦\"}],\"duration\":270000,\"album\":{\"name\":\"叶惠美\"}}," ++ neteaseSong("2", "270000");
    bench.replies = &.{ neteaseFound(two), .{ .at = "yv=1&id=1", .body = netease_line.body }, netease_words, kugou_none, lrclib_none };
    var track = playing;
    track.album = "叶惠美";
    try expectSong(&bench, track, "1", 3);
    // The player names no album, so nothing sets the first apart.
    const replies = bench.replies;
    bench.deinit();
    try bench.init();
    bench.replies = replies;
    try expectSong(&bench, playing, "2", 3);
}

test "a song without a length comes after one that is near" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ neteaseFound(neteaseSong("1", "null")), netease_words, kugou_none, lrclib_one, lrclib_line };
    try bench.expect(playing, .lrclib, "lrclib line", 5);

    // Also after one that is as far off as is still taken.
    bench.deinit();
    try bench.init();
    const far: Reply = .{ .at = lrclib_one.at, .body = "[{\"id\":5,\"trackName\":\"晴天\",\"artistName\":\"周杰伦\",\"duration\":277.6,\"syncedLyrics\":\"[00:01.00]x\"}]" };
    bench.replies = &.{ neteaseFound(neteaseSong("1", "null")), netease_words, kugou_none, far, lrclib_line };
    try bench.expect(playing, .lrclib, "lrclib line", 5);
}

test "another cut is not shown, and its lyrics are not asked for" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ neteaseFound(neteaseSong("1", "278000")), netease_words, kugou_none, lrclib_none };
    try bench.expectNone(playing, .missing, 3);
    bench.replies = &.{ neteaseFound(neteaseSong("1", "277999")), netease_words, kugou_none, lrclib_none };
    try bench.expect(playing, .netease, "words", 4);
}

test "where the player tells no length the first word times are taken" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    var track = playing;
    track.duration = null;
    bench.replies = &.{ neteaseFound(neteaseSong("1", "285000")), netease_words, kugou_one, kugou_words };
    try bench.expect(track, .netease, "words", 2);
}

test "the second query goes to every source when the first found no lyrics" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    // NetEase has the song without lyrics, Kugou has it under its Simplified name only.
    const kugou_written: Reply = .{ .at = "keyword=" ++ as_written, .body = kugou_none.body };
    bench.replies = &.{ netease_one, fixtures.netease_nothing, kugou_written, kugou_one, kugou_words, lrclib_none };
    try bench.expect(traditional, .kugou, "酷狗", 7);

    // Another cut is nothing usable either.
    bench.deinit();
    try bench.init();
    bench.replies = &.{ neteaseFound(neteaseSong("1", "285000")), kugou_written, kugou_one, kugou_words, lrclib_none };
    try bench.expect(traditional, .kugou, "酷狗", 6);
}

test "lyrics found under the second query leave the other sources their second query" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.sources = .{ .{ .provider = .kugou }, .{ .provider = .netease }, .{ .provider = .qqmusic, .enabled = false }, .{ .provider = .lrclib, .enabled = false } };
    const kugou_written: Reply = .{ .at = "keyword=" ++ as_written, .body = kugou_none.body };
    const netease_written: Reply = .{ .at = as_written, .body = neteaseFound(neteaseSong("7", "270000")).body };
    const wordless: Reply = .{ .at = "id=7", .body = fixtures.netease_nothing.body };
    bench.replies = &.{ kugou_written, netease_written, wordless, kugouOf("274000"), kugou_line, netease_one, netease_words };
    // The searches of both twice, and three texts.
    try bench.expect(traditional, .netease, "words", 7);
}

test "a source whose results were tried without finding lyrics is not searched again" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const two = comptime neteaseSong("1", "270000") ++ "," ++ neteaseSong("2", "270000");
    bench.replies = &.{ neteaseFound(two), fixtures.netease_nothing, kugou_none, lrclib_none };
    // NetEase's search and two songs, then twice the searches of the others.
    try bench.expectNone(traditional, .missing, 7);
}

test "after line times the second query goes to the sources that had nothing" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const kugou_written: Reply = .{ .at = "keyword=" ++ as_written, .body = kugou_none.body };
    bench.replies = &.{ netease_one, netease_line, kugou_written, kugou_one, kugou_words, lrclib_none };
    // NetEase twice, Kugou's two searches and its text.
    try bench.expect(traditional, .kugou, "酷狗", 5);

    // Both had line times: neither is asked again.
    bench.deinit();
    try bench.init();
    bench.replies = &.{ netease_one, netease_line, kugou_one, kugou_line, lrclib_none };
    try bench.expect(traditional, .netease, "网易一行", 4);
}

test "a song that failed under the first query is not asked for under the second" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ netease_one, .{ .at = fixtures.netease_lyrics, .fails = error.Timeout }, kugou_none, lrclib_none };
    try bench.expectNone(traditional, .offline, 7);
}

test "a song that has no words ends the lookup, also from the cache" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ neteaseFound(neteaseSong("1", "267500")), netease_wordless, kugou_one, kugou_words, lrclib_one, lrclib_line };
    try bench.expectNone(traditional, .missing, 2);
    try bench.expectNone(traditional, .missing, 1);

    // QQ Music has a sentence for it, in place of the lyrics.
    bench.deinit();
    try bench.init();
    const text = try lyrics.qrc.encode(gpa, "[00:00:00]此歌曲为没有填词的纯音乐，请您欣赏");
    defer gpa.free(text);
    const body = try bench.arena.allocator().print("{{\"code\":0,\"lyric\":{{\"code\":0,\"data\":{{\"lyric\":\"{s}\"}}}}}}", .{text});
    bench.sources = .{ .{ .provider = .qqmusic }, .{ .provider = .netease }, .{ .provider = .kugou }, .{ .provider = .lrclib } };
    bench.replies = &.{ qqmusic_fixtures.suggested, qqmusic_fixtures.details(qqmusic_fixtures.song("3")), .{ .at = qqmusic_fixtures.words_at, .body = body }, netease_one, netease_words };
    try bench.expectNone(playing, .missing, 3);
}

test "the song page of one without words ends the lookup" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    var track = playing;
    track.url = "https://music.163.com/#/song?id=7";
    bench.replies = &.{ netease_wordless, kugou_one, kugou_words };
    try bench.expectNone(track, .missing, 1);
}

test "one without words does not end the lookup when it is another cut or lyrics are nearer" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ neteaseFound(neteaseSong("1", "285000")), netease_wordless, kugou_one, kugou_words };
    try bench.expect(playing, .kugou, "酷狗", 3);

    bench.deinit();
    try bench.init();
    const two = comptime neteaseSong("1", "270000") ++ "," ++ neteaseSong("2", "270000");
    bench.replies = &.{ neteaseFound(two), .{ .at = "yv=1&id=1", .body = netease_line.body }, netease_wordless, kugou_none, lrclib_none };
    try bench.expect(playing, .netease, "网易一行", 4);
}
