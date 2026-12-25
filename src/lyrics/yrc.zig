//! NetEase's word-timed lyrics: `[start,duration](start,duration,0)word...` in milliseconds.
//! The JSON credit lines NetEase mixes in (lyricist, composer) are skipped.

const std = @import("std");
const types = @import("types");
const Ms = types.Ms;

/// `InvalidUtf8` also stands for a NUL byte, as in `lrc.Error`.
pub const Error = error{ InvalidUtf8, NoTimedLines, OutOfMemory };

/// Far more than any song has; the rest of a hostile file is dropped.
const max_lines = 5000;
const max_words = 100_000;
/// Over a day in milliseconds. Longer digit runs are not times.
const max_digits = 8;
const blanks = " \t";

/// One timed line of the file. Empty text only ends the line before it.
const Entry = struct { start: Ms, end: Ms, text: []const u8, words: []types.Word };

/// How word tags are written: their brackets, whether their start counts from the
/// line's, and whether they come after their word. Those have no third number.
pub const Dialect = struct { open: u8, close: u8, relative: bool, after: bool = false };

pub fn parse(gpa: std.mem.Allocator, bytes: []const u8) Error!types.Lyrics {
    return parseDialect(.{ .open = '(', .close = ')', .relative = false }, gpa, bytes);
}

/// The same grammar with other word tags, which KRC and QRC use.
pub fn parseDialect(comptime dialect: Dialect, gpa: std.mem.Allocator, bytes: []const u8) Error!types.Lyrics {
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.findScalar(u8, bytes, 0) != null) return error.InvalidUtf8;

    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();

    var entries: std.ArrayList(Entry) = .empty;
    var word_count: usize = 0;
    const body = if (std.mem.startsWith(u8, bytes, "\u{feff}")) bytes[3..] else bytes;
    var rows = std.mem.tokenizeAny(u8, body, "\r\n");
    while (rows.next()) |row| {
        if (entries.items.len >= max_lines or word_count >= max_words) break;
        const line = std.mem.trim(u8, row, blanks);
        const entry = try parseLine(dialect, scratch.allocator(), arena.allocator(), line) orelse continue;
        word_count += entry.words.len;
        try entries.append(scratch.allocator(), entry);
    }

    // Stable, so of two lines with one time stamp the first in the file stays first.
    std.mem.sort(Entry, entries.items, {}, startsBefore);
    const lines = try buildLines(arena.allocator(), entries.items);
    if (lines.len == 0) return error.NoTimedLines;
    return .{ .arena = arena.state, .lines = lines };
}

const Tag = struct { start: Ms, end: Ms, len: usize };

/// `open`, then `fields` comma-separated numbers of which the first two are the
/// start and the duration, then `close`, at the start of `text`.
pub fn timeTag(text: []const u8, open: u8, close: u8, comptime fields: usize) ?Tag {
    if (text.len == 0 or text[0] != open) return null;
    var values: [fields]Ms = undefined;
    var at: usize = 1;
    for (&values, 0..) |*value, i| {
        if (i > 0) {
            if (at >= text.len or text[at] != ',') return null;
            at += 1;
        }
        value.* = digits(text, &at) orelse return null;
    }
    if (at >= text.len or text[at] != close) return null;
    return .{ .start = values[0], .end = values[0] + values[1], .len = at + 1 };
}

/// Up to `max_digits` decimal digits from `at`, which moves past them.
fn digits(text: []const u8, at: *usize) ?Ms {
    const from = at.*;
    var value: Ms = 0;
    while (at.* < text.len and at.* - from < max_digits and std.ascii.isDigit(text[at.*])) : (at.* += 1) {
        value = value * 10 + (text[at.*] - '0');
    }
    return if (at.* == from) null else value;
}

