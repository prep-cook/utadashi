//! Kugou's word-timed lyrics. The packed file is `krc1`, then zlib data under a
//! repeating XOR key. The text is `[start,duration]<offset,duration,0>word...` in
//! milliseconds, where a word's offset counts from the start of its line.

const std = @import("std");
const types = @import("types");
const yrc = @import("yrc.zig");
const flate = std.compress.flate;

pub const magic = "krc1";
/// Part of the file format, not a secret.
const key = [16]u8{ 64, 71, 97, 119, 94, 50, 116, 71, 81, 54, 49, 45, 206, 210, 110, 105 };
/// The limit for the text while it unpacks, which the packed size does not bound.
pub const max_text_bytes = 4 << 20;
/// Opens the header row that carries translations, as base64 JSON.
const language_tag = "[language:";

/// Unpacks a KRC file into its text, which the caller owns.
pub fn decode(gpa: std.mem.Allocator, packed_bytes: []const u8) error{ Damaged, TooLarge, OutOfMemory }![]u8 {
    if (!std.mem.startsWith(u8, packed_bytes, magic)) return error.Damaged;
    const data = try gpa.dupe(u8, packed_bytes[magic.len..]);
    defer gpa.free(data);
    for (data, 0..) |*byte, i| byte.* ^= key[i % key.len];
    return inflate(gpa, data);
}

/// Decompresses zlib data into text, which the caller owns.
pub fn inflate(gpa: std.mem.Allocator, data: []const u8) error{ Damaged, TooLarge, OutOfMemory }![]u8 {
    var input: std.Io.Reader = .fixed(data);
    var window: [flate.max_window_len]u8 = undefined;
    var stream: flate.Decompress = .init(&input, .zlib, &window);
    return stream.reader.allocRemaining(gpa, .limited(max_text_bytes)) catch |err| switch (err) {
        error.ReadFailed => error.Damaged,
        error.StreamTooLong => error.TooLarge,
        error.OutOfMemory => error.OutOfMemory,
    };
}

/// Parses the decoded text. Times and ranges follow `yrc.parse`.
pub fn parse(gpa: std.mem.Allocator, bytes: []const u8) yrc.Error!types.Lyrics {
    return yrc.parseDialect(.{ .open = '<', .close = '>', .relative = true }, gpa, bytes);
}

const Language = struct {
    content: []const struct {
        /// 1 is a translation, 0 a romanisation.
        type: i64,
        /// One entry for each timed line, in file order, split into pieces.
        lyricContent: []const []const []const u8,
    },
};

/// The embedded translation as LRC on the line times, empty when there is none or
/// its header is not readable. The caller owns it.
pub fn translation(gpa: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]u8 {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();

    var lines: []const []const []const u8 = &.{};
    var next: usize = 0;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var rows = std.mem.tokenizeAny(u8, text, "\r\n");
    while (rows.next()) |row| {
        if (std.mem.startsWith(u8, row, language_tag)) {
            lines = try translatedLines(arena, std.mem.trimEnd(u8, row[language_tag.len..], "] \t"));
            continue;
        }
        const head = yrc.timeTag(std.mem.trimStart(u8, row, " \t"), '[', ']', 2) orelse continue;
        if (next >= lines.len) continue;
        const line = try std.mem.concat(arena, u8, lines[next]);
        next += 1;
        // A line break inside an entry would start an untimed LRC row.
        std.mem.replaceScalar(u8, line, '\n', ' ');
        if (std.mem.trim(u8, line, " \t\r").len == 0) continue;
        const ms: u64 = @intCast(head.start);
        try out.print(gpa, "[{d:0>2}:{d:0>2}.{d:0>3}]{s}\n", .{ ms / 60_000, ms / 1000 % 60, ms % 1000, line });
    }
    return out.toOwnedSlice(gpa);
}

