//! Composites coverage masks into the canvas's premultiplied ARGB pixels. A frame goes
//! through here rather than Cairo so that a colour per column costs no more than one colour.

const std = @import("std");
const tokens = @import("tokens.zig");

/// Coverage, one byte a pixel, `stride` bytes a row. `x` and `y` place it relative to an origin.
pub const Mask = struct {
    pixels: []u8,
    width: u32,
    height: u32,
    stride: u32,
    x: i32 = 0,
    y: i32 = 0,

    /// All zero.
    pub fn init(width: u32, height: u32, stride: u32) Mask {
        const pixels = alloc(u8, @as(usize, stride) * height);
        @memset(pixels, 0);
        return .{ .pixels = pixels, .width = width, .height = height, .stride = stride };
    }

    pub fn deinit(self: Mask) void {
        std.heap.c_allocator.free(self.pixels);
    }

    pub fn row(self: Mask, y: usize) []u8 {
        return self.pixels[y * self.stride ..][0..self.width];
    }
};

/// Memory for a cache. There is no frame without it.
pub fn alloc(comptime T: type, length: usize) []T {
    return std.heap.c_allocator.alloc(T, length) catch @panic("out of memory");
}

/// The canvas, `stride` pixels a row.
pub const Target = struct {
    pixels: []u32,
    width: u32,
    height: u32,
    stride: u32,

    pub fn row(self: Target, y: usize) []u32 {
        return self.pixels[y * self.stride ..][0..self.width];
    }
};

/// Buffer pixels, the right and bottom ones excluded.
pub const Box = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,

    pub fn intersect(self: Box, other: Box) Box {
        return .{
            .left = @max(self.left, other.left),
            .top = @max(self.top, other.top),
            .right = @min(self.right, other.right),
            .bottom = @min(self.bottom, other.bottom),
        };
    }
};

const lanes = tokens.blit_lanes;
const chunk = tokens.blit_chunk;
const Pixels = @Vector(lanes, u32);

/// The low byte of each 16 bit half: two of the four channels.
const halves: u32 = std.math.maxInt(u8) | @as(u32, std.math.maxInt(u8)) << @bitSizeOf(u16);
const rounding: u32 = (1 | 1 << @bitSizeOf(u16)) << (@bitSizeOf(u8) - 1);

/// Every channel of `pixel` times `by` / 255, two channels at a time.
fn scaled(pixel: Pixels, by: Pixels) Pixels {
    const byte: @Vector(lanes, u5) = @splat(@bitSizeOf(u8));
    const mask: Pixels = @splat(halves);
    var low = (pixel & mask) * by + @as(Pixels, @splat(rounding));
    low = (low + ((low >> byte) & mask)) >> byte & mask;
    var high = ((pixel >> byte) & mask) * by + @as(Pixels, @splat(rounding));
    high = (high + ((high >> byte) & mask)) & ~mask;
    return low | high;
}

/// A part of a whole, 0 to 1, as coverage is given.
pub fn share(part: f64) u8 {
    return @round(std.math.clamp(part, 0, 1) * std.math.maxInt(u8));
}

/// The premultiplied pixel `way` of the way from `here` to `there`.
pub fn between(here: u32, there: u32, way: u8) u32 {
    return (scaled(@splat(here), @splat(std.math.maxInt(u8) - way)) + scaled(@splat(there), @splat(way)))[0];
}

/// Puts `color` through `coverage` over `pixels`; all premultiplied.
fn over(pixels: *[lanes]u32, color: Pixels, coverage: @Vector(lanes, u8)) void {
    const source = scaled(color, coverage);
    const alpha = source >> @as(@Vector(lanes, u5), @splat(@bitSizeOf(u24)));
    const rest = @as(Pixels, @splat(std.math.maxInt(u8))) - alpha;
    pixels.* = source + scaled(pixels.*, rest);
}

/// Composites `source` through `mask`, whose origin is at `x`, `y`, inside `clip`.
/// `source.at(column)` is the premultiplied colour of a column of the target. The mask
/// stands `part` of a pixel, a `share`, further right: each column then has some of the
/// one before it. The outermost ones are left out for that; a mask has no ink there.
pub fn composite(target: Target, mask: Mask, x: i32, part: u8, y: i32, clip: Box, source: anytype) void {
    const left = x + mask.x;
    const top = y + mask.y;
    const box = clip.intersect(.{ .left = 0, .top = 0, .right = @intCast(target.width), .bottom = @intCast(target.height) })
        .intersect(.{ .left = left + @intFromBool(part > 0), .top = top, .right = left + @as(i32, @intCast(mask.width)), .bottom = top + @as(i32, @intCast(mask.height)) });
    if (box.left >= box.right or box.top >= box.bottom) return;

    var colors: [chunk]u32 = undefined;
    var shifted: [chunk]u8 = undefined;
    var from = box.left;
    while (from < box.right) : (from += chunk) {
        const length: usize = @intCast(@min(chunk, box.right - from));
        for (colors[0..length], 0..) |*color, i| color.* = source.at(from + @as(i32, @intCast(i)));
        var line = box.top;
        while (line < box.bottom) : (line += 1) {
            const row = mask.row(@intCast(line - top));
            const column: usize = @intCast(from - left);
            const pixels = target.row(@intCast(line))[@intCast(from)..][0..length];
            if (part == 0) {
                compositeRow(pixels, row[column..][0..length], colors[0..length]);
            } else {
                shift(shifted[0..length], row[column - 1 ..][0 .. length + 1], part);
                compositeRow(pixels, shifted[0..length], colors[0..length]);
            }
        }
    }
}

