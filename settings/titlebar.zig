//! The title bar, which the window draws itself: an empty place on it moves the window, and a
//! double click there makes it large.

const nanoui = @import("nanoui");
const theme = @import("theme.zig");
const button = @import("button.zig");
const Frame = @import("frame.zig").Frame;
const button_layout = @import("button_layout.zig");
const Layout = button_layout.Layout;

pub const Action = enum { none, minimize, maximize, close };

pub fn titleBar(f: Frame, title: []const u8, layout: Layout, maximized: bool) Action {
    const c = f.c;
    c.title_bar_height = theme.title_bar_height;
    _ = c.open(.{ .direction = .row, .align_items = .center, .justify = .center, .width = .fill, .height = .{ .px = theme.title_bar_height }, .background = f.colors.title_bar, .window_drag = true }, null);
    defer c.end();
    f.text(title, .{ .type = theme.small, .dim = true });
    // Each icon keeps the middle of its button, and the outermost one stands `s4` from its edge.
    const out = (theme.small_control - theme.icon) / 2;
    _ = c.open(.{ .absolute = true, .direction = .row, .align_items = .center, .width = .fill, .height = .fill, .gap = theme.s4 - 2 * out, .padding = .xy(theme.s4 - out, 0) }, null);
    defer c.end();
    const left = buttons(f, layout.left, maximized);
    nanoui.ui.spacer(f.c);
    const right = buttons(f, layout.right, maximized);
    return if (left != .none) left else right;
}

/// The buttons of one side, and which was pressed.
fn buttons(f: Frame, side: button_layout.Side, maximized: bool) Action {
    var action: Action = .none;
    for (side) |place| {
        const which = place orelse break;
        const pressed = switch (which) {
            .minimize => button.iconButton(f, .minus, f.string(.minimize), .live),
            .maximize => button.iconButton(f, .square, f.string(if (maximized) .restore else .maximize), .live),
            .close => button.iconButton(f, .close, f.string(.close), .live),
        };
        if (pressed) action = switch (which) {
            .minimize => .minimize,
            .maximize => .maximize,
            .close => .close,
        };
    }
    return action;
}
