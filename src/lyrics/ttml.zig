//! TTML lyrics with word times, as Apple Music and AMLL write them: `<p begin end>` is a line and
//! each timed `<span>` in it a word. Times are positions in the song.
//! Background vocals (`ttm:role="x-bg"`) are a second voice and are left out whole:
//! one line has one timeline. A translation goes beside its line
//! (the first one, where a file has several); romanisations are not sung text and are left out.

const std = @import("std");
const types = @import("types");
const c = @import("c");
const Ms = types.Ms;

pub const Error = error{ InvalidUtf8, InvalidXml, LyricsTooLarge, NoTimedLines, OutOfMemory };

/// Far more than any song's file.
pub const max_bytes = 4 << 20;
/// Real files nest about six elements.
const max_depth = 32;
/// Far more than any song has; the rest of a hostile file is dropped.
const max_lines = 5000;
const max_words = 100_000;
/// Over a day in seconds. Longer digit runs are not times.
const max_digits = 5;

/// Expat reports a namespaced name as the URI, this and the local name.
const separator = '|';
const tt_prefix = "http://www.w3.org/ns/ttml|";
const role_attribute = "http://www.w3.org/ns/ttml#metadata|role";
const translation_role = "x-translation";
const unsung_roles = [_][]const u8{ "x-bg", "x-roman", "x-romanization", "x-transliteration" };

const Entry = struct { start: Ms, end: Ms, text: []const u8, words: []const types.Word, translation: ?[]const u8 };

const Timing = struct { start: Ms, end: Ms };

const Kind = enum { tt, body, div, p, span, br, translation, skipped };

const Frame = struct {
    kind: Kind,
    /// The times of the word that text here belongs to.
    word: ?Timing = null,
    /// Whether this element set `word`, rather than took its parent's.
    timed: bool = false,
};