fn translatedLines(arena: std.mem.Allocator, encoded: []const u8) error{OutOfMemory}![]const []const []const u8 {
    const decoder = std.base64.standard.Decoder;
    const json = try arena.alloc(u8, decoder.calcSizeForSlice(encoded) catch return &.{});
    decoder.decode(json, encoded) catch return &.{};
    const language = std.json.parseFromSliceLeaky(Language, arena, json, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return &.{},
    };
    for (language.content) |content| {
        if (content.type == 1) return content.lyricContent;
    }
    return &.{};
}

const testing = std.testing;

/// Packs `text` the way Kugou does.
fn pack(text: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = try .initCapacity(testing.allocator, 64);
    errdefer out.deinit();
    try out.writer.writeAll(magic);
    var window: [flate.max_window_len]u8 = undefined;
    var deflate = try flate.Compress.init(&out.writer, &window, .zlib, .default);
    try deflate.writer.writeAll(text);
    try deflate.finish();
    const bytes = try out.toOwnedSlice();
    for (bytes[magic.len..], 0..) |*byte, i| byte.* ^= key[i % key.len];
    return bytes;
}

test "a packed file unpacks to its text" {
    const bytes = try pack("[0,1]<0,1,0>海");
    defer testing.allocator.free(bytes);
    const text = try decode(testing.allocator, bytes);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("[0,1]<0,1,0>海", text);
}

test "a wrong header and broken data are refused" {
    const bytes = try pack("[0,1]<0,1,0>a");
    defer testing.allocator.free(bytes);
    try testing.expectError(error.Damaged, decode(testing.allocator, bytes[0 .. bytes.len / 2]));
    bytes[3] = '2';
    try testing.expectError(error.Damaged, decode(testing.allocator, bytes));
    try testing.expectError(error.Damaged, decode(testing.allocator, "krc1not zlib"));
}

test "text past the limit is refused while it unpacks" {
    const big = try testing.allocator.alloc(u8, max_text_bytes + 1);
    defer testing.allocator.free(big);
    @memset(big, 'a');
    const bytes = try pack(big);
    defer testing.allocator.free(bytes);
    try testing.expectError(error.TooLarge, decode(testing.allocator, bytes));
}

test "word times count from their line and the mark that opens a song is not a line" {
    var lyrics = try parse(testing.allocator, "[offset:0]\r\n[1000,20]<0,20,0>\u{feff}\r\n[1200,1000]<0,300,0>先<300,400,0><唱><700,900,0>歌\r\n");
    defer lyrics.deinit(testing.allocator);
    try testing.expectEqual(1, lyrics.lines.len);
    const line = lyrics.lines[0];
    try testing.expectEqual(1200, line.start);
    try testing.expectEqual(2200, line.end);
    try testing.expectEqualStrings("先<唱>歌", line.text);
    try testing.expectEqualSlices(types.Word, &.{
        .{ .start = 1200, .end = 1500, .from = 0, .to = 3 },
        .{ .start = 1500, .end = 1900, .from = 3, .to = 8 },
        .{ .start = 1900, .end = 2200, .from = 8, .to = 11 },
    }, line.words);
}

fn expectTranslation(json: []const u8, expected: []const u8) !void {
    var encoded: [512]u8 = undefined;
    const text = try testing.allocator.print("[language:{s}]\r\n[0,9]<0,9,0>x\r\n[61005,9]<0,9,0>a\r\n[62000,9]<0,9,0>b\r\n[63000,9]<0,9,0>c\r\n", .{
        std.base64.standard.Encoder.encode(&encoded, json),
    });
    defer testing.allocator.free(text);
    const got = try translation(testing.allocator, text);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

test "the translation takes the time of the line at its position" {
    try expectTranslation(
        \\{"version":1,"content":[{"type":0,"language":0,"lyricContent":[["ro"]]},
        \\{"type":1,"language":0,"lyricContent":[[""],["一","二"],["a\nb"]]}]}
    , "[01:01.005]一二\n[01:02.000]a b\n");
}

test "a header without a readable translation gives none" {
    try expectTranslation("{\"content\":[{\"type\":0,\"lyricContent\":[[\"ro\"]]}]}", "");
    try expectTranslation("{\"content\":1}", "");
    const got = try translation(testing.allocator, "[language:!!]\n[0,9]<0,9,0>x");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("", got);
}
