//! Chinese script conversion of lyrics.

const std = @import("std");
const builtin = @import("builtin");
const types = @import("types");
const c = @import("c");
const hanzi = @import("match/hanzi.zig");

/// The script a reader wants Chinese shown in.
pub const Target = enum {
    taiwan,
    hong_kong,
    simplified,

    /// Takes a locale such as "zh_TW.UTF-8" or "zh-Hant-HK". Null for other languages.
    pub fn fromLocale(locale: []const u8) ?Target {
        const end = std.mem.indexOfAny(u8, locale, ".@") orelse locale.len;
        var parts = std.mem.tokenizeAny(u8, locale[0..end], "_-");
        if (!std.ascii.eqlIgnoreCase(parts.next() orelse return null, "zh")) return null;
        var target: Target = .simplified;
        while (parts.next()) |part| {
            if (std.ascii.eqlIgnoreCase(part, "Hans")) return .simplified;
            if (std.ascii.eqlIgnoreCase(part, "HK") or std.ascii.eqlIgnoreCase(part, "MO")) return .hong_kong;
            if (std.ascii.eqlIgnoreCase(part, "TW") or std.ascii.eqlIgnoreCase(part, "Hant")) target = .taiwan;
        }
        return target;
    }

    /// These change characters and leave regional vocabulary (软件, 軟體) as the
    /// lyricist wrote it; the `p` configurations would rewrite the words sung.
    /// `tw2s` also reads Taiwan forms such as 看著, which `t2s` leaves alone.
    fn config(target: Target) [*:0]const u8 {
        return switch (target) {
            .taiwan => "s2tw.json",
            .hong_kong => "s2hk.json",
            .simplified => "tw2s.json",
        };
    }
};

extern "c" fn malloc_trim(pad: usize) c_int;

/// The OpenCC configuration of one target.
pub const Converter = struct {
    handle: c.opencc_t,
    /// Whether the target is a Traditional script.
    traditional: bool,

    /// Reads the dictionaries from disk, so call it on the worker thread.
    /// On failure the caller shows the original text.
    pub fn open(target: Target) error{OpenccDataMissing}!Converter {
        return .{ .handle = try openOne(target.config()), .traditional = target != .simplified };
    }

    fn openOne(name: [*:0]const u8) error{OpenccDataMissing}!c.opencc_t {
        const handle = c.opencc_open(name);
        // OpenCC reports failure as `(opencc_t) -1`.
        if (@intFromPtr(handle) == std.math.maxInt(usize)) return error.OpenccDataMissing;
        return handle;
    }

    pub fn close(self: *Converter) void {
        _ = c.opencc_close(self.handle);
        self.* = undefined;
        // glibc keeps the 50 MB of freed dictionaries otherwise.
        if (builtin.abi.isGnu()) _ = malloc_trim(0);
    }

    /// Converts a string known to be Chinese, such as a translation line. The caller owns the result.
    ///
    /// For a Traditional target the string is made Simplified first, which lets the phrases tell
    /// 鄰里 from 里面, and every character that was Traditional already is kept as written.
    pub fn text(self: Converter, gpa: std.mem.Allocator, source: []const u8) ![]u8 {
        if (!self.traditional) return self.run(gpa, source);
        var simplified: std.ArrayList(u8) = .empty;
        defer simplified.deinit(gpa);
        var characters = (try std.unicode.Utf8View.init(source)).iterator();
        while (characters.nextCodepoint()) |character| try append(gpa, &simplified, hanzi.simplify(character));
        const converted = try self.run(gpa, simplified.items);
        // A phrase that changes the number of characters leaves nothing to line up.
        if (try std.unicode.utf8CountCodepoints(source) != try std.unicode.utf8CountCodepoints(converted)) return converted;
        defer gpa.free(converted);
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        var old = (try std.unicode.Utf8View.init(source)).iterator();
        var new = (try std.unicode.Utf8View.init(converted)).iterator();
        while (old.nextCodepoint()) |was| {
            const is = new.nextCodepoint().?;
            try append(gpa, &out, if (hanzi.simplify(was) != was) was else is);
        }
        return out.toOwnedSlice(gpa);
    }

    fn run(self: Converter, gpa: std.mem.Allocator, source: []const u8) ![]u8 {
        const out = c.opencc_convert_utf8(self.handle, source.ptr, source.len) orelse return error.ConversionFailed;
        defer c.opencc_convert_utf8_free(out);
        return gpa.dupe(u8, std.mem.span(out));
    }

    /// Returns new lyrics that the caller owns. The lines are converted when the song is
    /// Chinese, and every translation; a line with kana is Japanese and stays.
    pub fn lyrics(self: Converter, gpa: std.mem.Allocator, source: types.Lyrics) !types.Lyrics {
        var arena = std.heap.ArenaAllocator.init(gpa);
        errdefer arena.deinit();
        const allocator = arena.allocator();
        const chinese = try isChinese(source.lines);
        const lines = try allocator.dupe(types.Line, source.lines);
        for (lines) |*line| {
            const words = try allocator.dupe(types.Word, line.words);
            line.words = words;
            line.text = if (chinese and !try hasKana(line.text))
                try self.convertLine(allocator, line.text, words)
            else
                try allocator.dupe(u8, line.text);
            if (line.translation) |translation| line.translation = if (!try hasKana(translation))
                try self.text(allocator, translation)
            else
                try allocator.dupe(u8, translation);
        }
        return .{ .arena = arena.state, .lines = lines };
    }

    /// Converts a line and moves the ranges of `words` to the result.
    fn convertLine(self: Converter, arena: std.mem.Allocator, source: []const u8, words: []types.Word) ![]const u8 {
        // The whole line, because a word is often one character and OpenCC
        // needs its neighbours to choose between 發 and 髮.
        const whole = try self.text(arena, source);
        if (try std.unicode.utf8CountCodepoints(source) == try std.unicode.utf8CountCodepoints(whole)) {
            for (words) |*word| {
                word.from = sameCharacter(source, whole, word.from);
                word.to = sameCharacter(source, whole, word.to);
            }
            return whole;
        }
        // A phrase changed the number of characters, so positions no longer
        // correspond. Convert between word boundaries instead.
        var cuts: std.ArrayList(usize) = .empty;
        try cuts.appendSlice(arena, &.{ 0, source.len });
        for (words) |word| try cuts.appendSlice(arena, &.{ word.from, word.to });
        std.mem.sort(usize, cuts.items, {}, std.sort.asc(usize));

        var out: std.ArrayList(u8) = .empty;
        const moved = try arena.alloc(usize, cuts.items.len);
        moved[0] = 0;
        for (cuts.items[1..], cuts.items[0 .. cuts.items.len - 1], moved[1..]) |cut, previous, *position| {
            try out.appendSlice(arena, try self.text(arena, source[previous..cut]));
            position.* = out.items.len;
        }
        for (words) |*word| {
            word.from = moved[std.mem.indexOfScalar(usize, cuts.items, word.from).?];
            word.to = moved[std.mem.indexOfScalar(usize, cuts.items, word.to).?];
        }
        return out.items;
    }
};

