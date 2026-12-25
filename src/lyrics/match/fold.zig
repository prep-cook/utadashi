//! Text folded so that width, case, accents and Traditional Chinese compare equal, and the search
//! that works on it.

const std = @import("std");
const hanzi = @import("hanzi.zig");

pub const Folded = struct {
    /// Folded code points. Punctuation stays, so the grammar of a title can still be read.
    cps: []const u21,
    /// The byte offset of each code point in the source, then the length of the source.
    at: []const usize,
};

pub fn fold(arena: std.mem.Allocator, source: []const u8) !Folded {
    var cps: std.ArrayList(u21) = .empty;
    var at: std.ArrayList(usize) = .empty;
    var it = (try std.unicode.Utf8View.init(source)).iterator();
    while (true) {
        const offset = it.i;
        var cp = width(it.nextCodepoint() orelse break);
        if (cps.items.len > 0) {
            const last = &cps.items[cps.items.len - 1];
            if (voiced(last.*, cp)) |joined| {
                last.* = joined;
                continue;
            }
            // A combining accent, as decomposed text writes it.
            if (cp >= 0x300 and cp <= 0x36f and last.* < 0x80 and std.ascii.isAlphabetic(@intCast(last.*))) continue;
        }
        cp = hanzi.simplify(letter(cp));
        try cps.append(arena, cp);
        try at.append(arena, offset);
    }
    try at.append(arena, source.len);
    return .{ .cps = cps.items, .at = at.items };
}

/// Traditional characters made Simplified, everything else as written.
pub fn simplify(arena: std.mem.Allocator, source: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = (try std.unicode.Utf8View.init(source)).iterator();
    while (it.nextCodepoint()) |cp| {
        var bytes: [4]u8 = undefined;
        const len = try std.unicode.utf8Encode(hanzi.simplify(cp), &bytes);
        try out.appendSlice(arena, bytes[0..len]);
    }
    return out.items;
}

/// Half-width katakana from U+FF61 to U+FF9D, in order.
const narrow_kana = decode("。「」、・ヲァィゥェォャュョッーアイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワン");

fn width(cp: u21) u21 {
    return switch (cp) {
        '\t', 0xa0, 0x3000 => ' ',
        0xff01...0xff5e => cp - 0xfee0,
        0xff61...0xff9d => narrow_kana[cp - 0xff61],
        0x2010...0x2015, 0x2212 => '-',
        // An ideograph that uploaders type for a bar.
        '丨' => '|',
        else => cp,
    };
}

/// A kana and the voicing mark after it, written as one.
fn voiced(kana: u21, mark: u21) ?u21 {
    const dakuten = mark == 0x3099 or mark == 0xff9e;
    if (!dakuten and mark != 0x309a and mark != 0xff9f) return null;
    const h_row = std.mem.findScalar(u21, decode("はひふへほハヒフヘホ"), kana) != null;
    if (!dakuten) return if (h_row) kana + 2 else null;
    if (kana == 'ウ') return 'ヴ';
    const takes = h_row or std.mem.findScalar(u21, decode("かきくけこさしすせそたちつてとカキクケコサシスセソタチツテト"), kana) != null;
    return if (takes) kana + 1 else null;
}

/// Lower case without accents.
fn letter(cp: u21) u21 {
    return switch (cp) {
        'A'...'Z', 0x391...0x3ab, 0x410...0x42f => cp + 32,
        0x400...0x40f => cp + 80,
        0xc0...0xd6, 0xd8...0xde => letter(cp + 32),
        0xe0...0xff => plain(latin_1[cp - 0xe0], cp),
        0x100...0x17f => plain(latin_a[cp - 0x100], cp | 1),
        // Vietnamese.
        0x1a0, 0x1a1, 0x1ecc...0x1ee3 => 'o',
        0x1af, 0x1b0, 0x1ee4...0x1ef1 => 'u',
        0x1ea0...0x1eb7 => 'a',
        0x1eb8...0x1ec7 => 'e',
        0x1ec8...0x1ecb => 'i',
        0x1ef2...0x1ef9 => 'y',
        else => cp,
    };
}

