//! Pictures in memory, and what the preview does with them: cut a wallpaper to size, and blur
//! a part of it.

const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");

/// Blue, green, red and opacity.
const Pixel = @Vector(theme.pixel_bytes, f32);
const zero: Pixel = @splat(0);

/// `width` by `height` pixels of `theme.pixel_bytes`, without gaps between the rows.
pub const Picture = struct {
    width: usize = 0,
    height: usize = 0,
    bytes: []align(@alignOf(u32)) u8 = &.{},

    pub fn deinit(self: Picture, gpa: std.mem.Allocator) void {
        gpa.free(self.bytes);
    }

    /// Its pixels are then to be written anew.
    pub fn resize(self: *Picture, gpa: std.mem.Allocator, width: usize, height: usize) !void {
        if (width * height != self.width * self.height) {
            const bytes = try gpa.alignedAlloc(u8, .of(u32), width * height * theme.pixel_bytes);
            gpa.free(self.bytes);
            self.bytes = bytes;
        }
        self.width = width;
        self.height = height;
    }

    fn at(self: Picture, x: usize, y: usize) *[theme.pixel_bytes]u8 {
        return self.bytes[(y * self.width + x) * theme.pixel_bytes ..][0..theme.pixel_bytes];
    }

    fn get(self: Picture, x: usize, y: usize) Pixel {
        return pixelOf(self.bytes, y * self.width + x);
    }

    /// Writes `pixel`, which becomes opaque.
    fn put(self: Picture, x: usize, y: usize, pixel: Pixel) void {
        const limit: Pixel = @splat(theme.channel_max);
        self.at(x, y).* = @as(@Vector(theme.pixel_bytes, u8), @intFromFloat(@round(std.math.clamp(pixel, zero, limit))));
        self.at(x, y)[theme.pixel_bytes - 1] = theme.channel_max;
    }

    pub fn fill(self: Picture, color: theme.Color) void {
        const pixel: Pixel = .{ color.b, color.g, color.r, 1 };
        for (0..self.height) |y| for (0..self.width) |x| self.put(x, y, pixel * @as(Pixel, @splat(theme.channel_max)));
    }

    /// Fills it with the part of `source` that has its shape: the middle, and
    /// `theme.wallpaper_focus` of the way down.
    pub fn cover(self: Picture, gpa: std.mem.Allocator, source: ui.DecodedImage) !void {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const step = @min(ratio(source.w, self.width), ratio(source.h, self.height));
        const columns = try shares(arena, source.w, self.width, step, 1.0 / 2.0);
        const rows = try shares(arena, source.h, self.height, step, theme.wallpaper_focus);
        for (rows, 0..) |down, y| for (columns, 0..) |across, x| {
            var sum = zero;
            for (down.parts, down.first..) |part, row| {
                var line = zero;
                for (across.parts, across.first..) |share, column| line += pixelOf(source.bgra, row * source.w + column) * @as(Pixel, @splat(share));
                sum += line * @as(Pixel, @splat(part));
            }
            self.put(x, y, sum);
        };
    }
};

fn pixelOf(bytes: []const u8, index: usize) Pixel {
    return @floatFromInt(@as(@Vector(theme.pixel_bytes, u8), bytes[index * theme.pixel_bytes ..][0..theme.pixel_bytes].*));
}

/// How much a pixel takes from each of those in a line of the source, from `first` on.
const Shares = struct { first: usize, parts: []f32 };

/// Each pixel takes what lies under it, or under a width of one where the line grows longer:
/// that is the mean on the way down and a straight line between two on the way up.
fn shares(arena: std.mem.Allocator, from: usize, to: usize, step: f32, focus: f32) ![]Shares {
    const reach = (@max(1, step) + 1) / 2;
    const start = (float(from) - float(to) * step) * focus;
    const all = try arena.alloc(Shares, to);
    for (all, 0..) |*one, place| {
        const middle = start + middleOf(place) * step;
        const first: usize = @intFromFloat(@max(0, middle - reach));
        const end = @min(from, @as(usize, @intFromFloat(@ceil(middle + reach))));
        one.* = .{ .first = first, .parts = try arena.alloc(f32, end - first) };
        var sum: f32 = 0;
        for (one.parts, first..) |*part, i| {
            part.* = std.math.clamp(reach - @abs(middleOf(i) - middle), 0, 1);
            sum += part.*;
        }
        for (one.parts) |*part| part.* /= sum;
    }
    return all;
}

pub const Box = struct { x: usize, y: usize, width: usize, height: usize };

