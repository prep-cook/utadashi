//! The cipher of QQ Music's lyrics: triple DES as in FIPS 46-3 with one fixed key, but
//! not the standard one. Each four bytes of a block and of a key are read with the last
//! byte first, two entries of the S-boxes are others, and the right half of a round key
//! is taken one place further on. The service does this, so it must stay.

const std = @import("std");

pub const block_bytes = 8;
/// Part of the file format, not a secret.
const key = "!@#)(*$%123ZXC!@!@#)(NHL";

/// The six bits that go into each S-box in one round.
const RoundKey = [8]u6;

/// The rounds that decipher: those of the third part of the key backwards, of the
/// second forwards and of the first backwards.
const rounds: [48]RoundKey = blk: {
    @setEvalBranchQuota(100_000);
    const first = schedule(key[0..8]);
    const second = schedule(key[8..16]);
    const third = schedule(key[16..24]);
    var all: [48]RoundKey = undefined;
    for (0..16) |i| {
        all[i] = third[15 - i];
        all[16 + i] = second[i];
        all[32 + i] = first[15 - i];
    }
    break :blk all;
};

pub const Direction = enum { decipher, encipher };

/// Works in place. The length of `bytes` is a multiple of `block_bytes`.
pub fn apply(direction: Direction, bytes: []u8) void {
    var at: usize = 0;
    while (at < bytes.len) : (at += block_bytes) {
        const block = bytes[at..][0..block_bytes];
        const mixed = permute(&initial, 64, read(block));
        var left: u32 = @truncate(mixed >> 32);
        var right: u32 = @truncate(mixed);
        for (0..rounds.len) |i| {
            const round_key = &rounds[if (direction == .decipher) i else rounds.len - 1 - i];
            const next = left ^ scramble(right, round_key);
            left = right;
            right = next;
            // The halves change places after each DES; the permutations between two cancel out.
            if (i % 16 == 15) std.mem.swap(u32, &left, &right);
        }
        write(block, permute(&final, 64, @as(u64, left) << 32 | right));
    }
}

fn read(block: *const [8]u8) u64 {
    return @as(u64, std.mem.readInt(u32, block[0..4], .little)) << 32 | std.mem.readInt(u32, block[4..8], .little);
}

fn write(block: *[8]u8, value: u64) void {
    std.mem.writeInt(u32, block[0..4], @truncate(value >> 32), .little);
    std.mem.writeInt(u32, block[4..8], @truncate(value), .little);
}

fn scramble(half: u32, round_key: *const RoundKey) u32 {
    var out: u32 = 0;
    for (round_key, 0..) |bits, i| {
        // Four bits of the half with the one before and the one after them.
        const taken: u6 = @truncate(std.math.rotl(u32, half, 4 * i + 5));
        out |= substituted[i][taken ^ bits];
    }
    return out;
}

/// The bits of `value`, which has `width`, that `table` names, counted from 1 at the top.
fn permute(table: []const u8, width: u8, value: u64) u64 {
    var out: u64 = 0;
    for (table) |place| out = out << 1 | (value >> @intCast(width - place) & 1);
    return out;
}

fn schedule(comptime part: *const [8]u8) [16]RoundKey {
    const chosen = permute(&key_bits, 64, read(part));
    var left: u28 = @truncate(chosen >> 28);
    var right: u28 = @truncate(chosen);
    var keys: [16]RoundKey = undefined;
    for (&keys, shifts) |*round_key, shift| {
        left = std.math.rotl(u28, left, shift);
        right = std.math.rotl(u28, right, shift);
        // One place further on in the right half, where the last bit has no next one.
        const bits = permute(&round_bits, 56, @as(u64, left) << 28 | (right << 1));
        for (round_key, 0..) |*six, i| six.* = @truncate(bits >> @intCast(42 - 6 * i));
    }
    return keys;
}

