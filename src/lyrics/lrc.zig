//! LRC and enhanced LRC, with word times as `<mm:ss.xx>` or as further `[mm:ss.xx]` tags.

const std = @import("std");
const types = @import("types");
const Ms = types.Ms;

/// `InvalidUtf8` also stands for a NUL byte: no text has one, and Pango would stop at it.
pub const Error = error{ InvalidUtf8, NoTimedLines, OutOfMemory };

/// The last line has no successor to end it.
const last_line_ms = 5000;
/// A plain line does not tell when it ends. One this long, and this many times the usual
/// line, has a wait without words after it. It is then given twice the usual time to be
/// sung: in 73 songs with word times that cut few lines short, and late is better.
const wait_min_ms = 12_000;
const wait_ratio = 2.5;
const sung_ratio = 2;
/// A long line gets more, but its bytes say little where scripts are mixed.
const sung_ratio_max = 3;
/// Fewer lines do not tell what is usual.
const usual_from = 9;
/// A shift beyond this is junk, not a correction.
const max_offset_ms = 60_000;
/// Far more than any song has. Every time tag of a line copies its words, so a
/// hostile file could otherwise grow without bound; the rest is dropped.
const max_entries = 5000;
const max_words = 100_000;
/// The end of a word that no later time tag closes.
const open_end = std.math.maxInt(Ms);
const blanks = " \t";

/// One time tag of a line. Empty text only ends the line before it.
const Entry = struct {
    start: Ms,
    text: []const u8,
    words: []const types.Word,
    /// The latest time written for this line.
    last: Ms,
};

pub fn parse(gpa: std.mem.Allocator, bytes: []const u8) Error!types.Lyrics {
    if (!std.unicode.utf8ValidateSlice(bytes) or std.mem.findScalar(u8, bytes, 0) != null) return error.InvalidUtf8;

    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();

    var entries: std.ArrayList(Entry) = .empty;
    var offset: Ms = 0;
    var word_count: usize = 0;
    const body = if (std.mem.startsWith(u8, bytes, "\u{feff}")) bytes[3..] else bytes;
    var rows = std.mem.tokenizeAny(u8, body, "\r\n");
    while (rows.next()) |row| {
        const line = std.mem.trim(u8, row, blanks);
        if (offsetTag(line)) |value| offset = value;
        try addEntries(scratch.allocator(), arena.allocator(), &entries, &word_count, line);
    }

    // Stable, so of two lines with one time stamp the first in the file stays first.
    std.mem.sort(Entry, entries.items, {}, startsBefore);
    const lines = try buildLines(arena.allocator(), entries.items, offset);
    if (lines.len == 0) return error.NoTimedLines;
    try endBeforeWaits(scratch.allocator(), lines);
    return .{ .arena = arena.state, .lines = lines };
}

/// Ends the plain lines that would otherwise last through a wait without words.
fn endBeforeWaits(scratch: std.mem.Allocator, lines: []types.Line) !void {
    if (lines.len < usual_from) return;
    const spans = try scratch.alloc(f64, lines.len - 1);
    const paces = try scratch.alloc(f64, lines.len - 1);
    for (lines[0 .. lines.len - 1], lines[1..], spans, paces) |line, next, *span, *pace| {
        span.* = @floatFromInt(next.start - line.start);
        pace.* = span.* / @as(f64, @floatFromInt(line.text.len));
    }
    const usual = median(spans);
    const pace = median(paces);
    for (lines[0 .. lines.len - 1], lines[1..]) |*line, next| {
        // A blank line that ends it earlier is to be believed.
        if (line.words.len > 0 or line.end != next.start or line.end - line.start < wait_min_ms) continue;
        if (@as(f64, @floatFromInt(line.end - line.start)) < wait_ratio * usual) continue;
        const sung = sung_ratio * @max(usual, pace * @as(f64, @floatFromInt(line.text.len)));
        line.end = @min(line.end, line.start + @as(Ms, @intFromFloat(@min(sung, sung_ratio_max * usual))));
    }
}

fn median(values: []f64) f64 {
    std.mem.sort(f64, values, {}, std.sort.asc(f64));
    return values[values.len / 2];
}