/// Null for anything that is not a timed line. A word's text runs from its tag
/// to the next whole tag, or from the last one to its own, so it may hold brackets.
fn parseLine(comptime dialect: Dialect, scratch: std.mem.Allocator, arena: std.mem.Allocator, line: []const u8) !?Entry {
    const head = timeTag(line, '[', ']', 2) orelse return null;
    const content = line[head.len..];
    var text: std.ArrayList(u8) = .empty;
    var words: std.ArrayList(types.Word) = .empty;
    var open: ?Tag = null;
    var plain: usize = 0;
    var at: usize = 0;
    while (at <= content.len) {
        const tag = timeTag(content[at..], dialect.open, dialect.close, if (dialect.after) 2 else 3);
        if (tag == null and at < content.len) {
            at += 1;
            continue;
        }
        // Text before the first tag, or after the last, has no time and is dropped.
        if (if (dialect.after) tag else open) |word| {
            const from = text.items.len;
            try text.appendSlice(scratch, content[plain..at]);
            try words.append(scratch, .{ .start = word.start, .end = word.end, .from = from, .to = text.items.len });
        }
        const found = tag orelse break;
        open = found;
        if (dialect.relative) {
            open.?.start += head.start;
            open.?.end += head.start;
        }
        at += found.len;
        plain = at;
    }

    // Trim the text, and the word ranges with it.
    const left = text.items.len - std.mem.trimStart(u8, text.items, blanks).len;
    var trimmed = std.mem.trim(u8, text.items, blanks);
    // Kugou opens a song with a line that holds only a byte order mark.
    if (std.mem.eql(u8, trimmed, "\u{feff}") or types.isBlank(trimmed)) trimmed = "";
    trimmed = trimmed[0..types.lineEnd(trimmed)];
    var kept: usize = 0;
    for (words.items) |word| {
        const from = @min(word.from -| left, trimmed.len);
        const to = @min(word.to -| left, trimmed.len);
        if (from == to) continue;
        words.items[kept] = .{ .start = word.start, .end = word.end, .from = from, .to = to };
        kept += 1;
    }
    return .{
        .start = head.start,
        .end = head.end,
        .text = try arena.dupe(u8, trimmed),
        .words = try arena.dupe(types.Word, words.items[0..kept]),
    };
}

fn startsBefore(_: void, a: Entry, b: Entry) bool {
    return a.start < b.start;
}

/// A line keeps its own end, unless a later line with nothing to sing cuts it short.
fn buildLines(arena: std.mem.Allocator, entries: []const Entry) ![]const types.Line {
    var lines: std.ArrayList(types.Line) = .empty;
    // The words of the last line, still to be fitted inside its end.
    var words: []types.Word = &.{};
    for (entries) |entry| {
        const last: ?*types.Line = if (lines.items.len > 0) &lines.items[lines.items.len - 1] else null;
        if (entry.text.len == 0) {
            if (last) |line| {
                if (entry.start > line.start) line.end = @min(line.end, entry.start);
            }
            continue;
        }
        if (last) |line| {
            if (line.start == entry.start) continue;
            fitWords(words, line.end);
        }
        words = entry.words;
        try lines.append(arena, .{ .start = entry.start, .end = entry.end, .text = entry.text, .words = words });
    }
    if (lines.items.len > 0) fitWords(words, lines.items[lines.items.len - 1].end);
    return lines.items;
}

fn fitWords(words: []types.Word, end: Ms) void {
    for (words) |*word| word.end = @max(word.start, @min(end, word.end));
}

const testing = std.testing;

fn expectLines(input: []const u8, expected: []const types.Line) !void {
    var lyrics = try parse(testing.allocator, input);
    defer lyrics.deinit(testing.allocator);
    try testing.expectEqual(expected.len, lyrics.lines.len);
    for (expected, lyrics.lines) |want, got| {
        try testing.expectEqual(want.start, got.start);
        try testing.expectEqual(want.end, got.end);
        try testing.expectEqualStrings(want.text, got.text);
        try testing.expectEqualSlices(types.Word, want.words, got.words);
    }
}

test "words index the line's bytes and the JSON credit lines are skipped" {
    try expectLines(
        "{\"t\":0,\"c\":[{\"tx\":\"作词: \"},{\"tx\":\"某人\"}]}\r\n" ++
            " [1000,900](1000,300,0)海(1300,600,0)风 \r\n",
        &.{.{ .start = 1000, .end = 1900, .text = "海风", .words = &.{
            .{ .start = 1000, .end = 1300, .from = 0, .to = 3 },
            .{ .start = 1300, .end = 1900, .from = 3, .to = 6 },
        } }},
    );
}

test "a byte order mark does not hide the first line" {
    try expectLines("\u{feff}[0,1](0,1,0)a", &.{
        .{ .start = 0, .end = 1, .text = "a", .words = &.{.{ .start = 0, .end = 1, .from = 0, .to = 1 }} },
    });
}

