//! The control bar: where its buttons are, and how it is drawn.

const std = @import("std");
const c = @import("c");
const types = @import("types");
const tokens = @import("tokens.zig");
const icons = @import("icons.zig");
const shapes = @import("shapes.zig");
const glass = @import("glass.zig");

pub const Button = types.Button;

/// Logical pixels from the top left of the panel's surface.
pub const Rect = struct {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
};

/// Null for a button that is not on screen.
pub const Buttons = std.EnumArray(Button, ?Rect);

/// A rounded rectangle of the surface.
pub const Shape = struct {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    radius: f64,
};

const Group = enum { song, size, timing, program };

/// Buttons of different groups have a divider between them.
fn group(button: Button) Group {
    return switch (button) {
        .search, .lock => .song,
        .smaller, .larger => .size,
        .earlier, .later => .timing,
        .settings, .more, .quit => .program,
    };
}

/// From the open bar's left edge: the buttons, and a divider with its margins for each group before.
fn offset(which: Button) f64 {
    const step = tokens.button + tokens.button_gap;
    const divider = 2 * tokens.divider_margin + tokens.divider_width + tokens.button_gap;
    return tokens.bar_padding + @as(f64, @floatFromInt(@backingInt(which))) * step + @as(f64, @floatFromInt(@backingInt(group(which)))) * divider;
}

/// Logical width of the open bar, or of the lone lock.
pub fn width(panel: types.Panel) f64 {
    return if (panel.locked) tokens.button else offset(.quit) + tokens.button + tokens.bar_padding;
}

fn place(strip: Rect, panel: types.Panel, which: Button) Rect {
    return .{
        // The lone lock of a locked panel has the strip to itself.
        .x = if (panel.locked) strip.x else strip.x + offset(which),
        .y = strip.y + tokens.bar_padding,
        .width = tokens.button,
        .height = tokens.button,
    };
}

/// Buttons to hit test in the bar's place on the surface: none until the panel is
/// hovered, and only the lock on a locked one.
pub fn buttons(strip: Rect, panel: types.Panel) Buttons {
    var result: Buttons = .initFill(null);
    if (!panel.hovered) return result;
    for (std.enums.values(Button)) |which| {
        if (!panel.locked or which == .lock) result.set(which, place(strip, panel, which));
    }
    return result;
}

/// How much of the bar, or of the lone lock, shows.
fn shown(panel: types.Panel) f64 {
    return panel.bar orelse @as(f32, if (panel.hovered) 1 else 0);
}

/// The glass of the bar, or of the lone lock, showing or not.
pub fn area(strip: Rect, panel: types.Panel) ?Shape {
    if (panel.locked) {
        const lock = place(strip, panel, .lock);
        return .{ .x = lock.x, .y = lock.y, .width = lock.width, .height = lock.height, .radius = tokens.button_radius };
    }
    return .{ .x = strip.x, .y = strip.y, .width = strip.width, .height = strip.height, .radius = tokens.bar_radius };
}

/// The glass of the bar, or of the lone lock, while it shows.
pub fn shape(strip: Rect, panel: types.Panel) ?Shape {
    return if (shown(panel) > 0) area(strip, panel) else null;
}

/// `cr` is in logical pixels and `scale` buffer pixels each. `pane` keeps the bar's glass
/// between frames.
pub fn draw(cr: *c.cairo_t, scale: f64, strip: Rect, panel: types.Panel, pane: *?glass.Pane) void {
    const outline = shape(strip, panel) orelse return;
    const palette: tokens.Palette = .of(panel.style, panel.blurred);
    const alpha = shown(panel);
    drawGlass(cr, scale, outline, palette, alpha, pane);
    if (!panel.locked) drawDividers(cr, scale, strip, faded(palette.divider, alpha));
    // A bar that is fading out still draws the buttons it can no longer be pointed at.
    var hovered = panel;
    hovered.hovered = true;
    const rects = buttons(strip, hovered);
    for (std.enums.values(Button)) |which| {
        const rect = rects.get(which) orelse continue;
        iconButton(cr, rect, which, panel, palette, alpha);
    }
}

fn faded(color: tokens.Color, alpha: f64) tokens.Color {
    return .{ .rgb = color.rgb, .alpha = color.alpha * alpha };
}

fn drawGlass(cr: *c.cairo_t, scale: f64, outline: Shape, palette: tokens.Palette, alpha: f64, cache: *?glass.Pane) void {
    const x: i32 = @round(outline.x * scale);
    const y: i32 = @round(outline.y * scale);
    const spec: glass.Spec = .{
        .width = @intCast(@as(i32, @round((outline.x + outline.width) * scale)) - x),
        .height = @intCast(@as(i32, @round((outline.y + outline.height) * scale)) - y),
        .radius = outline.radius * scale,
        .scale = scale,
        .fill = palette.bar,
        .finish = palette.finish,
    };
    if (cache.*) |pane| {
        if (!std.meta.eql(pane.spec, spec)) {
            pane.deinit();
            cache.* = null;
        }
    }
    if (cache.* == null) cache.* = .render(spec);
    const pane = cache.*.?;
    const surface = pane.cairoSurface();
    defer c.cairo_surface_destroy(surface);
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_identity_matrix(cr);
    c.cairo_set_source_surface(cr, surface, @floatFromInt(x - @as(i32, @intCast(pane.left))), @floatFromInt(y - @as(i32, @intCast(pane.top))));
    c.cairo_paint_with_alpha(cr, alpha);
}

