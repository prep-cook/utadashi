//! Word times of another length, and the second look for them.

const std = @import("std");
const testing = std.testing;
const types = @import("types");
const fixtures = @import("lookup_tests.zig");
const words = @import("words.zig");

const Bench = fixtures.Bench;
const Reply = fixtures.Reply;
const neteaseFound = fixtures.neteaseFound;
const neteaseSong = fixtures.neteaseSong;
const playing = fixtures.playing;

const starts = [_]types.Ms{ 10_000, 14_000, 17_500, 21_000, 26_000, 30_000, 33_000, 37_000, 41_000, 45_000 };

/// NetEase's answer for song `id`: ten lines named `text`, later than `starts` by `late`.
fn sung(comptime id: []const u8, comptime text: []const u8, comptime late: types.Ms, comptime kind: enum { lines, words }) Reply {
    @setEvalBranchQuota(200_000);
    comptime var lrc: []const u8 = "";
    comptime var yrc: []const u8 = "";
    inline for (starts) |start| {
        const at = start + late;
        lrc = lrc ++ std.fmt.comptimePrint("[00:{d:0>2}.{d:0>3}]{s}\\n", .{ @as(u64, at / 1000), @as(u64, at % 1000), text });
        yrc = yrc ++ std.fmt.comptimePrint("[{d},2000]({d},2000,0){s}\\n", .{ @as(u64, at), @as(u64, at), text });
    }
    const body = "{\"code\":200,\"lrc\":{\"lyric\":\"" ++ lrc ++ "\"}" ++ (if (kind == .words) ",\"yrc\":{\"lyric\":\"" ++ yrc ++ "\"}" else "") ++ "}";
    return .{ .at = "yv=1&id=" ++ id, .body = body };
}

const near_and_far = neteaseFound(neteaseSong("1", "270000") ++ "," ++ neteaseSong("2", "275000"));
const others = [_]Reply{ fixtures.kugou_none, fixtures.lrclib_none };

fn linesAt(comptime times: []const types.Ms) [times.len]types.Line {
    var lines: [times.len]types.Line = undefined;
    for (&lines, times) |*line, time| line.* = .{ .start = time, .end = time + 1000, .text = "a" };
    return lines;
}

test "lines start together within half a second, and what one service splits still counts" {
    const plain = comptime linesAt(&starts);
    const cases = [_]struct { []const types.Line, bool }{
        .{ &comptime linesAt(&.{ 10_500, 13_500, 17_500, 21_000, 26_000, 30_000, 33_000, 37_000, 41_000, 45_000 }), true },
        // Two of ten elsewhere are let pass, three are not.
        .{ &comptime linesAt(&.{ 10_501, 13_499, 17_500, 21_000, 26_000, 30_000, 33_000, 37_000, 41_000, 45_000 }), true },
        .{ &comptime linesAt(&.{ 10_501, 13_499, 18_001, 21_000, 26_000, 30_000, 33_000, 37_000, 41_000, 45_000 }), false },
        .{ &comptime linesAt(&.{ 10_000, 12_000, 14_000, 15_500, 17_500, 19_000, 21_000, 23_000, 26_000, 28_000, 30_000, 33_000, 37_000, 41_000, 45_000 }), true },
        // So many lines that one is always near.
        .{ &comptime linesAt(&.{ 10_000, 11_000, 12_000, 13_000, 14_000, 15_000, 16_500, 17_500, 19_000, 21_000, 23_000, 24_000, 26_000, 28_000, 30_000, 33_000, 37_000, 41_000, 45_000 }), false },
        .{ &comptime linesAt(starts[0..7]), false },
    };
    for (cases) |case| try testing.expectEqual(case[1], words.together(&plain, case[0]));
    try testing.expect(!words.together(plain[0..7], &plain));
}

test "word times of another length win where their lines start with those of the nearer" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &(.{ near_and_far, comptime sung("1", "near", 0, .lines), comptime sung("2", "far", 300, .words) } ++ others);
    // They settle it: no other source is asked.
    try bench.expect(playing, .netease, "far", 3);
    bench.deinit();
    try bench.init();
    bench.replies = &(.{ near_and_far, comptime sung("1", "near", 0, .lines), comptime sung("2", "far", 2000, .words) } ++ others);
    try bench.expect(playing, .netease, "near", 4);
}

