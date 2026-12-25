//! A switch: on or off.

const theme = @import("theme.zig");
const Frame = @import("frame.zig").Frame;
const State = @import("frame.zig").State;

/// Whether `on` changed. `name` is what a screen reader says.
pub fn toggle(f: Frame, on: *bool, name: []const u8, state: State) bool {
    const it = f.control(.{ .width = .{ .px = theme.switch_width }, .height = .{ .px = theme.switch_height } }, state, true);
    defer f.c.end();
    if (it.clicked) {
        on.* = !on.*;
        f.c.changed = true;
    }
    f.c.addA11y(f.openIndex(), .switch_toggle, name, "", on.*, state != .disabled);
    const colors = f.colors;
    const style = f.current();
    style.radius = theme.switch_height / 2;
    style.corner_circular = true;
    const off = colors.track_off;
    style.background = if (on.*)
        f.tint(it, colors.accent, colors.accent_hover, colors.accent_down)
    else
        f.tint(it, off, over(off, colors.hover), over(off, colors.accent_tint));

    const knob = theme.switch_height - 2 * theme.knob_inset;
    const at = f.c.animate(it.id, 2, if (on.*) 1 else 0, theme.pace) * (theme.switch_width - knob - 2 * theme.knob_inset);
    _ = f.c.leaf(.{
        .absolute = true,
        .offset = .{ .x = theme.knob_inset + at, .y = theme.knob_inset },
        .width = .{ .px = knob },
        .height = .{ .px = knob },
        .radius = knob / 2,
        .corner_circular = true,
        .background = if (on.*) colors.knob_on else colors.knob,
    }, .none, null);
    if (it.ringed) f.ring(theme.switch_height / 2, theme.focus_gap);
    return it.clicked;
}

fn over(under: theme.Color, veil: theme.Color) theme.Color {
    return under.mix(.{ .r = veil.r, .g = veil.g, .b = veil.b }, veil.a);
}
