//! A card narrower than its lines: how long it is, and how the line and its translation
//! both move through it.

const std = @import("std");
const types = @import("types");
const paint = @import("paint.zig");
const tokens = @import("tokens.zig");
const tests = @import("tests.zig");

const testing = std.testing;

/// Where the stroke ink of one row of a lyric with a translation is, from the left of
/// what the row shows in, as a part of its width.
fn strokeAt(most: u32, text: []const u8, translation: []const u8, sung: types.Sung, row: enum { line, translation }) !f64 {
    var painter: paint.Painter = .init();
    defer painter.deinit();
    // Clear glass is dark enough that the ink is all that stands above it.
    const panel: types.Panel = .{ .content = .{ .lyric = .{ .text = text, .translation = translation, .sung = sung } }, .style = .{ .material = .clear } };
    const spots = tests.layOut(&painter, panel, most);
    const frame = try tests.testFrame(&painter, panel, 1);
    defer frame.deinit();
    painter.draw(frame.canvas, panel, spots);
    const metrics: tokens.Metrics = .of(panel.style);
    const above = if (row == .line) metrics.lyric_row / 2 else metrics.lyric_row + metrics.translation_row / 2;
    const y: usize = @round(spots.card.y + metrics.pad_top + above);
    const left: usize = @round(spots.card.x + metrics.pad_x);
    const view: usize = @round(spots.card.width - 2 * metrics.pad_x);
    const seen = std.mem.bytesAsSlice(u32, frame.canvas.pixels)[y * frame.canvas.width ..][left..][0..view];
    var sum: f64 = 0;
    var weighed: f64 = 0;
    // A few rows of pixels, so that the stroke is met whatever the baseline.
    const ground: u8 = @truncate(std.mem.bytesAsSlice(u32, frame.canvas.pixels)[y * frame.canvas.width + @as(usize, @round(spots.card.x + 2))]);
    for (seen, 0..) |pixel, x| {
        const value: f64 = @floatFromInt(@as(u8, @truncate(pixel)) -| ground);
        sum += value;
        weighed += value * @as(f64, @floatFromInt(x));
    }
    try testing.expect(sum > 0);
    return weighed / sum / @as(f64, @floatFromInt(view));
}

fn start(text: []const u8, words: bool) types.Sung {
    return .{ .to = if (words) 1 else text.len, .fraction = 0 };
}

fn end(text: []const u8, words: bool) types.Sung {
    return .{ .from = if (words) text.len - 1 else 0, .to = text.len, .fraction = 1 };
}

test "a long line and a long translation begin at their beginnings and end at their ends" {
    // A card of 500, and an upright stroke at either end of texts far wider than it.
    const most = 500 + 2 * tokens.margin_x;
    const long = "|" ++ @as([150]u8, @splat(' ')) ++ "|";
    const longer = "|" ++ @as([260]u8, @splat(' ')) ++ "|";
    const short = "|";
    for ([_]struct { line: []const u8, translation: []const u8 }{
        .{ .line = long, .translation = longer },
        .{ .line = longer, .translation = long },
        .{ .line = long, .translation = short },
        .{ .line = short, .translation = longer },
    }) |pair| {
        for ([_]bool{ false, true }) |words| {
            // A line of one stroke has no word timing to speak of.
            const timed = words and pair.line.len > 1;
            for ([_]struct { sung: types.Sung, at: f64 }{
                .{ .sung = start(pair.line, timed), .at = 0 },
                .{ .sung = end(pair.line, timed), .at = 1 },
            }) |moment| {
                const line = try strokeAt(most, pair.line, pair.translation, moment.sung, .line);
                const translation = try strokeAt(most, pair.line, pair.translation, moment.sung, .translation);
                // A short row stays in the middle, a long one shows the end it is at.
                try testing.expectApproxEqAbs(if (pair.line.len > 1) moment.at else 0.5, line, 0.05);
                try testing.expectApproxEqAbs(if (pair.translation.len > 1) moment.at else 0.5, translation, 0.05);
            }
        }
    }
}

test "a minimum wider than the widest card gives the widest, and nothing goes below the least" {
    const most = 500 + 2 * tokens.margin_x;
    var painter: paint.Painter = .init();
    defer painter.deinit();
    var panel = tests.lyric("i", .{});
    panel.min_width = 4000;
    try testing.expectEqual(500, painter.prepare(panel, most).card.width);
    const metrics: tokens.Metrics = .of(panel.style);
    const least: u32 = @intFromFloat(2 * @ceil((2 * (metrics.radius + tokens.margin_x) + 1) / 2));
    for ([_]f64{ 0, 4000 }) |min_width| {
        panel.min_width = min_width;
        try testing.expectEqual(least, painter.prepare(panel, 2 * tokens.margin_x + 20).card.width);
    }
}

test "the widest card has room for text, its corners and shadow, and is on the output" {
    const margins = 2 * tokens.margin_x;
    try testing.expectEqual(1536 + margins, paint.widest(.{}, 1920));
    // Two sides' room and four letters of the size 40.
    try testing.expectEqual(232 + margins, paint.widest(.{ .width = 0.1 }, 640));
    // Round corners and both ends of the shadow take more than small letters do.
    try testing.expectEqual(113 + margins, paint.widest(.{ .width = 0.1, .size = 16, .radius = 1 }, 640));
    try testing.expectEqual(400 + margins, paint.widest(.{ .width = 0.1, .size = 96 }, 400));
}

test "a short title is not cut in the narrowest card" {
    const style: types.Style = .{ .width = 0.1, .radius = 1 };
    const panel: types.Panel = .{ .content = .{ .song = .{ .title = .{ .text = "Song" } } }, .style = style };
    var painter: paint.Painter = .init();
    defer painter.deinit();
    _ = painter.prepare(panel, 2000);
    const whole = painter.current.line.width();
    _ = painter.prepare(panel, paint.widest(style, 640));
    try testing.expectEqual(whole, painter.current.line.width());
}