test "nearer line times do not take the place of word times that run with them" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const far = comptime neteaseFound(neteaseSong("2", "275000"));
    const near: Reply = .{ .at = fixtures.lrclib_search, .body = "[{\"id\":7,\"trackName\":\"晴天\",\"artistName\":\"周杰伦\",\"duration\":270.0,\"syncedLyrics\":\"[00:01.00]x\"}]" };
    const text = comptime lrclibText(0);
    bench.replies = &.{ far, comptime sung("2", "far", 300, .words), fixtures.kugou_none, near, text };
    // They settle it: KuGou is not asked.
    try bench.expect(playing, .netease, "far", 4);
    bench.deinit();
    try bench.init();
    bench.replies = &.{ far, comptime sung("2", "far", 300, .words), fixtures.kugou_none, near, comptime lrclibText(2000) };
    try bench.expect(playing, .lrclib, "near", 5);
}

fn lrclibText(comptime late: types.Ms) Reply {
    @setEvalBranchQuota(200_000);
    comptime var lrc: []const u8 = "";
    inline for (starts) |start| lrc = lrc ++ std.fmt.comptimePrint("[00:{d:0>2}.{d:0>3}]near\\n", .{ @as(u64, (start + late) / 1000), @as(u64, (start + late) % 1000) });
    return .{ .at = fixtures.lrclib_lyrics, .body = "{\"syncedLyrics\":\"" ++ lrc ++ "\"}" };
}

const one = neteaseFound(neteaseSong("1", "270000"));
const same_length = neteaseFound(neteaseSong("1", "270000") ++ "," ++ neteaseSong("2", "270000"));
const kugou_silent: Reply = .{ .at = fixtures.kugou_search, .fails = error.Timeout };

/// A bench whose song was found with line times while KuGou did not answer.
fn withLines(bench: *Bench) !void {
    try bench.init();
    errdefer bench.deinit();
    bench.replies = &.{ one, comptime sung("1", "lines", 0, .lines), kugou_silent, fixtures.lrclib_none };
    try bench.expect(playing, .netease, "lines", 3);
    bench.twice = true;
}

test "a song found with line times gets word times when it plays again, and keeps them" {
    var bench: Bench = undefined;
    try withLines(&bench);
    defer bench.deinit();
    bench.replies = &.{ same_length, comptime sung("1", "lines", 0, .lines), comptime sung("2", "words", 300, .words), kugou_silent, fixtures.lrclib_none };
    try bench.expect(playing, .netease, "words", 2);
    try bench.expect(playing, .netease, "words", 0);
}

test "the second look leaves out word times that do not run with the lyrics shown" {
    var bench: Bench = undefined;
    try withLines(&bench);
    defer bench.deinit();
    bench.replies = &.{ same_length, comptime sung("1", "lines", 0, .lines), comptime sung("2", "words", 2000, .words), fixtures.kugou_none, fixtures.lrclib_none };
    try bench.expect(playing, .netease, "lines", 3);
}

test "no second look for a day once every source was heard" {
    var bench: Bench = undefined;
    try withLines(&bench);
    defer bench.deinit();
    // KuGou is silent again, and may have them.
    try bench.expect(playing, .netease, "lines", 2);
    try bench.expect(playing, .netease, "lines", 2);
    bench.rests.set(.kugou, std.math.maxInt(types.Ms));
    try bench.expect(playing, .netease, "lines", 1);
    try bench.expect(playing, .netease, "lines", 1);
    bench.rests = .initFill(0);
    bench.replies = &.{ one, fixtures.kugou_none, fixtures.lrclib_none };
    try bench.expect(playing, .netease, "lines", 2);
    try bench.expect(playing, .netease, "lines", 0);
    try bench.store.db.exec("UPDATE lyrics SET fetched_at = fetched_at - 86400000 WHERE song = 'words/1'");
    try bench.expect(playing, .netease, "lines", 2);
}

test "the second look asks the source of the lyrics shown under the other spelling too" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const id: types.SongId = .{ .provider = .netease, .id = "1" };
    _ = try bench.store.choose(testing.allocator, fixtures.traditional, id, .matcher);
    try bench.store.saveLyrics(id, .{ .format = .lrc, .text = "[00:10.00]lines" }, std.Io.Clock.real.now(testing.io).toMilliseconds());
    bench.twice = true;
    bench.replies = &.{ fixtures.netease_none, fixtures.kugou_none };
    // Two sources, two spellings.
    try bench.expect(fixtures.traditional, .netease, "lines", 4);
}

test "no second look right after a search that heard every source" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.twice = true;
    bench.replies = &(.{ one, comptime sung("1", "lines", 0, .lines) } ++ others);
    try bench.expect(playing, .netease, "lines", 3);
    try bench.expect(playing, .netease, "lines", 0);
}

test "lyrics that someone shifted are left as they are" {
    var bench: Bench = undefined;
    try withLines(&bench);
    defer bench.deinit();
    try bench.store.adjust(testing.allocator, playing, .{ .provider = .netease, .id = "1" }, 700);
    try bench.expect(playing, .netease, "lines", 0);
}