fn drawDividers(cr: *c.cairo_t, scale: f64, strip: Rect, color: tokens.Color) void {
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    c.cairo_identity_matrix(cr);
    shapes.setColor(cr, color);
    const y = strip.y + (tokens.bar_height - tokens.divider_height) / 2;
    for ([_]Button{ .smaller, .earlier, .settings }) |first| {
        const x = strip.x + offset(first) - tokens.button_gap - tokens.divider_margin - tokens.divider_width;
        // Whole buffer pixels keep a thin line sharp at any scale.
        c.cairo_rectangle(cr, @round(x * scale), @round(y * scale), @max(@floor(tokens.divider_width * scale), 1), @round(tokens.divider_height * scale));
    }
    c.cairo_fill(cr);
}

fn glyph(which: Button, locked: bool) icons.Glyph {
    return switch (which) {
        .search => icons.search,
        .lock => if (locked) icons.lock_closed else icons.lock_open,
        .smaller => icons.smaller,
        .larger => icons.larger,
        .earlier => icons.earlier,
        .later => icons.later,
        .settings => icons.settings,
        .more => icons.more,
        .quit => icons.quit,
    };
}

fn iconButton(cr: *c.cairo_t, rect: Rect, which: Button, panel: types.Panel, palette: tokens.Palette, alpha: f64) void {
    const pointed: ?types.Pointed = if (panel.pointed) |p| (if (p.button == which) p else null) else null;
    if (pointed) |p| {
        shapes.setColor(cr, faded(if (p.pressed) palette.pressed else palette.hover, alpha));
        shapes.roundedPath(cr, rect.x, rect.y, rect.width, rect.height, tokens.button_radius);
        c.cairo_fill(cr);
    }
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    const margin = @as(f64, tokens.button - tokens.icon) / 2;
    c.cairo_translate(cr, rect.x + margin, rect.y + margin);
    const unit = @as(f64, tokens.icon) / tokens.icon_grid;
    c.cairo_scale(cr, unit, unit);
    for (glyph(which, panel.locked)) |stroke| trace(cr, stroke);
    shapes.setColor(cr, faded(if (pointed != null) palette.icon_active else palette.icon, alpha));
    c.cairo_set_line_width(cr, tokens.icon_stroke);
    c.cairo_set_line_cap(cr, c.CAIRO_LINE_CAP_ROUND);
    c.cairo_set_line_join(cr, c.CAIRO_LINE_JOIN_ROUND);
    c.cairo_stroke(cr);
}

fn trace(cr: *c.cairo_t, stroke: icons.Stroke) void {
    c.cairo_new_sub_path(cr);
    switch (stroke) {
        .path => |points| {
            c.cairo_move_to(cr, points[0].x, points[0].y);
            for (points[1..]) |point| c.cairo_line_to(cr, point.x, point.y);
        },
        .circle => |circle| c.cairo_arc(cr, circle.centre.x, circle.centre.y, circle.radius, 0, 2 * std.math.pi),
        .box => |box| shapes.roundedPath(cr, box.x, box.y, box.width, box.height, box.radius),
        .arch => |arch| {
            c.cairo_move_to(cr, arch.from.x, arch.from.y);
            c.cairo_arc(cr, arch.centre.x, arch.centre.y, arch.radius, std.math.pi, arch.end);
            if (arch.to) |to| c.cairo_line_to(cr, to.x, to.y);
        },
    }
}

const hovered_panel: types.Panel = .{ .content = .{ .status = .{ .text = "" } }, .hovered = true };

/// The place of the bar of `panel`, the margins of a surface from its corner.
fn stripOf(panel: types.Panel) Rect {
    return .{ .x = tokens.margin_x, .y = tokens.margin_top, .width = width(panel), .height = tokens.bar_height };
}

test "an open bar gives its buttons in order, its four groups as far apart as each other" {
    const rects = buttons(stripOf(hovered_panel), hovered_panel);
    const order = [_]Button{ .search, .lock, .smaller, .larger, .earlier, .later, .settings, .more, .quit };
    // 30 px buttons, 2 px apart inside a group and 15 px across a divider.
    const gaps = [_]f64{ 2, 15, 2, 15, 2, 15, 2, 2 };
    for (order[0 .. order.len - 1], order[1..], gaps) |left, right, gap| {
        try std.testing.expectEqual(gap, rects.get(right).?.x - rects.get(left).?.x - 30);
    }
    // As far from the end of the bar as the first from its beginning.
    try std.testing.expectEqual(tokens.margin_x + 4, rects.get(.search).?.x);
    const last = rects.get(.quit).?;
    try std.testing.expectEqual(tokens.margin_x + width(hovered_panel) - 4, last.x + last.width);
}

test "only the lock is there when locked and hovered, with the place to itself" {
    var locked = hovered_panel;
    locked.locked = true;
    const rects = buttons(stripOf(locked), locked);
    for (std.enums.values(Button)) |which| {
        if (which != .lock) try std.testing.expectEqual(null, rects.get(which));
    }
    const lock = rects.get(.lock).?;
    try std.testing.expectEqual(40, lock.x);
    try std.testing.expectEqual(30, width(locked));
    try std.testing.expectEqual(30, shape(stripOf(locked), locked).?.width);
    locked.hovered = false;
    try std.testing.expectEqual(null, buttons(stripOf(locked), locked).get(.lock));
    try std.testing.expectEqual(null, shape(stripOf(locked), locked));
    // Hidden, it still has a place for the pointer to find.
    try std.testing.expectEqual(lock.x, area(stripOf(locked), locked).?.x);
}

test "no buttons and no glass until the pointer is on the panel" {
    var away = hovered_panel;
    away.hovered = false;
    for (buttons(stripOf(away), away).values) |rect| try std.testing.expectEqual(null, rect);
    try std.testing.expectEqual(null, shape(stripOf(away), away));
}