/// `[offset:+500]`, in milliseconds. A positive value makes the lyrics appear sooner.
fn offsetTag(line: []const u8) ?Ms {
    const name = "[offset:";
    if (!std.ascii.startsWithIgnoreCase(line, name) or !std.mem.endsWith(u8, line, "]")) return null;
    const number = std.mem.trim(u8, line[name.len .. line.len - 1], blanks);
    const value = std.fmt.parseInt(Ms, number, 10) catch return null;
    return if (value < -max_offset_ms or value > max_offset_ms) 0 else value;
}

const Tag = struct { time: Ms, len: usize };

/// A time such as `[1:02]` or `<01:02.345>` at the start of `text`.
fn timeTag(text: []const u8, open: u8, close: u8) ?Tag {
    if (text.len == 0 or text[0] != open) return null;
    var at: usize = 1;
    const minutes = digits(text, &at, 5) orelse return null;
    if (at >= text.len or text[at] != ':') return null;
    at += 1;
    const seconds = digits(text, &at, 2) orelse return null;
    var millis: Ms = 0;
    if (at < text.len and (text[at] == '.' or text[at] == ':')) {
        at += 1;
        const from = at;
        millis = digits(text, &at, 3) orelse return null;
        for (at - from..3) |_| millis *= 10;
    }
    if (at >= text.len or text[at] != close) return null;
    return .{ .time = (minutes * 60 + seconds) * 1000 + millis, .len = at + 1 };
}

/// One to `max` decimal digits from `at`, which moves past them.
fn digits(text: []const u8, at: *usize, max: usize) ?Ms {
    const from = at.*;
    var value: Ms = 0;
    while (at.* < text.len and at.* - from < max and std.ascii.isDigit(text[at.*])) : (at.* += 1) {
        value = value * 10 + (text[at.*] - '0');
    }
    return if (at.* == from) null else value;
}

/// Adds one entry for each time tag that opens `line`. Metadata and untimed lines add none.
fn addEntries(
    scratch: std.mem.Allocator,
    arena: std.mem.Allocator,
    entries: *std.ArrayList(Entry),
    word_count: *usize,
    line: []const u8,
) !void {
    var starts: std.ArrayList(Ms) = .empty;
    var rest = line;
    while (timeTag(rest, '[', ']')) |tag| {
        try starts.append(scratch, tag.time);
        rest = std.mem.trimStart(u8, rest[tag.len..], blanks);
    }
    if (starts.items.len == 0) return;

    const first = starts.items[0];
    const content = try parseContent(scratch, arena, rest, first);
    for (starts.items) |start| {
        if (entries.items.len >= max_entries or word_count.* >= max_words) return;
        // Word times are written for the first tag; a repeat moves them along.
        const shift = start - first;
        const words = try arena.dupe(types.Word, content.words);
        for (words) |*word| {
            word.start +|= shift;
            word.end +|= shift;
        }
        word_count.* += words.len;
        try entries.append(scratch, .{ .start = start, .text = content.text, .words = words, .last = content.last + shift });
    }
}

const Content = struct { text: []const u8, words: []const types.Word, last: Ms };

/// Splits off the inline time tags. A word runs from its tag to the next one,
/// and text before the first tag starts with the line.
fn parseContent(scratch: std.mem.Allocator, arena: std.mem.Allocator, content: []const u8, start: Ms) !Content {
    var text: std.ArrayList(u8) = .empty;
    var words: std.ArrayList(types.Word) = .empty;
    var time = start;
    var last = start;
    var tagged = false;
    var plain: usize = 0;
    var at: usize = 0;
    while (at <= content.len) {
        const tag = timeTag(content[at..], '<', '>') orelse timeTag(content[at..], '[', ']');
        if (tag == null and at < content.len) {
            at += 1;
            continue;
        }
        const end = if (tag) |found| found.time else open_end;
        if (at > plain) {
            const from = text.items.len;
            try text.appendSlice(scratch, content[plain..at]);
            try words.append(scratch, .{ .start = time, .end = end, .from = from, .to = text.items.len });
        }
        const found = tag orelse break;
        tagged = true;
        time = found.time;
        last = @max(last, time);
        at += found.len;
        plain = at;
    }

    // Trim the text, and the word ranges with it.
    const left = text.items.len - std.mem.trimStart(u8, text.items, blanks).len;
    var trimmed = std.mem.trim(u8, text.items, blanks);
    trimmed = trimmed[0..types.lineEnd(trimmed)];
    if (types.isBlank(trimmed)) trimmed = "";
    const kept = keepWithin(words.items, left, trimmed.len);
    return .{ .text = try arena.dupe(u8, trimmed), .words = if (tagged) kept else &.{}, .last = last };
}