/// What expat's callbacks build. They cannot return errors, so a failure is kept here.
const Builder = struct {
    parser: c.XML_Parser,
    scratch: std.mem.Allocator,
    arena: std.mem.Allocator,
    failure: ?Error = null,
    stack: [max_depth]Frame = undefined,
    depth: usize = 0,
    entries: std.ArrayList(Entry) = .empty,
    word_count: usize = 0,

    // The open paragraph.
    start: ?Ms = null,
    end: ?Ms = null,
    text: std.ArrayList(u8) = .empty,
    translation: std.ArrayList(u8) = .empty,
    words: std.ArrayList(types.Word) = .empty,
    /// Where the open word begins in `text`.
    from: ?usize = null,
    /// White space not yet written: only text on both sides makes it part of the line.
    spaces: usize = 0,
    wrapped: bool = false,

    fn fail(self: *Builder, failure: Error) void {
        self.failure = failure;
        _ = c.XML_StopParser(self.parser, c.XML_FALSE);
    }

    fn open(self: *Builder, name: []const u8, attributes: [*c][*c]const c.XML_Char) !void {
        if (self.depth == max_depth) return self.fail(error.InvalidXml);
        var begin: ?[]const u8 = null;
        var end: ?[]const u8 = null;
        var unsung = false;
        var translates = false;
        var at: usize = 0;
        while (attributes[at] != null) : (at += 2) {
            const key = std.mem.span(attributes[at]);
            const value = std.mem.span(attributes[at + 1]);
            if (std.mem.eql(u8, key, "begin")) begin = value;
            if (std.mem.eql(u8, key, "end")) end = value;
            if (std.mem.eql(u8, key, role_attribute)) {
                translates = std.mem.eql(u8, value, translation_role);
                for (unsung_roles) |role| unsung = unsung or std.mem.eql(u8, value, role);
            }
        }

        const parent: ?Frame = if (self.depth > 0) self.stack[self.depth - 1] else null;
        var frame: Frame = .{ .kind = .skipped };
        if (parent) |p| frame.word = p.word;
        if (!unsung) frame.kind = childKind(parent, std.mem.cutPrefix(u8, name, tt_prefix) orelse name);
        // In a line, not in its background vocals, whose translation is not the line's.
        if (translates) frame.kind = if (frame.kind == .span and self.translation.items.len == 0) .translation else .skipped;

        switch (frame.kind) {
            .p => {
                self.start = if (begin) |value| parseTime(value) else null;
                self.end = if (end) |value| parseTime(value) else null;
                const bad = (begin != null and self.start == null) or (end != null and self.end == null);
                if (bad or self.entries.items.len >= max_lines or self.word_count >= max_words) frame.kind = .skipped;
                self.text.clearRetainingCapacity();
                self.translation.clearRetainingCapacity();
                self.words.clearRetainingCapacity();
                self.spaces = 0;
                self.wrapped = false;
            },
            .span => if (begin != null and end != null) {
                const from = parseTime(begin.?);
                const to = parseTime(end.?);
                if (from != null and to != null) {
                    try self.closeWord();
                    frame.word = .{ .start = from.?, .end = to.? };
                    frame.timed = true;
                }
            },
            .br => self.wrapped = true,
            else => {},
        }
        self.stack[self.depth] = frame;
        self.depth += 1;
    }

    fn close(self: *Builder) !void {
        const frame = self.stack[self.depth - 1];
        if (frame.timed) try self.closeWord();
        self.depth -= 1;
        if (frame.kind == .p) try self.closeLine();
    }

    fn characters(self: *Builder, chunk: []const u8) !void {
        if (self.depth == 0) return;
        const frame = self.stack[self.depth - 1];
        if (frame.kind == .translation) return self.translation.appendSlice(self.scratch, chunk);
        if (frame.kind != .p and frame.kind != .span) return;
        for (chunk) |byte| switch (byte) {
            ' ' => self.spaces += 1,
            '\t', '\r', '\n' => self.wrapped = true,
            else => {
                // Spaces stay as written. A run with a line break or tab is the file's layout.
                if (self.text.items.len > 0) {
                    const before = self.text.items.len;
                    try self.text.appendNTimes(self.scratch, ' ', if (self.wrapped) 1 else self.spaces);
                    // The singing crosses them with the word they follow, as the other
                    // formats have it, instead of jumping over them.
                    if (self.from == null and self.words.items.len > 0) {
                        const last = &self.words.items[self.words.items.len - 1];
                        if (last.to == before) last.to = self.text.items.len;
                    }
                }
                self.spaces = 0;
                self.wrapped = false;
                if (frame.word != null and self.from == null) self.from = self.text.items.len;
                try self.text.append(self.scratch, byte);
            },
        };
    }

    /// Called before the times change, so the top frame still holds the word's own.
    fn closeWord(self: *Builder) !void {
        const from = self.from orelse return;
        const times = self.stack[self.depth - 1].word.?;
        try self.words.append(self.scratch, .{ .start = times.start, .end = times.end, .from = from, .to = self.text.items.len });
        self.from = null;
    }

    fn closeLine(self: *Builder) !void {
        if (self.text.items.len == 0) return;
        // A line without its own times takes those of its words.
        var first: ?Ms = null;
        var last: ?Ms = null;
        for (self.words.items) |word| {
            first = @min(first orelse word.start, word.start);
            last = @max(last orelse word.end, word.end);
        }
        const start = self.start orelse first orelse return;
        const end = self.end orelse last orelse return;
        if (end < start) return;
        const text = self.text.items[0..types.lineEnd(self.text.items)];
        var kept: usize = 0;
        for (self.words.items) |word| {
            if (word.from >= text.len) continue;
            const from = std.math.clamp(word.start, start, end);
            self.words.items[kept] = .{ .start = from, .end = std.math.clamp(word.end, from, end), .from = word.from, .to = @min(word.to, text.len) };
            kept += 1;
        }
        self.word_count += kept;
        const translation = std.mem.trim(u8, self.translation.items, " \t\r\n");
        try self.entries.append(self.scratch, .{
            .start = start,
            .end = end,
            .text = try self.arena.dupe(u8, text),
            .words = try self.arena.dupe(types.Word, self.words.items[0..kept]),
            .translation = if (translation.len > 0) try self.arena.dupe(u8, translation[0..types.lineEnd(translation)]) else null,
        });
    }
};

