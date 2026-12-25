//! The raised card that lists and pickers open on.

const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const Frame = @import("frame.zig").Frame;

/// Under `box`, from `left`, or above it when there is no room below; always whole inside the window.
pub const Beside = struct { box: ui.Rect, left: f32 };

/// Opens the card. `close` ends it. Without `beside` it is in the flow of the page, as only the
/// catalogue shows it.
pub fn open(f: Frame, beside: ?Beside, width: f32, height: f32) void {
    var style: ui.Style = .{
        .width = .{ .px = width },
        .height = .{ .px = @min(height, f.c.size.h - 2 * theme.s1) },
        .occlude = true,
    };
    if (beside) |by| {
        style.fixed = true;
        style.absolute = true;
        style.layer = 2;
        style.offset = .{ .x = std.math.clamp(by.left, theme.s1, f.c.size.w - width - theme.s1), .y = top(by.box, style.height.px, f.c.size.h) };
    }
    const index = f.c.open(style, null);
    // A press between its parts keeps the focus, and the popup with it.
    if (beside != null) _ = f.look(index, .live, false);
    f.surface(theme.radius_large, f.colors.popup, f.colors.control_edge, .{ .color = f.colors.popup_shadow, .blur = theme.popup_blur, .y = theme.popup_drop, .spread = theme.popup_spread });
}

fn top(box: ui.Rect, height: f32, window: f32) f32 {
    const below = box.y + box.h + theme.s1;
    const above = box.y - theme.s1 - height;
    if (below + height + theme.s1 <= window) return below;
    // With room on neither side it covers its box.
    return if (above >= theme.s1) above else window - height - theme.s1;
}

/// Covers the window under an open popup. Whether it was clicked, which closes the popup and does nothing else.
pub fn clickedOutside(f: Frame) bool {
    const index = f.c.open(.{ .fixed = true, .absolute = true, .width = .fill, .height = .fill, .layer = 1, .occlude = true }, null);
    defer f.c.end();
    return f.look(index, .live, false).clicked;
}

const std = @import("std");

test "a popup without room below opens above" {
    const box: ui.Rect = .{ .x = 0, .y = 400, .w = 184, .h = 32 };
    try std.testing.expectEqual(436, top(box, 100, 608));
    try std.testing.expectEqual(186, top(box, 210, 608));
}
