//! Soft shadows: a Gaussian blur of a coverage mask, layer behind layer.

const std = @import("std");
const tokens = @import("tokens.zig");
const blit = @import("blit.zig");

/// How far a layer is visible beyond the shape, in standard deviations.
const reach_sigmas = 2;
const fraction = @bitSizeOf(u24);

/// Buffer pixels of room `shadow` needs around a shape.
pub fn reach(shadow: tokens.Shadow, scale: f64) u32 {
    var result: f64 = 0;
    for (shadow.layers) |layer| {
        if (layer.alpha > 0) result = @max(result, (reach_sigmas * layer.sigma + @abs(layer.y)) * scale);
    }
    return @ceil(result);
}

/// The coverage of the shadow `source` casts, of the same size.
pub fn cast(source: blit.Mask, shadow: tokens.Shadow, scale: f64) blit.Mask {
    for (shadow.layers) |layer| {
        if (layer.alpha > 0 and layer.sigma * scale < tokens.half_resolution_sigma) return chain(source, shadow, scale);
    }
    const small = halved(source);
    defer small.deinit();
    const blurred = chain(small, shadow, scale / 2);
    defer blurred.deinit();
    return doubled(blurred, source);
}

/// Each layer is cast by the source and the layers before it together, and lies behind
/// them, as a chain of CSS drop shadows does.
fn chain(source: blit.Mask, shadow: tokens.Shadow, scale: f64) blit.Mask {
    const result: blit.Mask = .init(source.width, source.height, source.stride);
    const layer_mask: blit.Mask = .init(source.width, source.height, source.stride);
    defer layer_mask.deinit();
    for (shadow.layers) |layer| {
        if (layer.alpha == 0) continue;
        const offset: i64 = @round(layer.y * scale);
        for (0..source.height) |y| {
            const from = @as(i64, @intCast(y)) - offset;
            const out = layer_mask.row(y);
            if (from < 0 or from >= source.height) {
                @memset(out, 0);
                continue;
            }
            for (out, source.row(@intCast(from)), result.row(@intCast(from))) |*o, a, b| o.* = together(a, b);
        }
        gaussian(layer_mask, layer.sigma * scale);
        const alpha: u32 = @round(layer.alpha * tokens.channel_max);
        for (result.pixels, layer_mask.pixels) |*under, value| {
            const weighed = @min((value * alpha + tokens.channel_max / 2) / tokens.channel_max, tokens.channel_max);
            under.* = together(under.*, @intCast(weighed));
        }
    }
    return result;
}

/// `source` at half its size, each pixel the mean of four.
fn halved(source: blit.Mask) blit.Mask {
    const width = (source.width + 1) / 2;
    const result: blit.Mask = .init(width, (source.height + 1) / 2, width);
    for (0..result.height) |y| {
        const upper = source.row(2 * y);
        const lower = if (2 * y + 1 < source.height) source.row(2 * y + 1) else null;
        for (result.row(y), 0..) |*o, x| {
            var sum: u32 = upper[2 * x];
            if (2 * x + 1 < upper.len) sum += upper[2 * x + 1];
            if (lower) |row| {
                sum += row[2 * x];
                if (2 * x + 1 < row.len) sum += row[2 * x + 1];
            }
            o.* = @intCast((sum + 2) / (2 * 2));
        }
    }
    return result;
}

/// `small` at twice its size, shaped like `like`. A pixel lies a quarter of the way from
/// its small pixel to the next, in both directions.
fn doubled(small: blit.Mask, like: blit.Mask) blit.Mask {
    const result: blit.Mask = .init(like.width, like.height, like.stride);
    const mixed = blit.alloc(u16, small.width);
    defer std.heap.c_allocator.free(mixed);
    for (0..result.height) |y| {
        const near = y / 2;
        const far = if (y % 2 == 0) near -| 1 else @min(near + 1, small.height - 1);
        // Three parts of the near row to one of the far one, then the same along the row.
        for (mixed, small.row(near), small.row(far)) |*m, a, b| m.* = @as(u16, a) * (2 + 1) + b;
        for (result.row(y), 0..) |*o, x| {
            const under = x / 2;
            const beside = if (x % 2 == 0) under -| 1 else @min(under + 1, small.width - 1);
            o.* = @intCast((@as(u32, mixed[under]) * (2 + 1) + mixed[beside] + 2 * 2 * 2) / (2 * 2 * 2 * 2));
        }
    }
    return result;
}

/// The coverage of two translucent layers on each other.
fn together(a: u8, b: u8) u8 {
    const max = tokens.channel_max;
    return @intCast(@as(u32, a) + (@as(u32, b) * (max - @as(u32, a)) + max / 2) / max);
}

/// Widths of the box blurs that together spread as far as a Gaussian of `sigma` does.
fn boxes(sigma: f64) [tokens.blur_passes]u32 {
    const passes: f64 = tokens.blur_passes;
    const variance = sigma * sigma * tokens.box_variance_divisor;
    var narrow: u32 = @floor(@sqrt(variance / passes + 1));
    if (narrow % 2 == 0) narrow -= 1;
    const w: f64 = @floatFromInt(narrow);
    // A box two wider adds 4 w + 4 to the variance; this many of them come closest.
    const step = 2 * (2 * w + 2);
    const wider: u32 = @round(std.math.clamp((variance - passes * (w * w - 1)) / step, 0, passes));
    var result: [tokens.blur_passes]u32 = @splat(narrow);
    for (result[0..wider]) |*width| width.* += 2;
    return result;
}