fn childKind(parent: ?Frame, name: []const u8) Kind {
    const allowed: []const Kind = if (parent) |frame| switch (frame.kind) {
        .tt => &.{.body},
        .body, .div => &.{ .div, .p },
        .p, .span => &.{ .span, .br },
        .br, .translation, .skipped => &.{},
    } else &.{.tt};
    for (allowed) |kind| {
        if (std.mem.eql(u8, name, @tagName(kind))) return kind;
    }
    return .skipped;
}

/// `ss`, `mm:ss` or `hh:mm:ss`, each with an optional fraction of the seconds, or `12.3s`.
fn parseTime(value: []const u8) ?Ms {
    const offset = std.mem.cutSuffix(u8, value, "s");
    const clock = offset orelse value;
    const whole, const fraction = std.mem.cutScalar(u8, clock, '.') orelse .{ clock, null };

    var seconds: Ms = 0;
    var fields = std.mem.splitScalar(u8, whole, ':');
    var count: usize = 0;
    while (fields.next()) |field| : (count += 1) {
        const number = parseDigits(field) orelse return null;
        // Only the first field of a clock may pass 59.
        if (count == 3 or (count > 0 and number >= 60)) return null;
        seconds = seconds * 60 + number;
    }
    if (offset != null and count > 1) return null;

    var milliseconds: Ms = 0;
    if (fraction) |digits| {
        if (digits.len == 0) return null;
        var scale: Ms = 100;
        for (digits) |digit| {
            if (!std.ascii.isDigit(digit)) return null;
            milliseconds += (digit - '0') * scale;
            scale = @divTrunc(scale, 10);
        }
    }
    return seconds * 1000 + milliseconds;
}

fn parseDigits(field: []const u8) ?Ms {
    if (field.len == 0 or field.len > max_digits) return null;
    var number: Ms = 0;
    for (field) |digit| {
        if (!std.ascii.isDigit(digit)) return null;
        number = number * 10 + (digit - '0');
    }
    return number;
}

fn startElement(data: ?*anyopaque, name: [*c]const c.XML_Char, attributes: [*c][*c]const c.XML_Char) callconv(.c) void {
    const builder: *Builder = @ptrCast(@alignCast(data.?));
    if (builder.failure != null) return;
    builder.open(std.mem.span(name), attributes) catch |err| builder.fail(err);
}

fn endElement(data: ?*anyopaque, _: [*c]const c.XML_Char) callconv(.c) void {
    const builder: *Builder = @ptrCast(@alignCast(data.?));
    if (builder.failure != null) return;
    builder.close() catch |err| builder.fail(err);
}

fn characterData(data: ?*anyopaque, chunk: [*c]const c.XML_Char, length: c_int) callconv(.c) void {
    const builder: *Builder = @ptrCast(@alignCast(data.?));
    if (builder.failure != null) return;
    builder.characters(chunk[0..@intCast(length)]) catch |err| builder.fail(err);
}

/// Lyrics need no DTD, and refusing it leaves no entity to expand and no external one to fetch.
fn startDoctype(data: ?*anyopaque, _: [*c]const c.XML_Char, _: [*c]const c.XML_Char, _: [*c]const c.XML_Char, _: c_int) callconv(.c) void {
    const builder: *Builder = @ptrCast(@alignCast(data.?));
    builder.fail(error.InvalidXml);
}