/// Moves the coverage in `row` right by `part` of a pixel. `row` begins one column earlier than `out`.
fn shift(out: []u8, row: []const u8, part: u8) void {
    const Wide = @Vector(lanes, u16);
    const byte: @Vector(lanes, u4) = @splat(@bitSizeOf(u8));
    const stays: Wide = @splat(std.math.maxInt(u8) - part);
    const goes: Wide = @splat(part);
    const half: Wide = @splat(1 << (@bitSizeOf(u8) - 1));
    var i: usize = 0;
    while (i < out.len) : (i += lanes) {
        const sum = @as(Wide, load(row[i + 1 ..])) * stays + @as(Wide, load(row[i..])) * goes + half;
        const moved: [lanes]u8 = @as(@Vector(lanes, u8), @intCast((sum + (sum >> byte)) >> byte));
        const length = @min(lanes, out.len - i);
        @memcpy(out[i..][0..length], moved[0..length]);
    }
}

/// The first values of `from`, and zeros where it has too few.
fn load(from: []const u8) @Vector(lanes, u8) {
    if (from.len >= lanes) return from[0..lanes].*;
    var values: [lanes]u8 = @splat(0);
    @memcpy(values[0..from.len], from);
    return values;
}

fn compositeRow(pixels: []u32, coverage: []const u8, colors: []const u32) void {
    var i: usize = 0;
    while (i + lanes <= pixels.len) : (i += lanes) {
        const covered: @Vector(lanes, u8) = coverage[i..][0..lanes].*;
        // Most of a text's box holds no ink.
        if (@reduce(.Or, covered) == 0) continue;
        over(pixels[i..][0..lanes], colors[i..][0..lanes].*, covered);
    }
    const left = pixels.len - i;
    if (left == 0) return;
    var rest: [lanes]u32 = @splat(0);
    var covered: [lanes]u8 = @splat(0);
    var color: [lanes]u32 = @splat(0);
    @memcpy(rest[0..left], pixels[i..]);
    @memcpy(covered[0..left], coverage[i..]);
    @memcpy(color[0..left], colors[i..]);
    over(&rest, color, covered);
    @memcpy(pixels[i..], rest[0..left]);
}

/// `rgb` at `alpha` as a premultiplied ARGB pixel.
pub fn premultiplied(rgb: u24, alpha: f64) u32 {
    const covered = std.math.clamp(alpha, 0, 1);
    var result: u32 = @round(covered * tokens.channel_max);
    for (tokens.channels(rgb)) |value| result = result << @bitSizeOf(u8) | @as(u32, @round(value * covered));
    return result;
}

const Plain = struct {
    color: u32,

    fn at(self: Plain, _: i32) u32 {
        return self.color;
    }
};

test "a colour goes through a mask onto what is there" {
    var pixels: [24]u32 = @splat(0xff000000);
    const mask: Mask = .init(11, 1, 12);
    defer mask.deinit();
    @memset(mask.row(0), 255);
    mask.row(0)[10] = 128;
    const target: Target = .{ .pixels = &pixels, .width = 12, .height = 2, .stride = 12 };
    composite(target, mask, 0, 0, 1, .{ .left = 1, .top = 0, .right = 12, .bottom = 2 }, Plain{ .color = 0xffffffff });
    // Outside the clip, inside it, by half coverage, and past the mask.
    try std.testing.expectEqual(0xff000000, pixels[12]);
    try std.testing.expectEqual(0xffffffff, pixels[13]);
    try std.testing.expectEqual(0xff808080, pixels[22]);
    try std.testing.expectEqual(0xff000000, pixels[23]);
    try std.testing.expectEqual(0xff000000, pixels[11]);
}

test "between two pixels a mask gives each its share" {
    var pixels: [20]u32 = @splat(0);
    // One column of ink, with the empty ones every mask has around it.
    const mask: Mask = .init(12, 1, 12);
    defer mask.deinit();
    mask.row(0)[9] = 255;
    const target: Target = .{ .pixels = &pixels, .width = 20, .height = 1, .stride = 20 };
    composite(target, mask, 3, share(0.25), 0, .{ .left = 0, .top = 0, .right = 20, .bottom = 1 }, Plain{ .color = 0xffffffff });
    for (pixels, 0..) |pixel, x| {
        const wanted: u32 = switch (x) {
            12 => 0xbfbfbfbf,
            13 => 0x40404040,
            else => 0,
        };
        try std.testing.expectEqual(wanted, pixel);
    }
}

test "a mask partly off the target is cut" {
    var pixels: [4]u32 = @splat(0);
    const mask: Mask = .init(4, 4, 4);
    defer mask.deinit();
    @memset(mask.pixels, 255);
    const target: Target = .{ .pixels = &pixels, .width = 2, .height = 2, .stride = 2 };
    composite(target, mask, -3, 0, -3, .{ .left = -9, .top = -9, .right = 9, .bottom = 9 }, Plain{ .color = 0x80800000 });
    try std.testing.expectEqualSlices(u32, &.{ 0x80800000, 0, 0, 0 }, &pixels);
}