fn append(gpa: std.mem.Allocator, out: *std.ArrayList(u8), character: u21) !void {
    var bytes: [4]u8 = undefined;
    try out.appendSlice(gpa, bytes[0..try std.unicode.utf8Encode(character, &bytes)]);
}

/// The offset in `out` of the character that starts at `offset` in `source`.
/// Both must be valid UTF-8 with the same number of characters.
fn sameCharacter(source: []const u8, out: []const u8, offset: usize) usize {
    var from: usize = 0;
    var to: usize = 0;
    while (from < offset) {
        from += std.unicode.utf8ByteSequenceLength(source[from]) catch unreachable;
        to += std.unicode.utf8ByteSequenceLength(out[to]) catch unreachable;
    }
    return to;
}

/// Kana without ・ and ー, which Chinese text borrows as punctuation.
fn isKana(character: u21) bool {
    return switch (character) {
        0x3041...0x3096, 0x30A1...0x30FA, 0x31F0...0x31FF, 0xFF66...0xFF6F, 0xFF71...0xFF9D => true,
        else => false,
    };
}

fn hasKana(line: []const u8) error{InvalidUtf8}!bool {
    var characters = (try std.unicode.Utf8View.init(line)).iterator();
    while (characters.nextCodepoint()) |character| {
        if (isKana(character)) return true;
    }
    return false;
}

/// Judged over the whole song, because a Japanese song has lines written only in
/// kanji. It is Chinese when it has Han characters and kana and hangul are under
/// a tenth of the CJK characters, which leaves room for a borrowed phrase.
/// Latin letters do not count: conversion does not touch them.
fn isChinese(lines: []const types.Line) error{InvalidUtf8}!bool {
    var han: usize = 0;
    var foreign: usize = 0;
    for (lines) |line| {
        var characters = (try std.unicode.Utf8View.init(line.text)).iterator();
        while (characters.nextCodepoint()) |character| switch (character) {
            0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2A6DF => han += 1,
            0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF => foreign += 1,
            else => foreign += @intFromBool(isKana(character)),
        };
    }
    return foreign * 10 < han + foreign;
}