pub fn parse(gpa: std.mem.Allocator, bytes: []const u8) Error!types.Lyrics {
    if (bytes.len > max_bytes) return error.LyricsTooLarge;
    if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;

    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();

    // The encoding is fixed, whatever the file declares.
    const parser = c.XML_ParserCreateNS("UTF-8", separator) orelse return error.OutOfMemory;
    defer c.XML_ParserFree(parser);
    var builder: Builder = .{ .parser = parser, .scratch = scratch.allocator(), .arena = arena.allocator() };
    c.XML_SetUserData(parser, &builder);
    c.XML_SetElementHandler(parser, startElement, endElement);
    c.XML_SetCharacterDataHandler(parser, characterData);
    c.XML_SetStartDoctypeDeclHandler(parser, startDoctype);
    if (c.XML_Parse(parser, bytes.ptr, @intCast(bytes.len), c.XML_TRUE) != c.XML_STATUS_OK) {
        if (builder.failure) |failure| return failure;
        return if (c.XML_GetErrorCode(parser) == c.XML_ERROR_NO_MEMORY) error.OutOfMemory else error.InvalidXml;
    }

    // Stable, so of two lines with one time stamp the first in the file stays first.
    std.mem.sort(Entry, builder.entries.items, {}, startsBefore);
    var lines: std.ArrayList(types.Line) = .empty;
    for (builder.entries.items) |entry| {
        if (lines.items.len > 0 and lines.items[lines.items.len - 1].start == entry.start) continue;
        try lines.append(arena.allocator(), .{ .start = entry.start, .end = entry.end, .text = entry.text, .words = entry.words, .translation = entry.translation });
    }
    if (lines.items.len == 0) return error.NoTimedLines;
    return .{ .arena = arena.state, .lines = lines.items };
}

fn startsBefore(_: void, a: Entry, b: Entry) bool {
    return a.start < b.start;
}

const testing = std.testing;

fn document(comptime body: []const u8) []const u8 {
    return "<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:ttm=\"http://www.w3.org/ns/ttml#metadata\">" ++
        "<body><div>" ++ body ++ "</div></body></tt>";
}

fn expectLines(input: []const u8, expected: []const types.Line) !void {
    var lyrics = try parse(testing.allocator, input);
    defer lyrics.deinit(testing.allocator);
    try testing.expectEqual(expected.len, lyrics.lines.len);
    for (expected, lyrics.lines) |want, got| {
        try testing.expectEqual(want.start, got.start);
        try testing.expectEqual(want.end, got.end);
        try testing.expectEqualStrings(want.text, got.text);
        try testing.expectEqualSlices(types.Word, want.words, got.words);
        if (want.translation) |text| try testing.expectEqualStrings(text, got.translation.?) else try testing.expectEqual(null, got.translation);
    }
}

test "timed spans are words that index the line's bytes, each with the spaces after it" {
    try expectLines(document("<p begin=\"1\" end=\"4\"><span begin=\"1\" end=\"2\">海</span><span begin=\"2\" end=\"3\">风</span>" ++
        "  <span begin=\"3\" end=\"4\"> a b </span>!</p>"), &.{.{ .start = 1000, .end = 4000, .text = "海风   a b !", .words = &.{
        .{ .start = 1000, .end = 2000, .from = 0, .to = 3 },
        .{ .start = 2000, .end = 3000, .from = 3, .to = 9 },
        .{ .start = 3000, .end = 4000, .from = 9, .to = 13 },
    } }});
}

test "the file's layout becomes one space between words and nothing at the ends" {
    try expectLines(document("<p begin=\"1\" end=\"3\">\n  <span begin=\"1\" end=\"2\">a</span>\n  " ++
        "<span ttm:role=\"x-translation\">x</span>\n\t<span begin=\"2\" end=\"3\">b</span><br/>c\n</p>"), &.{.{ .start = 1000, .end = 3000, .text = "a b c", .translation = "x", .words = &.{
        .{ .start = 1000, .end = 2000, .from = 0, .to = 2 },
        .{ .start = 2000, .end = 3000, .from = 2, .to = 4 },
    } }});
}