/// A rounded box in pixels.
pub const Shape = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    radius: f32,

    /// The pixels of `picture` that it touches.
    pub fn box(self: Shape, picture: Picture) Box {
        const x: usize = @intFromFloat(self.x);
        const y: usize = @intFromFloat(self.y);
        return .{
            .x = x,
            .y = y,
            .width = @min(picture.width, @as(usize, @intFromFloat(@ceil(self.x + self.width)))) - x,
            .height = @min(picture.height, @as(usize, @intFromFloat(@ceil(self.y + self.height)))) - y,
        };
    }

    /// How much of the pixel at `x`, `y` is inside.
    fn covers(self: Shape, x: usize, y: usize) f32 {
        const half_width = self.width / 2;
        const half_height = self.height / 2;
        const dx = @abs(float(x) + 1.0 / 2.0 - self.x - half_width) - half_width + self.radius;
        const dy = @abs(float(y) + 1.0 / 2.0 - self.y - half_height) - half_height + self.radius;
        const outside = std.math.hypot(@max(dx, 0), @max(dy, 0)) + @min(@max(dx, dy), 0) - self.radius;
        return std.math.clamp(1.0 / 2.0 - outside, 0, 1);
    }
};

/// One size of the picture while KWin's blur is worked out.
const Level = struct {
    width: usize,
    height: usize,
    pixels: []Pixel,

    fn init(arena: std.mem.Allocator, width: usize, height: usize) !Level {
        return .{ .width = @max(1, width), .height = @max(1, height), .pixels = try arena.alloc(Pixel, @max(1, width) * @max(1, height)) };
    }

    /// Between the four pixels around `x`, `y`, which are pixels from the corner. Past the
    /// edge it is as at the edge.
    fn sample(self: Level, x: f32, y: f32) Pixel {
        const column = std.math.clamp(x - 1.0 / 2.0, 0, float(self.width - 1));
        const row = std.math.clamp(y - 1.0 / 2.0, 0, float(self.height - 1));
        const left: usize = @intFromFloat(column);
        const top: usize = @intFromFloat(row);
        const right = @min(left + 1, self.width - 1);
        const below = @min(top + 1, self.height - 1) * self.width;
        const across: Pixel = @splat(column - float(left));
        const down: Pixel = @splat(row - float(top));
        const upper = std.math.lerp(self.pixels[top * self.width + left], self.pixels[top * self.width + right], across);
        const lower = std.math.lerp(self.pixels[below + left], self.pixels[below + right], across);
        return std.math.lerp(upper, lower, down);
    }

    /// KWin's downsample.frag.
    fn halved(self: Level, x: f32, y: f32, offset: f32) Pixel {
        const d = offset / 2;
        const corners = self.sample(x - d, y - d) + self.sample(x + d, y + d) + self.sample(x + d, y - d) + self.sample(x - d, y + d);
        return (self.sample(x, y) * @as(Pixel, @splat(theme.blur_middle)) + corners) / @as(Pixel, @splat(theme.blur_down));
    }

    /// KWin's upsample.frag.
    fn doubled(self: Level, x: f32, y: f32, offset: f32) Pixel {
        const d = offset / 2;
        const sides = self.sample(x - offset, y) + self.sample(x + offset, y) + self.sample(x, y - offset) + self.sample(x, y + offset);
        const corners = self.sample(x - d, y - d) + self.sample(x + d, y + d) + self.sample(x + d, y - d) + self.sample(x - d, y + d);
        return (sides + corners + corners) / @as(Pixel, @splat(theme.blur_up));
    }

    /// Fills it from `source`, whose whole it shows, with one of the two filters.
    fn from(self: Level, source: Level, comptime filter: fn (Level, f32, f32, f32) Pixel, offset: f32) void {
        const across = ratio(source.width, self.width);
        const down = ratio(source.height, self.height);
        for (0..self.height) |y| for (0..self.width) |x| {
            self.pixels[y * self.width + x] = filter(source, middleOf(x) * across, middleOf(y) * down, offset);
        };
    }
};

pub fn float(value: anytype) f32 {
    return @floatFromInt(value);
}

fn middleOf(place: usize) f32 {
    return float(place) + 1.0 / 2.0;
}

fn ratio(a: usize, b: usize) f32 {
    return float(a) / float(b);
}

/// Writes what `picture` has in the box of `shape` to `result`, which is as large, and blurs
/// what is inside `shape` as KWin does with `strength`, from 1. KWin works on logical pixels:
/// `scale` is how many pixels of the picture one has.
pub fn blur(gpa: std.mem.Allocator, picture: Picture, shape: Shape, strength: usize, scale: f32, result: Picture) !void {
    const halvings, const offset = theme.blurs[strength - 1];
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const width: usize = @intFromFloat(@round(shape.width / scale));
    const height: usize = @intFromFloat(@round(shape.height / scale));
    var levels: [theme.blurs[theme.blurs.len - 1][0] + 1]Level = undefined;
    for (levels[0 .. halvings + 1], 0..) |*level, i| level.* = try .init(arena, width >> @intCast(i), height >> @intCast(i));
    shrink(picture, shape, levels[0]);
    for (1..halvings + 1) |i| levels[i].from(levels[i - 1], Level.halved, offset);
    var i = halvings;
    while (i > 1) : (i -= 1) levels[i - 1].from(levels[i], Level.doubled, offset);

    const half = levels[1];
    const across = float(half.width) / shape.width;
    const down = float(half.height) / shape.height;
    const box = shape.box(picture);
    for (0..box.height) |row| for (0..box.width) |column| {
        const x = box.x + column;
        const y = box.y + row;
        const blurred = saturated(half.doubled((middleOf(x) - shape.x) * across, (middleOf(y) - shape.y) * down, offset));
        result.put(column, row, std.math.lerp(picture.get(x, y), blurred, @as(Pixel, @splat(shape.covers(x, y)))));
    };
}

