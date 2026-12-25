//! The control that shows a colour, and the picker that it opens.

const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const popup = @import("popup.zig");
const frame = @import("frame.zig");
const Field = @import("field.zig").Field;
const Change = @import("slider.zig").Change;
const Frame = frame.Frame;

const pad = theme.s3;
const inside = theme.control_column;
const knob = theme.slider_knob;
pub const picker_width = inside + 2 * pad;
pub const picker_height = theme.shades + theme.slider_knob + theme.control_height + 2 * (pad + pad);

pub const Options = struct { name: []const u8, state: frame.State = .live };

pub const ColorSelect = struct {
    open: bool = false,
    picker: Picker = .{},

    pub fn deinit(self: *ColorSelect) void {
        self.picker.hex.deinit();
    }

    /// `value` is 0xRRGGBB. It is `moving` while the pointer holds a scale of the picker.
    pub fn show(self: *ColorSelect, f: Frame, value: *u24, options: Options) Change {
        // What follows on the page keeps its identity when the popup comes and goes.
        _ = f.c.open(.{}, null);
        defer f.c.end();
        const it = opener(f, value.*, options);
        if (!self.open) {
            if (it.clicked or f.key(it) == .down) {
                f.takeKey();
                self.open = true;
                self.picker.set(value.*);
                self.picker.starting = true;
            }
            return .none;
        }
        const outside = popup.clickedOutside(f);
        const left = it.rect.x + it.rect.w + pad - picker_width;
        popup.open(f, .{ .box = it.rect, .left = left }, picker_width, picker_height);
        defer f.c.end();
        const escaped = f.c.input.key == .escape;
        const change = self.picker.show(f, value);
        if (outside or escaped or !self.picker.focused) {
            if (escaped) f.takeKey();
            self.open = false;
            // Tab has given the keyboard to another control, which keeps it.
            if (outside or escaped or f.c.focus == 0) f.c.focusId(it.id);
            f.c.changed = true;
        }
        return change;
    }
};

/// The control alone.
pub fn opener(f: Frame, value: u24, options: Options) frame.Look {
    const width = theme.control_column;
    const it = f.control(.{ .width = .{ .px = width }, .height = .{ .px = theme.control_height } }, options.state, true);
    defer f.c.end();
    const code = f.c.print("#{X:0>6}", .{value});
    f.c.addA11y(f.openIndex(), .menu_button, options.name, code, false, options.state != .disabled);
    f.face(it);
    {
        _ = f.c.open(.{ .direction = .row, .align_items = .center, .width = .fill, .height = .fill, .gap = theme.s2, .padding = .xy(theme.s2, 0) }, null);
        defer f.c.end();
        _ = f.c.open(.{ .width = .{ .px = theme.icon }, .height = .{ .px = theme.icon } }, null);
        f.surface(theme.s1, .hex(value), f.colors.swatch_edge, null);
        f.c.end();
        f.text(code, .{ .width = width - 2 * (theme.icon + 2 * theme.s2) });
        f.icon(.expand, f.colors.text_dim);
    }
    if (it.ringed) f.ring(theme.radius, theme.focus_gap);
    return it;
}

