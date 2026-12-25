//! The corners of the card, as a person chooses them.

const std = @import("std");
const types = @import("types");
const paint = @import("paint.zig");
const tests = @import("tests.zig");

const Painter = paint.Painter;

test "the radius is that part of the lyric size, on the card and in what is blurred" {
    var painter: Painter = .init();
    defer painter.deinit();
    var panel = tests.lyric("", .{});
    panel.style.opacity = 1;
    for (std.enums.values(types.Material)) |material| {
        panel.style.material = material;
        for ([_]f32{ 0, 0.55, 1 }, [_]f64{ 0, 22, 40 }) |ratio, radius| {
            panel.style.radius = ratio;
            const spots = tests.layOut(&painter, panel, 2000);
            const blurred = paint.blurShapes(panel, spots).card;
            if (material == .clear) try std.testing.expectEqual(null, blurred) else try std.testing.expectEqual(radius, blurred.?.radius);
            const frame = try tests.testFrame(&painter, panel, 1);
            defer frame.deinit();
            try std.testing.expectEqual(radius, painter.card_pane.?.spec.radius);
            // The outermost pixel of each corner: the card only where the corners are square.
            const card = spots.cardAt(panel.change);
            for ([_]f64{ @round(card.x), @round(card.x + card.width) - 1 }) |x| {
                for ([_]f64{ @round(card.y), @round(card.y + card.height) - 1 }) |y| {
                    try std.testing.expectEqual(ratio == 0, frame.alpha(x, y) > tests.solid);
                }
            }
        }
    }
}