const latin_1 = "aaaaaa.ceeeeiiii.nooooo..uuuuy.y";
const latin_a = "aaaaaaccccccccddddeeeeeeeeeegggggggghhhhiiiiiiiiii..jjkkkllllllllllnnnnnnnnnoooooo" ++
    "..rrrrrrssssssssttttttuuuuuuuuuuuuwwyyyzzzzzzs";

/// A dot in the tables above marks a letter that is not an accented one.
fn plain(base: u8, otherwise: u21) u21 {
    return if (base == '.') otherwise else base;
}

/// Whether a folded code point is part of a word, as opposed to punctuation, space or a symbol.
pub fn isWord(cp: u21) bool {
    return switch (cp) {
        0...0x7f => std.ascii.isAlphanumeric(@intCast(cp)),
        0x80...0xbf, 0xd7, 0xf7, 0x2000...0x2bff, 0x3001...0x3004, 0x3008...0x303f => false,
        0x3000, 0x30a0, 0x30fb, 0xfe00...0xfe6f, 0xff00, 0xff5f...0xff65, 0x1f000...0x1faff => false,
        else => true,
    };
}

/// Latin letters and digits, the only words that need a boundary around them.
pub fn isLatin(cp: u21) bool {
    return cp < 0x80 and std.ascii.isAlphanumeric(@intCast(cp));
}

/// Kana, Han and hangul.
pub fn isCjk(cp: u21) bool {
    return switch (cp) {
        0x3040...0x30ff, 0x3400...0x9fff, 0xac00...0xd7af, 0xf900...0xfaff, 0x20000...0x3ffff => true,
        else => false,
    };
}

/// The word code points alone: two texts with one key are the same words.
pub fn key(arena: std.mem.Allocator, cps: []const u21) ![]const u21 {
    var out: std.ArrayList(u21) = .empty;
    for (cps) |cp| {
        if (isWord(cp)) try out.append(arena, cp);
    }
    return out.items;
}

pub const Range = struct { from: usize, to: usize };

/// The first place at or after `start` where `hay` spells the key `needle`, whatever punctuation
/// and spaces lie between its letters. A Latin word is never matched inside a longer one.
pub fn find(hay: []const u21, needle: []const u21, start: usize) ?Range {
    if (needle.len == 0) return null;
    next: for (start..hay.len) |from| {
        if (hay[from] != needle[0]) continue;
        if (from > 0 and isLatin(needle[0]) and isLatin(hay[from - 1])) continue;
        var to = from;
        for (needle) |wanted| {
            while (to < hay.len and !isWord(hay[to])) to += 1;
            if (to == hay.len or hay[to] != wanted) continue :next;
            to += 1;
        }
        if (to < hay.len and isLatin(needle[needle.len - 1]) and isLatin(hay[to])) continue;
        return .{ .from = from, .to = to };
    }
    return null;
}

/// Overwrite every place `needle` is spelled with spaces.
pub fn blank(buf: []u21, needle: []const u21) void {
    while (find(buf, needle, 0)) |range| @memset(buf[range.from..range.to], ' ');
}

/// A literal as code points.
pub fn decode(comptime text: []const u8) []const u21 {
    return comptime points: {
        @setEvalBranchQuota(100_000);
        var out: [text.len]u21 = undefined;
        var n: usize = 0;
        var it = std.unicode.Utf8View.initComptime(text).iterator();
        while (it.nextCodepoint()) |cp| : (n += 1) out[n] = cp;
        const final = out[0..n].*;
        break :points &final;
    };
}

pub fn decodeAll(comptime list: []const []const u8) []const []const u21 {
    return comptime points: {
        var out: [list.len][]const u21 = undefined;
        for (list, 0..) |text, i| out[i] = decode(text);
        const final = out;
        break :points &final;
    };
}