/// What an open popup holds: strength and brightness in the box, the hue below it, and the value.
pub const Picker = struct {
    hsv: theme.Hsv = .{},
    hex: Field = .{},
    /// The value that the box and the field were last brought to.
    shown: u24 = 0,
    /// One of its parts has the keyboard.
    focused: bool = false,
    /// The box takes the keyboard in the next frame.
    starting: bool = false,

    pub fn set(self: *Picker, value: u24) void {
        self.hsv = self.hsv.at(value);
        self.write(value);
    }

    fn write(self: *Picker, value: u24) void {
        self.shown = value;
        var buffer: [theme.hex_digits]u8 = undefined;
        self.hex.set(std.mem.print(&buffer, "{X:0>6}", .{value}) catch unreachable);
    }

    pub fn show(self: *Picker, f: Frame, value: *u24) Change {
        _ = f.c.open(.{ .padding = .all(pad), .gap = pad, .width = .fill, .height = .fill }, null);
        defer f.c.end();
        const before = value.*;
        // Another value from outside is taken over, but not into a field with a half typed one.
        if (before != self.shown) {
            const typing = self.hex.focused and theme.parse(self.hex.text()) != self.shown;
            self.hsv = self.hsv.at(before);
            if (typing) self.shown = before else self.write(before);
        }
        const before_hsv = self.hsv;
        const in_shades = self.shades(f);
        const in_hues = self.hues(f);
        if (!std.meta.eql(before_hsv, self.hsv)) {
            value.* = theme.rgb(self.hsv.color());
            self.write(value.*);
            f.c.changed = true;
        }
        const event = self.hex.show(f, .{ .icon = .hash, .name = f.string(.hex), .width = inside, .filter = hexDigit });
        // While the pointer holds a scale, neither keys nor what is typed change the value.
        const held = in_shades.pressed or in_hues.pressed;
        if (event.changed and !held) if (theme.parse(self.hex.text())) |typed| {
            value.* = typed;
            self.shown = typed;
            self.hsv = self.hsv.at(typed);
        };
        self.focused = in_shades.focused or in_hues.focused or self.hex.focused;
        return if (value.* == before) .none else if (held) .moving else .set;
    }

    fn shades(self: *Picker, f: Frame) frame.Look {
        if (self.starting) f.c.focusNext(false);
        self.starting = false;
        const it = f.control(.{ .width = .{ .px = inside }, .height = .{ .px = theme.shades } }, .live, true);
        defer f.c.end();
        const hsv = &self.hsv;
        f.c.adjustable(f.openIndex(), .{ .label = f.string(.shades), .value = f.c.print("{d:.0}%, {d:.0}%", .{ hsv.strength * theme.percent, hsv.brightness * theme.percent }) });
        if (it.pressed) {
            hsv.strength = part(f.c.input.mouse.x - it.rect.x, inside);
            hsv.brightness = 1 - part(f.c.input.mouse.y - it.rect.y, theme.shades);
        }
        if (f.key(it)) |key| {
            if (!it.pressed) switch (key) {
                .left => hsv.strength = @max(0, hsv.strength - theme.shade_step),
                .right => hsv.strength = @min(1, hsv.strength + theme.shade_step),
                .down => hsv.brightness = @max(0, hsv.brightness - theme.shade_step),
                .up => hsv.brightness = @min(1, hsv.brightness + theme.shade_step),
                else => {},
            };
            if (key != .escape) f.takeKey();
        }
        const pure = (theme.Hsv{ .hue = hsv.hue, .strength = 1, .brightness = 1 }).color();
        across(f, 0, inside, theme.shades, theme.radius_small, theme.white, pure);
        _ = f.c.leaf(.{ .absolute = true, .width = .fill, .height = .fill, .radius = theme.radius_small, .corner_circular = true, .background = theme.black.alpha(0), .gradient = theme.black }, .none, null);
        handle(f, hsv.strength * (inside - knob), (1 - hsv.brightness) * (theme.shades - knob), hsv.color());
        if (it.ringed) f.ring(theme.radius_small, theme.focus_gap);
        return it;
    }

    fn hues(self: *Picker, f: Frame) frame.Look {
        const it = f.control(.{ .width = .{ .px = inside }, .height = .{ .px = knob } }, .live, true);
        defer f.c.end();
        const hue = &self.hsv.hue;
        f.c.adjustable(f.openIndex(), .{ .label = f.string(.hue), .value = f.c.print("{d:.0}%", .{hue.* * theme.percent}) });
        if (it.pressed) hue.* = part(f.c.input.mouse.x - it.rect.x, inside);
        if (f.key(it)) |key| {
            if (!it.pressed) switch (key) {
                .left, .down => hue.* = @max(0, hue.* - theme.hue_step),
                .right, .up => hue.* = @min(1, hue.* + theme.hue_step),
                else => {},
            };
            if (key != .escape) f.takeKey();
        }
        rainbow(f);
        handle(f, hue.* * (inside - knob), 0, (theme.Hsv{ .hue = hue.*, .strength = 1, .brightness = 1 }).color());
        if (it.ringed) f.ring(knob / 2, theme.focus_gap);
        return it;
    }
};

/// Where a pointer is along `length`, from 0 to 1: the middle of the knob goes there.
fn part(at: f32, length: f32) f32 {
    return std.math.clamp((at - knob / 2) / (length - knob), 0, 1);
}

/// The bar of all hues, in the middle of the open box. Its pieces are cut at whole pixels, so no seam shows.
fn rainbow(f: Frame) void {
    _ = f.c.open(.{ .absolute = true, .offset = .{ .y = (knob - theme.s2) / 2 }, .width = .{ .px = inside }, .height = .{ .px = theme.s2 }, .radius = theme.s2 / 2, .corner_circular = true, .clip = true }, null);
    defer f.c.end();
    const count = theme.hues.len - 1;
    var from: f32 = 0;
    for (theme.hues[0..count], theme.hues[1..], 1..) |left, right, i| {
        const to = @round(@as(f32, @floatFromInt(i)) * inside / count);
        across(f, from, to - from, theme.s2, 0, left, right);
        from = to;
    }
}

/// A gradient from left to right. nanoui's runs from top to bottom, so a turned box carries it.
fn across(f: Frame, x: f32, width: f32, height: f32, radius: f32, left: ui.Color, right: ui.Color) void {
    _ = f.c.leaf(.{
        .absolute = true,
        .offset = .{ .x = x + (width - height) / 2, .y = (height - width) / 2 },
        .width = .{ .px = height },
        .height = .{ .px = width },
        .rotation = -std.math.pi / 2.0,
        .radius = radius,
        .corner_circular = true,
        .background = left,
        .gradient = right,
    }, .none, null);
}

/// The ring on a scale, filled with the colour it stands on.
fn handle(f: Frame, x: f32, y: f32, color: ui.Color) void {
    const edge = theme.hairline;
    _ = f.c.leaf(.{ .absolute = true, .offset = .{ .x = x - edge, .y = y - edge }, .width = .{ .px = knob + 2 * edge }, .height = .{ .px = knob + 2 * edge }, .radius = knob / 2 + edge, .corner_circular = true, .background = f.colors.popup_shadow }, .none, null);
    _ = f.c.leaf(.{ .absolute = true, .offset = .{ .x = x, .y = y }, .width = .{ .px = knob }, .height = .{ .px = knob }, .radius = knob / 2, .corner_circular = true, .background = color, .border = f.colors.knob, .border_width = theme.focus_width }, .none, null);
}

/// What the field keeps of what is typed or pasted.
fn hexDigit(c: u21) ?u21 {
    return switch (c) {
        '0'...'9', 'A'...'F' => c,
        'a'...'f' => c - 'a' + 'A',
        else => null,
    };
}