/// What each S-box gives for its six bits, already in the places the round puts it.
const substituted: [8][64]u32 = blk: {
    @setEvalBranchQuota(100_000);
    var all: [8][64]u32 = undefined;
    for (&all, boxes, 0..) |*out, box, i| {
        for (out, 0..) |*value, six| {
            // The outer two bits are the row, the inner four the column.
            const place = (six & 0x20) | (six & 1) << 4 | (six >> 1 & 0xf);
            const digit: u32 = std.fmt.charToDigit(box[place], 16) catch unreachable;
            value.* = @truncate(permute(&round_places, 32, digit << (28 - 4 * i)));
        }
    }
    break :blk all;
};

/// Four rows of 16 hexadecimal digits each. In the standard, digit 23 of the second is
/// e and digit 53 of the fourth is 1.
const boxes = [8]*const [64]u8{
    "e4d12fb83a6c59070f74e2d1a6cb953841e8d62bfc973a50fc8249175b3ea06d",
    "f18e6b34972dc05a3d47f28fc01a69b50e7ba4d158c6932fd8a13f42b67c05e9",
    "a09e63f51dc7b428d709346a285ecbf1d6498f30b12c5ae71ad069874fe3b52c",
    "7de3069a1285bc4fd8b56f03472c1ae9a690cb7df13e52843f06aad8945bc72e",
    "2c417ab6853fd0e9eb2c47d150fa3986421bad78f9c5630eb8c71e2d6f09a453",
    "c1af92680d34e75baf427c9561de0b389ef528c3704a1db6432c95fabe17608d",
    "4b2ef08d3c975a61d0b7491ae35c2f8614bdc37eaf6805926bd814a7950fe23c",
    "d2846fb1a93e50c71fd8a374c56b0e927b419ce206adf35821e74a8dfc90356b",
};

const initial: [64]u8 = blk: {
    var table: [64]u8 = undefined;
    for ([_]u8{ 58, 60, 62, 64, 57, 59, 61, 63 }, 0..) |top, row| {
        for (0..8) |column| table[8 * row + column] = top - 8 * column;
    }
    break :blk table;
};

/// Undoes `initial`.
const final: [64]u8 = blk: {
    var table: [64]u8 = undefined;
    for (initial, 1..) |place, i| table[place - 1] = i;
    break :blk table;
};

const round_places = [32]u8{
    16, 7, 20, 21, 29, 12, 28, 17, 1,  15, 23, 26, 5,  18, 31, 10,
    2,  8, 24, 14, 32, 27, 3,  9,  19, 13, 30, 6,  22, 11, 4,  25,
};

const key_bits = [56]u8{
    57, 49, 41, 33, 25, 17, 9,  1,  58, 50, 42, 34, 26, 18,
    10, 2,  59, 51, 43, 35, 27, 19, 11, 3,  60, 52, 44, 36,
    63, 55, 47, 39, 31, 23, 15, 7,  62, 54, 46, 38, 30, 22,
    14, 6,  61, 53, 45, 37, 29, 21, 13, 5,  28, 20, 12, 4,
};

const shifts = [16]u8{ 1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1 };

const round_bits = [48]u8{
    14, 17, 11, 24, 1,  5,  3,  28, 15, 6,  21, 10,
    23, 19, 12, 4,  26, 8,  16, 7,  27, 20, 13, 2,
    41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48,
    44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32,
};

test "it does what programs that read the service's files do" {
    // Enough blocks to come by both odd entries of the S-boxes.
    var plain: [64]u8 = undefined;
    for (&plain, 0..) |*byte, i| byte.* = @intCast(i);
    var enciphered: [64]u8 = undefined;
    _ = try std.fmt.hexToBytes(&enciphered, "ce92cac4ea3c8406cef33d598db37d30968eac2dcba124a4716fecba354e4cc1" ++
        "434cab9d533a00e2157b9a04ca9dbf392b97510549c4e97c5388f50f20931c3f");
    var bytes = plain;
    apply(.encipher, &bytes);
    try std.testing.expectEqualSlices(u8, &enciphered, &bytes);
    apply(.decipher, &bytes);
    try std.testing.expectEqualSlices(u8, &plain, &bytes);
}