/// Blurs `mask` in place; what is outside it counts as empty.
pub fn gaussian(mask: blit.Mask, sigma: f64) void {
    const scratch: blit.Mask = .init(mask.width, mask.height, mask.stride);
    defer scratch.deinit();
    const sums = blit.alloc(u32, mask.width);
    defer std.heap.c_allocator.free(sums);
    for (boxes(sigma)) |width| {
        horizontal(mask, scratch, width);
        vertical(scratch, mask, width, sums);
    }
}

/// Several rows at once, their running sums side by side, since along a row each sum
/// waits for the one before it.
fn horizontal(from: blit.Mask, to: blit.Mask, width: u32) void {
    var y: usize = 0;
    while (y + tokens.blit_lanes <= from.height) : (y += tokens.blit_lanes) horizontalRows(tokens.blit_lanes, from, to, y, width);
    while (y < from.height) : (y += 1) horizontalRows(1, from, to, y, width);
}

fn horizontalRows(comptime rows: usize, from: blit.Mask, to: blit.Mask, top: usize, width: u32) void {
    const Sums = @Vector(rows, u32);
    const radius = width / 2;
    const share: Sums = @splat((1 << fraction) / width);
    const half: Sums = @splat(1 << (fraction - 1));
    const shift: @Vector(rows, u5) = @splat(fraction);
    var in: [rows][]const u8 = undefined;
    var out: [rows][]u8 = undefined;
    for (&in, &out, top..) |*a, *b, y| {
        a.* = from.row(y);
        b.* = to.row(y);
    }
    var sum: Sums = @splat(0);
    for (0..@min(radius, from.width)) |x| sum += column(rows, &in, x);
    for (0..from.width) |x| {
        if (x + radius < from.width) sum += column(rows, &in, x + radius);
        const value: [rows]u32 = (sum * share + half) >> shift;
        inline for (0..rows) |i| out[i][x] = @intCast(value[i]);
        if (x >= radius) sum -= column(rows, &in, x - radius);
    }
}

fn column(comptime rows: usize, in: *const [rows][]const u8, x: usize) @Vector(rows, u32) {
    var result: [rows]u32 = undefined;
    inline for (0..rows) |i| result[i] = in[i][x];
    return result;
}

/// Row by row with a running sum per column, which the compiler can do many at a time.
fn vertical(from: blit.Mask, to: blit.Mask, width: u32, sums: []u32) void {
    const radius = width / 2;
    const share: u32 = (1 << fraction) / width;
    @memset(sums, 0);
    for (0..@min(radius, from.height)) |y| {
        for (sums, from.row(y)) |*sum, value| sum.* += value;
    }
    for (0..to.height) |y| {
        if (y + radius < from.height) {
            for (sums, from.row(y + radius)) |*sum, value| sum.* += value;
        }
        for (to.row(y), sums) |*o, sum| o.* = @intCast((sum * share + (1 << (fraction - 1))) >> fraction);
        if (y >= radius) {
            for (sums, from.row(y - radius)) |*sum, value| sum.* -= value;
        }
    }
}

test "a blur spreads a point evenly and keeps its weight" {
    for ([_]f64{ 1, 3, 8 }) |sigma| {
        const size = 161;
        const middle = size / 2;
        const mask: blit.Mask = .init(size, size, size);
        defer mask.deinit();
        for (middle - 20..middle + 21) |y| @memset(mask.row(y)[middle - 20 .. middle + 21], 255);
        gaussian(mask, sigma);
        try std.testing.expectEqual(mask.row(middle)[middle - 25], mask.row(middle)[middle + 25]);
        // The two directions round apart by a step.
        try std.testing.expectApproxEqAbs(@as(f64, @floatFromInt(mask.row(middle - 25)[middle])), @as(f64, @floatFromInt(mask.row(middle)[middle + 25])), 1);
        // At the edge of a wide shape half of the weight is left, a little more for the pixel's width.
        try std.testing.expectApproxEqAbs(128, @as(f64, @floatFromInt(mask.row(middle)[middle + 20])), 60 / sigma);
    }
}

test "a shadow cast at half the resolution is the one cast in full" {
    const mask: blit.Mask = .init(121, 101, 124);
    defer mask.deinit();
    for (40..60) |y| @memset(mask.row(y)[41..80], 255);
    const shadow: tokens.Shadow = .{ .rgb = 0, .layers = .{ .{ .y = 2, .sigma = 3, .alpha = 0.75 }, .{ .y = 0, .sigma = 9, .alpha = 0.6 } } };
    const quick = cast(mask, shadow, 1);
    defer quick.deinit();
    const full = chain(mask, shadow, 1);
    defer full.deinit();
    for (0..mask.height) |y| {
        for (quick.row(y), full.row(y)) |a, b| try std.testing.expect(@max(a, b) - @min(a, b) <= 6);
    }
}

test "a shadow is moved down, weakened and room for it is asked" {
    const mask: blit.Mask = .init(41, 41, 41);
    defer mask.deinit();
    for (15..26) |y| @memset(mask.row(y)[15..26], 255);
    const shadow: tokens.Shadow = .{ .rgb = 0, .layers = .{ .{ .y = 4, .sigma = 1, .alpha = 0.5 }, .{ .y = 0, .sigma = 1, .alpha = 0 } } };
    const result = cast(mask, shadow, 1);
    defer result.deinit();
    try std.testing.expectEqual(128, result.row(24)[20]);
    try std.testing.expectEqual(0, result.row(12)[20]);
    try std.testing.expectEqual(12, reach(shadow, 2));
    // A glow is thickened only up to solid.
    var thick = shadow;
    thick.layers[0].alpha = 4;
    const glow = cast(mask, thick, 1);
    defer glow.deinit();
    try std.testing.expectEqual(255, glow.row(24)[20]);
}