/// Moves the word ranges of a text along with its trim: `left` bytes are gone from its front
/// and `len` remain. The words left with nothing are dropped, in place.
pub fn keepWithin(words: []types.Word, left: usize, len: usize) []types.Word {
    var kept: usize = 0;
    for (words) |word| {
        const from = @min(word.from -| left, len);
        const to = @min(word.to -| left, len);
        if (from == to) continue;
        words[kept] = .{ .start = word.start, .end = word.end, .from = from, .to = to };
        kept += 1;
    }
    return words[0..kept];
}

fn startsBefore(_: void, a: Entry, b: Entry) bool {
    return a.start < b.start;
}

/// A line ends at the next later time stamp, whether that one has text or not.
fn buildLines(arena: std.mem.Allocator, entries: []const Entry, offset: Ms) ![]types.Line {
    var lines: std.ArrayList(types.Line) = .empty;
    var next: usize = 0;
    var previous: ?Ms = null;
    for (entries) |entry| {
        if (entry.text.len == 0 or previous == entry.start) continue;
        previous = entry.start;
        while (next < entries.len and entries[next].start <= entry.start) next += 1;
        const end = if (next < entries.len) entries[next].start else @max(entry.start + last_line_ms, entry.last);

        // The arena owns these words and nothing else refers to them.
        const words = try arena.dupe(types.Word, entry.words);
        for (words) |*word| {
            word.end = @max(word.start, @min(end, word.end)) - offset;
            word.start -= offset;
        }
        try lines.append(arena, .{ .start = entry.start - offset, .end = end - offset, .text = entry.text, .words = words });
    }
    return lines.items;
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

test "plain lines end where the next starts and the last lasts five seconds" {
    try expectLines("[00:01.30]眉目里似哭不似哭\n[00:03.44] 还祈求什么说不出 \n", &.{
        .{ .start = 1300, .end = 3440, .text = "眉目里似哭不似哭" },
        .{ .start = 3440, .end = 8440, .text = "还祈求什么说不出" },
    });
}

test "a plain line before a long wait ends in time, and only that one" {
    const song = "[00:00.00]aaaa\n[00:04.00]bbbb\n[00:08.00]cccc\n[00:12.00]dddd\n[01:00.00]eeee\n[01:04.00]ffff\n" ++
        "[01:13.00]gggg\n[01:17.00]hhhh\n[01:21.00]\n[02:00.00]iiii";
    var lyrics = try parse(std.testing.allocator, song);
    defer lyrics.deinit(std.testing.allocator);
    for ([_]Ms{ 4000, 8000, 12_000, 20_000, 64_000, 73_000, 77_000, 81_000, 125_000 }, lyrics.lines) |end, line| {
        try std.testing.expectEqual(end, line.end);
    }
}

test "a long line gets more time before a wait, up to three times the usual" {
    const others = "[00:00]lala\n[00:04]lala\n[00:08]lala\n[00:36]lala\n[00:40]lala\n[00:44]lala\n[00:48]lala\n[00:52]lala\n";
    for ([_]struct { []const u8, Ms }{ .{ "lala", 20_000 }, .{ "lalala", 24_000 }, .{ "ララララ", 24_000 } }) |case| {
        const song = try std.fmt.allocPrint(std.testing.allocator, "{s}[00:12]{s}", .{ others, case[0] });
        defer std.testing.allocator.free(song);
        var lyrics = try parse(std.testing.allocator, song);
        defer lyrics.deinit(std.testing.allocator);
        try std.testing.expectEqual(case[1], lyrics.lines[3].end);
    }
}

test "several tags on a line and unsorted lines come out in time order" {
    try expectLines("[00:09.00]b\n[00:01.00] [00:12.00]a\n", &.{
        .{ .start = 1000, .end = 9000, .text = "a" },
        .{ .start = 9000, .end = 12000, .text = "b" },
        .{ .start = 12000, .end = 17000, .text = "a" },
    });
}

test "fractions of one to three digits, no fraction, and minutes above 99" {
    try expectLines("[0:1]a\n[00:02.5]b\n[00:03.05]c\n[00:04:007]d\n[100:00.00]e\n", &.{
        .{ .start = 1000, .end = 2500, .text = "a" },
        .{ .start = 2500, .end = 3050, .text = "b" },
        .{ .start = 3050, .end = 4007, .text = "c" },
        .{ .start = 4007, .end = 6_000_000, .text = "d" },
        .{ .start = 6_000_000, .end = 6_005_000, .text = "e" },
    });
}

test "BOM, CRLF, lone CR and metadata tags" {
    try expectLines("\u{feff}[00:01.00]a\r\n[ar:Artist]\r\n[ti:Song]\r\n[00:0x]no\r\n[00:02.0000]no\r\n[00:03.00]b\r[00:04.00]c", &.{
        .{ .start = 1000, .end = 3000, .text = "a" },
        .{ .start = 3000, .end = 4000, .text = "b" },
        .{ .start = 4000, .end = 9000, .text = "c" },
    });
}

test "a blank timed line ends the line before it" {
    try expectLines("[00:00.50]\n[00:01.00]a\n[00:02.00]  \n[00:08.00]b\n[00:09.00]<00:09.00> <00:10.00>\n", &.{
        .{ .start = 1000, .end = 2000, .text = "a" },
        .{ .start = 8000, .end = 9000, .text = "b" },
    });
}

test "a line of white space only is a blank one, ideographic space too, and other text keeps its own" {
    try expectLines("[00:01.00]a\n[00:02.00]\u{3000}\n[00:12.00]\u{3000}b\n[00:13.00]<00:13.00> \u{a0}<00:13.50>\u{2003}\u{3000}<00:14.00>\n", &.{
        .{ .start = 1000, .end = 2000, .text = "a" },
        .{ .start = 12000, .end = 13000, .text = "\u{3000}b" },
    });
}

test "of two lines with one time stamp the first is kept" {
    try expectLines("[00:01.00]\n[00:01.00]original\n[00:01.00]translation\n[00:02.00]next\n", &.{
        .{ .start = 1000, .end = 2000, .text = "original" },
        .{ .start = 2000, .end = 7000, .text = "next" },
    });
}

test "enhanced word times with pauses between words" {
    try expectLines("[00:00.000]<00:00.000>堕<00:00.155><00:00.156> - <00:00.311>Zyboy<00:00.466><00:00.467>忠<00:00.622>\n[00:01.000]next\n", &.{
        .{ .start = 0, .end = 1000, .text = "堕 - Zyboy忠", .words = &.{
            .{ .start = 0, .end = 155, .from = 0, .to = 3 },
            .{ .start = 156, .end = 311, .from = 3, .to = 6 },
            .{ .start = 311, .end = 466, .from = 6, .to = 11 },
            .{ .start = 467, .end = 622, .from = 11, .to = 14 },
        } },
        .{ .start = 1000, .end = 6000, .text = "next" },
    });
}

test "per-word square tags, with text outside the text's edges trimmed" {
    try expectLines("[00:01.00]<00:01.00>  [00:01.20]你[00:01.50] 好 [00:02.00]\n", &.{
        .{ .start = 1000, .end = 6000, .text = "你 好", .words = &.{
            .{ .start = 1200, .end = 1500, .from = 0, .to = 3 },
            .{ .start = 1500, .end = 2000, .from = 3, .to = 7 },
        } },
    });
}

test "untagged prefix starts with the line and an unclosed word ends with it" {
    try expectLines("[00:01.00]oh <00:02.00>yes\n[00:03.00][x] <3\n", &.{
        .{ .start = 1000, .end = 3000, .text = "oh yes", .words = &.{
            .{ .start = 1000, .end = 2000, .from = 0, .to = 3 },
            .{ .start = 2000, .end = 3000, .from = 3, .to = 6 },
        } },
        .{ .start = 3000, .end = 8000, .text = "[x] <3" },
    });
}

test "words past the next line are cut, and the last line holds its late words" {
    try expectLines("[00:01.00]<00:01.00>a<00:04.00>\n[00:02.00]<00:02.00>b<00:09.00>\n", &.{
        .{ .start = 1000, .end = 2000, .text = "a", .words = &.{.{ .start = 1000, .end = 2000, .from = 0, .to = 1 }} },
        .{ .start = 2000, .end = 9000, .text = "b", .words = &.{.{ .start = 2000, .end = 9000, .from = 0, .to = 1 }} },
    });
}

test "a repeated line moves its word times with each tag" {
    try expectLines("[00:01.00][00:11.00]<00:01.50>a<00:02.00>\n", &.{
        .{ .start = 1000, .end = 11000, .text = "a", .words = &.{.{ .start = 1500, .end = 2000, .from = 0, .to = 1 }} },
        .{ .start = 11000, .end = 16000, .text = "a", .words = &.{.{ .start = 11500, .end = 12000, .from = 0, .to = 1 }} },
    });
}

test "offset is applied once to lines and words, wherever the tag stands" {
    try expectLines("[00:02.00]<00:02.00>a<00:02.50>\n[OFFSET:+500]\n", &.{
        .{ .start = 1500, .end = 6500, .text = "a", .words = &.{.{ .start = 1500, .end = 2000, .from = 0, .to = 1 }} },
    });
    try expectLines("[offset:9]\n[offset: -500 ]\n[00:02.00]a\n", &.{.{ .start = 2500, .end = 7500, .text = "a" }});
    try expectLines("[offset:999999]\n[00:02.00]a\n", &.{.{ .start = 2000, .end = 7000, .text = "a" }});
}

test "a file cannot grow past the entry limit" {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    for (0..max_entries + 1) |i| try text.print(testing.allocator, "[{d}:00]a\n", .{i});
    var lyrics = try parse(testing.allocator, text.items);
    defer lyrics.deinit(testing.allocator);
    try testing.expectEqual(max_entries, lyrics.lines.len);
}

test "repeated words cannot grow past the word limit" {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    for (0..101) |i| try text.print(testing.allocator, "[{d}:00]", .{i});
    for (0..1000) |_| try text.appendSlice(testing.allocator, "<00:00.00>a");
    var lyrics = try parse(testing.allocator, text.items);
    defer lyrics.deinit(testing.allocator);
    try testing.expectEqual(max_words / 1000, lyrics.lines.len);
}

test "a NUL byte is refused, as no text has one" {
    try testing.expectError(error.InvalidUtf8, parse(testing.allocator, "[00:00.00]a\x00b"));
}

test "a line longer than any lyric is cut, its words with it" {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "[00:00.00]<00:00.00>");
    for (0..types.line_chars_max - 1) |_| try text.appendSlice(testing.allocator, "歌");
    try text.appendSlice(testing.allocator, "<00:01.00>詞詞<00:02.00>gone\n");
    var lyrics = try parse(testing.allocator, text.items);
    defer lyrics.deinit(testing.allocator);
    const line = lyrics.lines[0];
    try testing.expectEqual(types.line_chars_max * 3, line.text.len);
    try testing.expectEqual(2, line.words.len);
    try testing.expectEqual(line.text.len, line.words[1].to);
    try testing.expectEqualStrings("詞", line.text[line.words[1].from..line.words[1].to]);
}

test "a line with nothing to see before it is cut is a blank one" {
    const text = "[00:01.00]a\n[00:02.00]" ++ @as([types.line_chars_max * 3]u8, @bitCast(@as([types.line_chars_max][3]u8, @splat("\u{3000}".*)))) ++ "X\n[00:12.00]b\n";
    try expectLines(text, &.{
        .{ .start = 1000, .end = 2000, .text = "a" },
        .{ .start = 12000, .end = 17000, .text = "b" },
    });
}

test "named errors" {
    try testing.expectError(error.InvalidUtf8, parse(testing.allocator, "[00:01.00]\xc4\xe3"));
    try testing.expectError(error.NoTimedLines, parse(testing.allocator, ""));
    try testing.expectError(error.NoTimedLines, parse(testing.allocator, "[ar:Artist]\nplain words\n[00:01.00]\n"));
}