const testing = std.testing;

/// Converts one line per string and checks the text of each against `expected`.
fn expectSong(target: Target, source: []const []const u8, expected: []const []const u8) !void {
    var converter = try Converter.open(target);
    defer converter.close();
    var lines: [8]types.Line = undefined;
    for (source, lines[0..source.len]) |text, *line| line.* = .{ .start = 0, .end = 1, .text = text };
    var result = try converter.lyrics(testing.allocator, .{ .arena = .{}, .lines = lines[0..source.len] });
    defer result.deinit(testing.allocator);
    for (expected, result.lines) |text, line| try testing.expectEqualStrings(text, line.text);
}

test "the locale picks the target" {
    const cases = [_]struct { []const u8, ?Target }{
        .{ "zh_TW.UTF-8", .taiwan },
        .{ "zh-Hant", .taiwan },
        .{ "zh_HK", .hong_kong },
        .{ "zh_MO.UTF-8", .hong_kong },
        .{ "zh-Hant-HK", .hong_kong },
        .{ "zh_CN", .simplified },
        .{ "zh_SG@radical", .simplified },
        .{ "zh_TW@radical", .taiwan },
        .{ "zh", .simplified },
        .{ "zh-Hans-HK", .simplified },
        .{ "ja_JP", null },
        .{ "en_HK.UTF-8", null },
        .{ "C", null },
        .{ "", null },
    };
    for (cases) |case| try testing.expectEqual(case[1], Target.fromLocale(case[0]));
}

test "each target gets its own characters and keeps the vocabulary" {
    const source = [_][]const u8{"我在里面看着软件"};
    try expectSong(.taiwan, &source, &.{"我在裡面看著軟件"});
    try expectSong(.hong_kong, &source, &.{"我在裏面看着軟件"});
    try expectSong(.simplified, &.{"我在裡面看著軟體"}, &.{"我在里面看着软体"});
}

test "a Japanese song stays unchanged, kanji lines included" {
    const song = [_][]const u8{ "君の声を聞いた", "恋爱万国", "また会えるまで" };
    try expectSong(.taiwan, &song, &song);
    const katakana = [_][]const u8{ "ラブソング", "恋爱万国" };
    try expectSong(.taiwan, &katakana, &katakana);
}

test "a Korean song stays unchanged" {
    const song = [_][]const u8{ "사랑해 너를", "恋爱" };
    try expectSong(.taiwan, &song, &song);
}

test "a song in Latin letters stays unchanged" {
    const song = [_][]const u8{ "I will wait for you", "la la" };
    try expectSong(.taiwan, &song, &song);
}

test "a Chinese song with a borrowed phrase converts" {
    try expectSong(
        .taiwan,
        &.{ "窗边的风轻轻吹过我们的房间", "你说过的话我还记得很清楚", "就算时间过去很久也不会忘", "ずっと I love you" },
        &.{ "窗邊的風輕輕吹過我們的房間", "你說過的話我還記得很清楚", "就算時間過去很久也不會忘", "ずっと I love you" },
    );
    // A name separator and a long vowel mark are not kana.
    try expectSong(.taiwan, &.{"汤姆・汉ー克"}, &.{"湯姆・漢ー克"});
}

test "a song already in the reader's script stays byte-identical" {
    // Alone, s2tw would read 里 as 裡 and tw2s would leave these alone.
    const traditional = [_][]const u8{ "鄰里之間的溫暖", "皇后說過這句話" };
    try expectSong(.taiwan, &traditional, &traditional);
    try expectSong(.hong_kong, &traditional, &traditional);
    const simplified = [_][]const u8{ "邻里之间的温暖", "干部说过这句话" };
    try expectSong(.simplified, &simplified, &simplified);
}

test "a line with a character of the wrong script converts" {
    // The rest of each line is right already, and stays.
    try expectSong(.taiwan, &.{"愛情转移"}, &.{"愛情轉移"});
    try expectSong(.hong_kong, &.{ "愛情转移", "鄰里之間的爱" }, &.{ "愛情轉移", "鄰里之間的愛" });
    try expectSong(.simplified, &.{"爱情轉移"}, &.{"爱情转移"});
}