/// What is under `shape`, one pixel for each logical one, each the mean of what it stands for.
fn shrink(picture: Picture, shape: Shape, level: Level) void {
    const across = shape.width / float(level.width);
    const down = shape.height / float(level.height);
    for (0..level.height) |row| for (0..level.width) |column| {
        const left = nearest(shape.x + float(column) * across, picture.width - 1);
        const top = nearest(shape.y + float(row) * down, picture.height - 1);
        const right = @max(left + 1, nearest(shape.x + float(column + 1) * across, picture.width));
        const bottom = @max(top + 1, nearest(shape.y + float(row + 1) * down, picture.height));
        var sum = zero;
        for (top..bottom) |y| for (left..right) |x| {
            sum += picture.get(x, y);
        };
        level.pixels[row * level.width + column] = sum / @as(Pixel, @splat(@floatFromInt((bottom - top) * (right - left))));
    };
}

fn nearest(at: f32, most: usize) usize {
    return @min(most, @as(usize, @intFromFloat(@round(@max(0, at)))));
}

/// KWin's colour matrix.
fn saturated(pixel: Pixel) Pixel {
    const l = theme.luminance;
    const grey: Pixel = @splat(@reduce(.Add, pixel * Pixel{ l[0], l[1], l[2], 0 }));
    return grey + (pixel - grey) * @as(Pixel, @splat(theme.blur_saturation));
}

const testing = std.testing;

fn sized(width: usize, height: usize) !Picture {
    var picture: Picture = .{};
    try picture.resize(testing.allocator, width, height);
    return picture;
}

test "a wallpaper fills the preview, from its middle and scaled evenly" {
    // Four columns: the outer ones are not seen in a square.
    const row = [_]u8{ 9, 9, 9, 255, 100, 0, 0, 255, 200, 0, 0, 255, 9, 9, 9, 255 };
    var bgra = row ++ row;
    var picture: Picture = .{};
    defer picture.deinit(testing.allocator);
    for ([_]usize{ 2, 40, 1 }) |side| {
        try picture.resize(testing.allocator, side, side);
        try picture.cover(testing.allocator, .{ .width = 4, .height = 2, .w = 4, .h = 2, .bgra = &bgra });
        switch (side) {
            2 => try testing.expectEqualSlices(u8, &.{ 100, 0, 0, 255, 200, 0, 0, 255 }, picture.bytes[0..8]),
            40 => try testing.expect(picture.at(12, 20)[0] < picture.at(28, 20)[0]),
            else => try testing.expectApproxEqAbs(150, float(picture.at(0, 0)[0]), 40),
        }
    }
}

test "the blur is inside the shape only, and stronger with its strength" {
    const picture = try sized(80, 40);
    defer picture.deinit(testing.allocator);
    for (0..40) |y| for (0..80) |x| picture.put(x, y, @splat(if (x < 40) 0 else 200));
    const shape: Shape = .{ .x = 10, .y = 10, .width = 60, .height = 20, .radius = 8 };
    const box = shape.box(picture);
    const blurred = try sized(box.width, box.height);
    defer blurred.deinit(testing.allocator);
    var edge: [2]u8 = undefined;
    for ([_]usize{ 1, 15 }, &edge) |strength, *seen| {
        try blur(testing.allocator, picture, shape, strength, 1, blurred);
        // In a rounded corner.
        try testing.expectEqual(200, blurred.at(59, 0)[0]);
        seen.* = blurred.at(18, 10)[0];
    }
    try testing.expectEqual(0, edge[0]);
    try testing.expect(edge[1] > 10);
}

test "a plain colour stays as it is under the blur" {
    const picture = try sized(40, 40);
    defer picture.deinit(testing.allocator);
    picture.fill(theme.black.mix(theme.white, 0.5));
    const blurred = try sized(40, 40);
    defer blurred.deinit(testing.allocator);
    try blur(testing.allocator, picture, .{ .x = 0, .y = 0, .width = 40, .height = 40, .radius = 0 }, 8, 2, blurred);
    try testing.expectEqualSlices(u8, picture.at(0, 0), blurred.at(20, 20));
}