test "the time forms" {
    const cases = [_]struct { []const u8, ?Ms }{
        .{ "12", 12_000 },
        .{ "75.5", 75_500 },
        .{ "01:02.003", 62_003 },
        .{ "99:00", 5_940_000 },
        .{ "01:02:03.4567", 3_723_456 },
        .{ "12.3s", 12_300 },
        .{ "", null },
        .{ "s", null },
        .{ "-1", null },
        .{ "1.", null },
        .{ "1.x", null },
        .{ "1:", null },
        .{ "00:60", null },
        .{ "00:60:00", null },
        .{ "1:00:00:00", null },
        .{ "1:00s", null },
        .{ "500ms", null },
        .{ "999999", null },
        .{ "NaN", null },
    };
    for (cases) |case| try testing.expectEqual(case[1], parseTime(case[0]));
}

test "a line without timed spans has no words" {
    try expectLines(
        document("<p begin=\"1s\" end=\"2s\">a &amp; <span>b<span>c</span></span></p>"),
        &.{.{ .start = 1000, .end = 2000, .text = "a & bc" }},
    );
}

test "a span without usable times adds text but no word" {
    try expectLines(
        document("<p begin=\"1\" end=\"2\"><span begin=\"1\">a</span><span end=\"2\">b</span><span begin=\"x\" end=\"2\">c</span></p>"),
        &.{.{ .start = 1000, .end = 2000, .text = "abc" }},
    );
}

test "nested spans split a word only where the times change" {
    try expectLines(document("<p begin=\"1\" end=\"9\"><span begin=\"1\" end=\"4\"><span>a</span>b" ++
        "<span begin=\"2\" end=\"3\">c</span>d</span></p>"), &.{.{ .start = 1000, .end = 9000, .text = "abcd", .words = &.{
        .{ .start = 1000, .end = 4000, .from = 0, .to = 2 },
        .{ .start = 2000, .end = 3000, .from = 2, .to = 3 },
        .{ .start = 1000, .end = 4000, .from = 3, .to = 4 },
    } }});
}

test "background vocals and romanisations are left out, and the translation is not sung text" {
    try expectLines(document("<p begin=\"1\" end=\"4\"><span begin=\"1\" end=\"2\">a</span>" ++
        "<span ttm:role=\"x-bg\"><span begin=\"2\" end=\"3\">echo</span></span>" ++
        "<span ttm:role=\"x-translation\">t</span><span ttm:role=\"x-roman\">r</span>" ++
        "<span ttm:role=\"x-romanization\">r</span><span ttm:role=\"x-transliteration\">r</span></p>" ++
        "<p begin=\"5\" end=\"6\" ttm:role=\"x-bg\">echo</p>"), &.{.{ .start = 1000, .end = 4000, .text = "a", .translation = "t", .words = &.{
        .{ .start = 1000, .end = 2000, .from = 0, .to = 1 },
    } }});
}

test "a line takes its first translation, and none from its background vocals" {
    try expectLines(document("<p begin=\"1\" end=\"2\">a<span ttm:role=\"x-bg\">echo<span ttm:role=\"x-translation\">bg</span></span></p>" ++
        "<p begin=\"3\" end=\"4\">b<span ttm:role=\"x-translation\">\n  one two\n</span><span ttm:role=\"x-translation\">other</span></p>" ++
        "<p begin=\"5\" end=\"6\">c<span ttm:role=\"x-translation\"> </span></p>"), &.{
        .{ .start = 1000, .end = 2000, .text = "a" },
        .{ .start = 3000, .end = 4000, .text = "b", .translation = "one two" },
        .{ .start = 5000, .end = 6000, .text = "c" },
    });
}

test "only paragraphs of the body are lines, and only spans and breaks are their text" {
    try expectLines(
        "<tt><head><metadata><p begin=\"0\" end=\"1\">head</p></metadata></head><body>" ++
            "<metadata><p begin=\"0\" end=\"1\">meta</p></metadata>" ++
            "<p begin=\"1\" end=\"2\">a<metadata>no</metadata></p></body></tt>",
        &.{.{ .start = 1000, .end = 2000, .text = "a" }},
    );
    try testing.expectError(error.NoTimedLines, parse(testing.allocator, "<html><body><p begin=\"1\" end=\"2\">a</p></body></html>"));
}

