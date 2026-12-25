//! How a line too long for the card moves through it.

const std = @import("std");
const types = @import("types");
const paint = @import("paint.zig");

const testing = std.testing;

/// What is drawn, and how.
const Shot = struct {
    words: []const u8,
    max_width: u32,
    scale: f64,
    /// The sides of the card left out, where a cut line fades.
    side: f64,
    sweeping: bool,
};

/// The ink in the row of pixels through the middle of the card, at `fraction` of the
/// singing. The caller frees it.
fn rowAt(painter: *paint.Painter, shot: Shot, fraction: f32) ![]f64 {
    const words = shot.words;
    const scale = shot.scale;
    // Clear glass is dark enough that the ink is all that stands above it.
    const panel: types.Panel = .{ .content = .{ .lyric = .{ .text = words, .sung = .{ .to = words.len, .fraction = fraction } } }, .style = .{ .material = .clear }, .sweeping = shot.sweeping };
    const card_size = painter.prepare(panel, shot.max_width).card;
    const bar = paint.barWidth(panel);
    const spots: paint.Spots = .around(.{ .card = .{ .x = 0, .y = 0, .width = @floatFromInt(card_size.width), .height = @floatFromInt(card_size.height) } }, 0, bar, std.math.inf(f64), null);
    const size = spots.size();
    const width: u32 = @round(@as(f64, @floatFromInt(size.width)) * scale);
    const height: u32 = @round(@as(f64, @floatFromInt(size.height)) * scale);
    const pixels = try testing.allocator.alignedAlloc(u8, .of(u32), width * height * @sizeOf(u32));
    defer testing.allocator.free(pixels);
    painter.draw(.{ .pixels = pixels, .width = width, .height = height, .stride = width * @sizeOf(u32), .scale = scale }, panel, spots);
    const card = spots.card;
    const line = width * @as(usize, @round((card.y + card.height / 2) * scale));
    const left: usize = @round((card.x + shot.side) * scale);
    const right: usize = @round((card.x + card.width - shot.side) * scale);
    const row = try testing.allocator.alloc(f64, right - left);
    const seen = std.mem.bytesAsSlice(u32, pixels)[line + left .. line + right];
    // The glass, where there is no ink.
    const ground: u8 = @truncate(seen[0]);
    for (row, seen) |*value, pixel| value.* = @floatFromInt(@as(u8, @truncate(pixel)) -| ground);
    return row;
}

/// Where the stroke is along the row, to the fraction of a pixel.
fn strokeIn(row: []const f64) f64 {
    var sum: f64 = 0;
    var weighed: f64 = 0;
    for (row, 0..) |value, x| {
        sum += value;
        weighed += value * @as(f64, @floatFromInt(x));
    }
    return weighed / sum;
}

test "a long line moves as evenly as it is sung, by less than a pixel a frame" {
    var painter: paint.Painter = .init();
    defer painter.deinit();
    // One upright stroke, left of where the singing is while the line scrolls, on a
    // monitor with a refresh every 4.17 ms.
    const words = @as([170]u8, @splat(' ')) ++ "|" ++ @as([200]u8, @splat(' '));
    const shot: Shot = .{ .words = words, .max_width = 900, .scale = 1.25, .side = 60, .sweeping = true };
    const frames = 40;
    const per_frame = 1.0 / (30.0 * 240.0);
    var before: ?f64 = null;
    for (0..frames) |i| {
        const row = try rowAt(&painter, shot, @floatCast(0.5 + per_frame * @as(f64, @floatFromInt(i))));
        defer testing.allocator.free(row);
        const now = strokeIn(row);
        if (before) |last| try testing.expectApproxEqAbs(painter.current.line.width() * shot.scale * per_frame, last - now, 0.03);
        before = now;
    }
}

test "a long line at rest stands on whole pixels, as sharp in one place as in another" {
    var painter: paint.Painter = .init();
    defer painter.deinit();
    const words = @as([170]u8, @splat(' ')) ++ "|" ++ @as([200]u8, @splat(' '));
    const shot: Shot = .{ .words = words, .max_width = 900, .scale = 1.25, .side = 60, .sweeping = false };
    var first: ?[]f64 = null;
    defer if (first) |row| testing.allocator.free(row);
    for ([_]f32{ 0.5, 0.5002, 0.5005, 0.503, 0.51 }) |fraction| {
        const row = try rowAt(&painter, shot, fraction);
        std.mem.sort(f64, row, {}, std.sort.desc(f64));
        if (first) |sharp| {
            defer testing.allocator.free(row);
            try testing.expectEqualSlices(f64, sharp[0..20], row[0..20]);
        } else first = row;
    }
}