test "brackets in a word stay text" {
    try expectLines("[0,900](0,300,0)((300,300,0)la(2,x)(600,300,0))", &.{
        .{ .start = 0, .end = 900, .text = "(la(2,x))", .words = &.{
            .{ .start = 0, .end = 300, .from = 0, .to = 1 },
            .{ .start = 300, .end = 600, .from = 1, .to = 8 },
            .{ .start = 600, .end = 900, .from = 8, .to = 9 },
        } },
    });
}

test "outer blanks and empty words are trimmed with their ranges" {
    try expectLines("[0,900](0,100,0) (100,100,0) a (200,100,0)(300,100,0)b (400,100,0) ", &.{
        .{ .start = 0, .end = 900, .text = "a b", .words = &.{
            .{ .start = 100, .end = 200, .from = 0, .to = 2 },
            .{ .start = 300, .end = 400, .from = 2, .to = 3 },
        } },
    });
}

test "a line with nothing to sing ends the one before and its words" {
    try expectLines("[0,9000](0,9000,0)a\n[2000,500]\n[10000,100](10000,900,0)b\n[10000,0]\n[10050,9](10050,9,0) ", &.{
        .{ .start = 0, .end = 2000, .text = "a", .words = &.{.{ .start = 0, .end = 2000, .from = 0, .to = 1 }} },
        // A word never outlasts its line.
        .{ .start = 10000, .end = 10050, .text = "b", .words = &.{.{ .start = 10000, .end = 10050, .from = 0, .to = 1 }} },
    });
}

test "lines come out in time order and the first of two with one start stays" {
    try expectLines("[1500,0]\n[5000,100](5000,100,0)b\n[1000,100](1000,100,0)a\n[1000,100](1000,100,0)c", &.{
        .{ .start = 1000, .end = 1100, .text = "a", .words = &.{.{ .start = 1000, .end = 1100, .from = 0, .to = 1 }} },
        .{ .start = 5000, .end = 5100, .text = "b", .words = &.{.{ .start = 5000, .end = 5100, .from = 0, .to = 1 }} },
    });
}

test "an absurd time skips its line" {
    const huge: [40]u8 = @splat('9');
    try expectLines("[" ++ huge ++ ",1](0,1,0)x\n[1,2](1,2,0)y", &.{
        .{ .start = 1, .end = 3, .text = "y", .words = &.{.{ .start = 1, .end = 3, .from = 0, .to = 1 }} },
    });
}

test "input with nothing to sing is an error" {
    try testing.expectError(error.NoTimedLines, parse(testing.allocator, ""));
    try testing.expectError(error.NoTimedLines, parse(testing.allocator, "{\"t\":0}\n[0,100]\n[0,100]no tags"));
    try testing.expectError(error.NoTimedLines, parse(testing.allocator, "[0,100](0,100,0)\u{3000}"));
    try testing.expectError(error.InvalidUtf8, parse(testing.allocator, "[0,1](0,1,0)\xff"));
}

test "a NUL byte is refused, as no text has one" {
    try testing.expectError(error.InvalidUtf8, parse(testing.allocator, "[0,1](0,1,0)a\x00b"));
}

test "a line longer than any lyric is cut, its words with it" {
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    try input.appendSlice(testing.allocator, "[0,9](0,1,0)");
    try input.appendNTimes(testing.allocator, 'a', types.line_chars_max - 1);
    try input.appendSlice(testing.allocator, "(1,1,0)bb(2,1,0)gone");
    var lyrics = try parse(testing.allocator, input.items);
    defer lyrics.deinit(testing.allocator);
    const line = lyrics.lines[0];
    try testing.expectEqual(types.line_chars_max, line.text.len);
    try testing.expectEqual(2, line.words.len);
    try testing.expectEqual(line.text.len, line.words[1].to);
}

test "lines and words past the limits are dropped" {
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    for (0..max_lines + 1) |i| {
        try input.print(testing.allocator, "[{d},1](0,1,0)a\n", .{i});
    }
    var lines = try parse(testing.allocator, input.items);
    defer lines.deinit(testing.allocator);
    try testing.expectEqual(max_lines, lines.lines.len);

    input.clearRetainingCapacity();
    const full = max_words / types.line_chars_max;
    for (0..full + 1) |i| {
        try input.print(testing.allocator, "[{d},1]", .{i});
        for (0..types.line_chars_max) |_| try input.appendSlice(testing.allocator, "(0,1,0)a");
        try input.append(testing.allocator, '\n');
    }
    var words = try parse(testing.allocator, input.items);
    defer words.deinit(testing.allocator);
    try testing.expectEqual(full, words.lines.len);
}
