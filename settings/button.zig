//! Buttons: with a text, and with only an icon.

const theme = @import("theme.zig");
const icons = @import("icons.zig");
const Frame = @import("frame.zig").Frame;
const State = @import("frame.zig").State;

pub const Options = struct {
    icon: ?icons.Name = null,
    primary: bool = false,
    state: State = .live,
    /// What a screen reader says, where that is not the label.
    name: ?[]const u8 = null,
};

/// How wide the button with `label` is.
pub fn width(f: Frame, label: []const u8, options: Options) f32 {
    const left: f32 = if (options.icon == null) theme.s4 else theme.s3 + theme.icon + theme.s2;
    return left + f.textWidth(label, .{ .medium = options.primary }) + theme.s4;
}

/// Whether it was pressed.
pub fn button(f: Frame, label: []const u8, options: Options) bool {
    const it = f.control(.{ .width = .{ .px = width(f, label, options) }, .height = .{ .px = theme.control_height } }, options.state, true);
    defer f.c.end();
    f.c.addA11y(f.openIndex(), .button, options.name orelse label, "", false, options.state != .disabled);
    if (options.primary) {
        const style = f.current();
        style.radius = theme.radius;
        style.corner_circular = true;
        style.background = f.tint(it, f.colors.accent, f.colors.accent_hover, f.colors.accent_down);
    } else f.face(it);
    {
        _ = f.c.open(.{ .direction = .row, .align_items = .center, .gap = theme.s2, .width = .fill, .height = .fill, .padding = .{ .left = if (options.icon == null) theme.s4 else theme.s3 } }, null);
        defer f.c.end();
        const ink = if (options.primary) f.colors.accent_ink else f.colors.text;
        if (options.icon) |name| f.icon(name, if (options.primary) ink else f.colors.text_dim);
        f.text(label, .{ .color = ink, .medium = options.primary });
    }
    if (it.ringed) f.ring(theme.radius, theme.focus_gap);
    return it.clicked;
}

/// `name` is what a screen reader says. Whether it was pressed.
pub fn iconButton(f: Frame, icon: icons.Name, name: []const u8, state: State) bool {
    return square(f, icon, name, state, true);
}

/// The button inside a text field. Tab passes it: the keyboard clears a field without it.
pub fn clearer(f: Frame, name: []const u8) bool {
    return square(f, .close, name, .live, false);
}

fn square(f: Frame, icon: icons.Name, name: []const u8, state: State, focusable: bool) bool {
    const size = theme.small_control;
    const it = f.control(.{ .direction = .row, .align_items = .center, .justify = .center, .width = .{ .px = size }, .height = .{ .px = size }, .radius = theme.radius_small, .corner_circular = true }, state, focusable);
    defer f.c.end();
    f.c.addA11y(f.openIndex(), .button, name, "", false, state != .disabled);
    f.current().background = f.tint(it, f.colors.control_hover.alpha(0), f.colors.control_hover, f.colors.control_down);
    f.icon(icon, if (it.hovered or it.pressed) f.colors.text else f.colors.text_dim);
    if (it.ringed) f.ring(theme.radius_small, theme.focus_gap);
    return it.clicked;
}