test "names are read through their namespace" {
    try expectLines(
        "<t:tt xmlns:t=\"http://www.w3.org/ns/ttml\"><t:body><t:p begin=\"1\" end=\"2\">a</t:p></t:body></t:tt>",
        &.{.{ .start = 1000, .end = 2000, .text = "a" }},
    );
}

test "a line takes missing times from its words, and words stay inside their line" {
    try expectLines(document("<p><span begin=\"2\" end=\"3\">b</span><span begin=\"1\" end=\"2\">a</span></p>" ++
        "<p begin=\"5\" end=\"6\"><span begin=\"4\" end=\"7\">c</span><span begin=\"9\" end=\"8\">d</span></p>"), &.{
        .{ .start = 1000, .end = 3000, .text = "ba", .words = &.{
            .{ .start = 2000, .end = 3000, .from = 0, .to = 1 },
            .{ .start = 1000, .end = 2000, .from = 1, .to = 2 },
        } },
        .{ .start = 5000, .end = 6000, .text = "cd", .words = &.{
            .{ .start = 5000, .end = 6000, .from = 0, .to = 1 },
            .{ .start = 6000, .end = 6000, .from = 1, .to = 2 },
        } },
    });
}

test "lines are ordered by time, and the first of one time stamp stays" {
    try expectLines(
        document("<p begin=\"3\" end=\"4\">c</p><p begin=\"1\" end=\"2\">a</p><p begin=\"1\" end=\"2\">b</p>"),
        &.{ .{ .start = 1000, .end = 2000, .text = "a" }, .{ .start = 3000, .end = 4000, .text = "c" } },
    );
}

test "a line that cannot be timed or holds no text is dropped" {
    for ([_][]const u8{
        document("<p>untimed</p>"),
        document("<p begin=\"1\">no end</p>"),
        document("<p end=\"1\">no start</p>"),
        document("<p begin=\"3\" end=\"1\">backwards</p>"),
        document("<p begin=\"1\" end=\"2\"> \n </p>"),
        document("<p begin=\"x\" end=\"2\"><span begin=\"1\" end=\"2\">bad start</span></p>"),
        document("<p begin=\"1\" end=\"x\"><span begin=\"1\" end=\"2\">bad end</span></p>"),
    }) |input| try testing.expectError(error.NoTimedLines, parse(testing.allocator, input));
}

test "a document type is refused before any entity is read" {
    for ([_][]const u8{
        "<!DOCTYPE tt [<!ENTITY a \"aaaa\"><!ENTITY b \"&a;&a;&a;\">]><tt><body><p begin=\"1\" end=\"2\">&b;</p></body></tt>",
        "<!DOCTYPE tt [<!ENTITY a SYSTEM \"file:///etc/passwd\">]><tt><body><p begin=\"1\" end=\"2\">&a;</p></body></tt>",
        "<!DOCTYPE tt SYSTEM \"file:///etc/passwd\"><tt><body><p begin=\"1\" end=\"2\">a</p></body></tt>",
    }) |input| try testing.expectError(error.InvalidXml, parse(testing.allocator, input));
}

test "malformed input is refused" {
    for ([_][]const u8{
        "",
        "plain",
        "<tt><body>",
        "<tt><body><p begin=\"1\" end=\"2\">a</p></body></tt><tt/>",
        "<tt><body><p begin=\"1\" end=\"2\">&undefined;</p></body></tt>",
    }) |input| try testing.expectError(error.InvalidXml, parse(testing.allocator, input));
    try testing.expectError(error.InvalidUtf8, parse(testing.allocator, "<tt>\xff</tt>"));
}

test "the declared encoding does not override UTF-8" {
    try expectLines(
        "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><tt><body><p begin=\"1\" end=\"2\">é</p></body></tt>",
        &.{.{ .start = 1000, .end = 2000, .text = "é" }},
    );
}