test "a line with kana stays, also in a Chinese song" {
    const song = [_][]const u8{ "窗边的风轻轻吹过我们的房间", "你说过的话我还记得很清楚", "就算时间过去很久也不会忘", "恋の歌" };
    try expectSong(.taiwan, &song, &.{ "窗邊的風輕輕吹過我們的房間", "你說過的話我還記得很清楚", "就算時間過去很久也不會忘", "恋の歌" });

    var converter = try Converter.open(.taiwan);
    defer converter.close();
    const source = [_]types.Line{
        .{ .start = 0, .end = 1, .text = "爱情转移", .translation = "恋の歌を歌う" },
        .{ .start = 1, .end = 2, .text = "爱情转移", .translation = "爱的歌" },
    };
    var result = try converter.lyrics(testing.allocator, .{ .arena = .{}, .lines = &source });
    defer result.deinit(testing.allocator);
    try testing.expectEqualStrings("恋の歌を歌う", result.lines[0].translation.?);
}

test "the translation converts by its own script, whatever the song is in" {
    var converter = try Converter.open(.taiwan);
    defer converter.close();
    const source = [_]types.Line{
        .{ .start = 0, .end = 1, .text = "君の声を聞いた", .translation = "听见了你的声音" },
        .{ .start = 1, .end = 2, .text = "また会えるまで" },
    };
    var result = try converter.lyrics(testing.allocator, .{ .arena = .{}, .lines = &source });
    defer result.deinit(testing.allocator);
    try testing.expectEqualStrings("君の声を聞いた", result.lines[0].text);
    try testing.expectEqualStrings("聽見了你的聲音", result.lines[0].translation.?);
    try testing.expectEqual(null, result.lines[1].translation);

    const traditional = [_]types.Line{.{ .start = 0, .end = 1, .text = "la", .translation = "鄰里之間" }};
    var kept = try converter.lyrics(testing.allocator, .{ .arena = .{}, .lines = &traditional });
    defer kept.deinit(testing.allocator);
    try testing.expectEqualStrings("鄰里之間", kept.lines[0].translation.?);
}

test "word ranges follow the converted bytes" {
    var converter = try Converter.open(.taiwan);
    defer converter.close();
    // 㛟 takes three bytes and its Traditional form 𡞵 takes four.
    const source = types.Line{ .start = 0, .end = 4, .text = "㛟头发 ok", .words = &.{
        .{ .start = 0, .end = 1, .from = 0, .to = 3 },
        .{ .start = 1, .end = 2, .from = 3, .to = 6 },
        .{ .start = 2, .end = 3, .from = 6, .to = 9 },
        .{ .start = 3, .end = 4, .from = 10, .to = 12 },
    } };
    var result = try converter.lyrics(testing.allocator, .{ .arena = .{}, .lines = &.{source} });
    defer result.deinit(testing.allocator);
    const line = result.lines[0];
    try testing.expectEqualStrings("𡞵頭髮 ok", line.text);
    for ([_][]const u8{ "𡞵", "頭", "髮", "ok" }, line.words) |expected, word| {
        try testing.expectEqualStrings(expected, line.text[word.from..word.to]);
    }
}

test "a phrase that changes the number of characters keeps words together" {
    var dir = testing.tmpDir(.{});
    defer dir.cleanup();
    try dir.dir.writeFile(testing.io, .{ .sub_path = "d.txt", .data = "甲\t子丑\n" });
    try dir.dir.writeFile(testing.io, .{ .sub_path = "c.json", .data =
        \\{"name":"test","segmentation":{"type":"mmseg","dict":{"type":"text","file":"d.txt"}},
        \\"conversion_chain":[{"dict":{"type":"text","file":"d.txt"}}]}
    });
    var buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&buffer, ".zig-cache/tmp/{s}/c.json", .{dir.sub_path}, 0);
    var converter: Converter = .{ .handle = try Converter.openOne(path), .traditional = true };
    defer converter.close();
    const source = types.Line{ .start = 0, .end = 2, .text = "甲乙 丙", .words = &.{
        .{ .start = 0, .end = 1, .from = 0, .to = 6 },
        .{ .start = 1, .end = 2, .from = 7, .to = 10 },
    } };
    var result = try converter.lyrics(testing.allocator, .{ .arena = .{}, .lines = &.{source} });
    defer result.deinit(testing.allocator);
    const line = result.lines[0];
    try testing.expectEqualStrings("子丑乙 丙", line.text);
    try testing.expectEqualStrings("子丑乙", line.text[line.words[0].from..line.words[0].to]);
    try testing.expectEqualStrings("丙", line.text[line.words[1].from..line.words[1].to]);
}

test "a translation line converts on its own" {
    var converter = try Converter.open(.taiwan);
    defer converter.close();
    const out = try converter.text(testing.allocator, "头发");
    defer testing.allocator.free(out);
    try testing.expectEqualStrings("頭髮", out);
}

test "missing OpenCC data is a named error" {
    try testing.expectError(error.OpenccDataMissing, Converter.openOne("utadashi-missing.json"));
}
