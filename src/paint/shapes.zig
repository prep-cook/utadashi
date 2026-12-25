//! Cairo colour and outline shapes shared by the glass and the bar.

const std = @import("std");
const c = @import("c");
const tokens = @import("tokens.zig");

pub fn setColor(cr: *c.cairo_t, color: tokens.Color) void {
    const rgb = tokens.channels(color.rgb);
    c.cairo_set_source_rgba(
        cr,
        rgb[0] / tokens.channel_max,
        rgb[1] / tokens.channel_max,
        rgb[2] / tokens.channel_max,
        color.alpha,
    );
}

/// Adds a rounded rectangle to the path.
pub fn roundedPath(cr: *c.cairo_t, x: f64, y: f64, width: f64, height: f64, radius: f64) void {
    const r = @max(@min(radius, width / 2, height / 2), 0);
    const right = x + width - r;
    const bottom = y + height - r;
    const quarter = std.math.pi / 2.0;
    c.cairo_new_sub_path(cr);
    c.cairo_arc(cr, right, y + r, r, -quarter, 0);
    c.cairo_arc(cr, right, bottom, r, 0, quarter);
    c.cairo_arc(cr, x + r, bottom, r, quarter, 2 * quarter);
    c.cairo_arc(cr, x + r, y + r, r, 2 * quarter, -quarter);
    c.cairo_close_path(cr);
}
