//! A slider with its value at the right end.

const std = @import("std");
const theme = @import("theme.zig");
const Frame = @import("frame.zig").Frame;
const State = @import("frame.zig").State;

pub const Options = struct { name: []const u8, min: i32, max: i32, unit: []const u8 = "", state: State = .live };

/// `moving` while the pointer drags it, `set` when a key moved it. A control does not tell of
/// the end of a drag, which it may not live to see: that is for who keeps the value.
pub const Change = enum { none, moving, set };

const width = theme.control_column - theme.value_column - theme.s3;

pub fn slider(f: Frame, value: *i32, options: Options) Change {
    _ = f.c.open(.{ .direction = .row, .align_items = .center, .gap = theme.s3, .opacity = if (options.state == .disabled) theme.disabled else 1, .group = options.state == .disabled }, null);
    defer f.c.end();
    var change: Change = .none;
    var shown: []const u8 = "";
    {
        const index = f.c.open(.{ .width = .{ .px = width }, .height = .{ .px = theme.control_height }, .control = true }, null);
        defer f.c.end();
        const it = f.look(index, options.state, true);
        const live = options.state == .live;
        const before = value.*;
        var step: ?i32 = null;
        if (f.key(it)) |key| if (stepped(before, options, key)) |next| {
            step = next;
            f.takeKey();
        };
        if (f.c.input.a11y_step) |asked| if (live and asked.id == it.id) {
            step = std.math.clamp(before + asked.dir, options.min, options.max);
        };
        // While the pointer holds the knob, neither keys nor a screen reader move it.
        const dragged = live and it.pressed;
        value.* = if (dragged) valueAt(f.c.input.mouse.x - it.rect.x, options) else step orelse before;
        if (value.* != before) {
            change = if (dragged) .moving else .set;
            f.c.changed = true;
        }
        shown = f.c.print("{d}{s}", .{ value.*, options.unit });
        f.c.adjustable(index, .{ .label = options.name, .value = shown, .enabled = options.state != .disabled });
        draw(f, it, place(value.*, options));
    }
    f.text(shown, .{ .width = theme.value_column, .alignment = .end });
    return change;
}

fn draw(f: Frame, it: @import("frame.zig").Look, at: f32) void {
    const middle = (theme.control_height - theme.track) / 2;
    _ = f.c.leaf(.{ .absolute = true, .offset = .{ .y = middle }, .width = .{ .px = width }, .height = .{ .px = theme.track }, .radius = theme.track / 2, .corner_circular = true, .background = f.colors.track_off }, .none, null);
    _ = f.c.leaf(.{ .absolute = true, .offset = .{ .y = middle }, .width = .{ .px = at + theme.slider_knob / 2 }, .height = .{ .px = theme.track }, .radius = theme.track / 2, .corner_circular = true, .background = f.tint(it, f.colors.accent, f.colors.accent_hover, f.colors.accent_down) }, .none, null);
    _ = f.c.open(.{
        .absolute = true,
        .offset = .{ .x = at, .y = (theme.control_height - theme.slider_knob) / 2 },
        .width = .{ .px = theme.slider_knob },
        .height = .{ .px = theme.slider_knob },
    }, null);
    defer f.c.end();
    const radius = theme.slider_knob / 2;
    var shadow = f.raised();
    shadow.color = f.colors.popup_shadow;
    f.surface(radius, f.colors.knob, f.colors.knob_edge, shadow);
    if (it.hovered or it.pressed) _ = f.c.leaf(.{ .width = .fill, .height = .fill, .radius = radius, .corner_circular = true, .background = if (it.pressed) f.colors.knob_down else f.colors.knob_hover }, .none, null);
    if (it.ringed) f.ring(radius, theme.focus_gap);
}

const room = width - theme.slider_knob;

/// Where the left edge of the knob is for `value`.
fn place(value: i32, options: Options) f32 {
    return @as(f32, @floatFromInt(value - options.min)) / @as(f32, @floatFromInt(options.max - options.min)) * room;
}

/// The nearest value to a pointer `x` from the left end: the knob's middle goes there.
fn valueAt(x: f32, options: Options) i32 {
    const part = std.math.clamp((x - theme.slider_knob / 2) / room, 0, 1);
    return options.min + @as(i32, @intFromFloat(@round(part * @as(f32, @floatFromInt(options.max - options.min)))));
}

fn stepped(value: i32, options: Options, key: @import("frame.zig").Key) ?i32 {
    return std.math.clamp(switch (key) {
        .left, .down => value - 1,
        .right, .up => value + 1,
        .home => options.min,
        .end => options.max,
        else => return null,
    }, options.min, options.max);
}

test "the pointer gives the value whose knob is under it" {
    const options: Options = .{ .name = "", .min = 16, .max = 96 };
    for ([_]i32{ 16, 17, 40, 95, 96 }) |value| {
        try std.testing.expectEqual(value, valueAt(place(value, options) + theme.slider_knob / 2, options));
    }
    try std.testing.expectEqual(16, valueAt(-100, options));
    try std.testing.expectEqual(96, valueAt(1000, options));
}