test "nesting stops at the limit" {
    const gpa = testing.allocator;
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(gpa);
    // tt, body and p are three of the levels.
    for ([_]usize{ max_depth - 3, max_depth - 2 }) |divs| {
        input.clearRetainingCapacity();
        try input.appendSlice(gpa, "<tt><body>");
        for (0..divs) |_| try input.appendSlice(gpa, "<div>");
        try input.appendSlice(gpa, "<p begin=\"1\" end=\"2\">a</p>");
        for (0..divs) |_| try input.appendSlice(gpa, "</div>");
        try input.appendSlice(gpa, "</body></tt>");
        if (divs == max_depth - 3) {
            try expectLines(input.items, &.{.{ .start = 1000, .end = 2000, .text = "a" }});
        } else try testing.expectError(error.InvalidXml, parse(gpa, input.items));
    }
}

test "a NUL character is refused, written out or as a reference" {
    for ([_][]const u8{ document("<p begin=\"1\" end=\"2\">a\x00b</p>"), document("<p begin=\"1\" end=\"2\">a&#0;b</p>") }) |input| {
        try testing.expectError(error.InvalidXml, parse(testing.allocator, input));
    }
}

test "a line longer than any lyric is cut, its words with it" {
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(testing.allocator);
    try input.appendSlice(testing.allocator, "<tt><body><p begin=\"0\" end=\"9\"><span begin=\"0\" end=\"1\">");
    try input.appendNTimes(testing.allocator, 'a', types.line_chars_max - 1);
    try input.appendSlice(testing.allocator, "</span><span begin=\"1\" end=\"2\">bb</span><span begin=\"2\" end=\"3\">gone</span></p></body></tt>");
    var lyrics = try parse(testing.allocator, input.items);
    defer lyrics.deinit(testing.allocator);
    const line = lyrics.lines[0];
    try testing.expectEqual(types.line_chars_max, line.text.len);
    try testing.expectEqual(2, line.words.len);
    try testing.expectEqual(line.text.len, line.words[1].to);
}

test "a file over the size limit is refused" {
    const gpa = testing.allocator;
    const bytes = try gpa.alloc(u8, max_bytes + 1);
    defer gpa.free(bytes);
    @memset(bytes, ' ');
    const head = "<tt><body><p begin=\"1\" end=\"2\">a</p></body></tt>";
    @memcpy(bytes[0..head.len], head);
    try testing.expectError(error.LyricsTooLarge, parse(gpa, bytes));
    var lyrics = try parse(gpa, bytes[0..max_bytes]);
    lyrics.deinit(gpa);
}

test "lines and words past the limits are dropped" {
    const gpa = testing.allocator;
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(gpa);
    try input.appendSlice(gpa, "<tt><body>");
    for (0..max_lines + 1) |i| try input.print(gpa, "<p begin=\"{d}\" end=\"{d}\">a</p>", .{ i, i + 1 });
    try input.appendSlice(gpa, "</body></tt>");
    var lyrics = try parse(gpa, input.items);
    defer lyrics.deinit(gpa);
    try testing.expectEqual(max_lines, lyrics.lines.len);

    input.clearRetainingCapacity();
    const full = max_words / types.line_chars_max;
    try input.appendSlice(gpa, "<tt><body>");
    for (0..full) |i| {
        try input.print(gpa, "<p begin=\"{d}\" end=\"{d}\">", .{ i, i + 1 });
        for (0..types.line_chars_max) |_| try input.appendSlice(gpa, "<span begin=\"1\" end=\"2\">a</span>");
        try input.appendSlice(gpa, "</p>");
    }
    try input.appendSlice(gpa, "<p begin=\"999\" end=\"1000\">b</p></body></tt>");
    var worded = try parse(gpa, input.items);
    defer worded.deinit(gpa);
    try testing.expectEqual(full, worded.lines.len);
}

fn parseAndFree(gpa: std.mem.Allocator, input: []const u8) !void {
    var lyrics = try parse(gpa, input);
    lyrics.deinit(gpa);
}

test "running out of memory is reported and leaks nothing" {
    const input = document("<p begin=\"1\" end=\"2\"><span begin=\"1\" end=\"2\">a</span></p>");
    try testing.checkAllAllocationFailures(testing.allocator, parseAndFree, .{input});
}
