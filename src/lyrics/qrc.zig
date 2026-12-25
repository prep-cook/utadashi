//! QQ Music's lyrics. Every text comes as hexadecimal digits of zlib data under a
//! cipher: LRC as it is, word-timed text in an attribute of an XML file. That text is
//! `[start,duration]word(start,duration)...` in milliseconds.

const std = @import("std");
const types = @import("types");
const yrc = @import("yrc.zig");
const krc = @import("krc.zig");
const cipher = @import("qrc_cipher.zig");
const flate = std.compress.flate;

const attribute = "LyricContent=\"";

/// Unpacks a text of the service, which the caller owns.
pub fn decode(gpa: std.mem.Allocator, digits: []const u8) error{ Damaged, TooLarge, OutOfMemory }![]u8 {
    const data = try gpa.alloc(u8, digits.len / 2);
    defer gpa.free(data);
    _ = std.fmt.hexToBytes(data, digits) catch return error.Damaged;
    if (data.len % cipher.block_bytes != 0) return error.Damaged;
    cipher.apply(.decipher, data);
    return krc.inflate(gpa, data);
}

/// The word-timed text inside an unpacked file; null when that is not the XML. No XML
/// parser would do: quotes and ampersands of the lyrics stand in the attribute as they
/// are, and its line breaks count.
pub fn content(file: []const u8) ?[]const u8 {
    const from = (std.mem.find(u8, file, attribute) orelse return null) + attribute.len;
    const length = std.mem.findLast(u8, file[from..], "\"/>") orelse return null;
    return file[from..][0..length];
}

/// Parses what `content` gives. Times and ranges follow `yrc.parse`.
pub fn parse(gpa: std.mem.Allocator, bytes: []const u8) yrc.Error!types.Lyrics {
    return yrc.parseDialect(.{ .open = '(', .close = ')', .relative = false, .after = true }, gpa, bytes);
}

const testing = std.testing;

/// Packs `text` the way QQ Music does. For tests.
pub fn encode(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = try .initCapacity(gpa, 64);
    defer out.deinit();
    var window: [flate.max_window_len]u8 = undefined;
    var deflate = try flate.Compress.init(&out.writer, &window, .zlib, .default);
    try deflate.writer.writeAll(text);
    try deflate.finish();
    try out.writer.splatByteAll(0, (cipher.block_bytes - out.written().len % cipher.block_bytes) % cipher.block_bytes);
    cipher.apply(.encipher, out.written());
    return gpa.print("{X}", .{out.written()});
}

test "a packed text unpacks" {
    // Longer than one block, and of a length that needs filling up.
    const digits = try encode(testing.allocator, "[00:01.00]海\n[00:02.00]風");
    defer testing.allocator.free(digits);
    const text = try decode(testing.allocator, digits);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("[00:01.00]海\n[00:02.00]風", text);
}

test "cut off and wrong data are refused" {
    const digits = try encode(testing.allocator, "[00:01.00]a line that takes several blocks");
    defer testing.allocator.free(digits);
    // No digits, half a byte, half a block and half the file.
    for ([_][]const u8{ "", "zz", digits[0..15], digits[0..24], digits[0..32] }) |cut| {
        try testing.expectError(error.Damaged, decode(testing.allocator, cut));
    }
    digits[0] = if (digits[0] == '0') '1' else '0';
    try testing.expectError(error.Damaged, decode(testing.allocator, digits));
}

test "a small file that inflates without end is cut off" {
    const big = try testing.allocator.alloc(u8, krc.max_text_bytes + 1);
    defer testing.allocator.free(big);
    @memset(big, 'a');
    const digits = try encode(testing.allocator, big);
    defer testing.allocator.free(digits);
    try testing.expectError(error.TooLarge, decode(testing.allocator, digits));
}

test "the lyrics end at the end of the attribute, not at a quote in them" {
    try testing.expectEqualStrings(
        "[0,9]\"a\" & b(0,9)\n[9,9]c(9,9)\n",
        content("<?xml version=\"1.0\"?>\n<Lyric_1 LyricType=\"1\" LyricContent=\"[0,9]\"a\" & b(0,9)\n[9,9]c(9,9)\n\"/>\n</LyricInfo>").?,
    );
    try testing.expectEqual(null, content("[00:01.00]a"));
    try testing.expectEqual(null, content("<Lyric_1 LyricContent=\"[0,9]a(0,9)"));
}

test "a word comes before its time, and brackets of its own stay with it" {
    var lyrics = try parse(testing.allocator, "[ti:x]\r\n[kana:1a(5,6)]\r\n[1200,1000]先(1200,300)((1500,100)歌(1600,500))(2100,100)late\r\n");
    defer lyrics.deinit(testing.allocator);
    try testing.expectEqual(1, lyrics.lines.len);
    const line = lyrics.lines[0];
    try testing.expectEqual(1200, line.start);
    try testing.expectEqual(2200, line.end);
    try testing.expectEqualStrings("先(歌)", line.text);
    try testing.expectEqualSlices(types.Word, &.{
        .{ .start = 1200, .end = 1500, .from = 0, .to = 3 },
        .{ .start = 1500, .end = 1600, .from = 3, .to = 4 },
        .{ .start = 1600, .end = 2100, .from = 4, .to = 7 },
        .{ .start = 2100, .end = 2200, .from = 7, .to = 8 },
    }, line.words);
}
