//! Every colour, length and type size of the settings and search windows.
//! Lengths are logical pixels.

const std = @import("std");
const ui = @import("nanoui").ui;
const Language = @import("text").Language;

pub const Color = ui.Color;

pub const Palette = struct {
    // Surfaces
    window: Color,
    /// Below the results of a search.
    side: Color,
    title_bar: Color,
    group: Color,
    popup: Color,
    // Controls
    control: Color,
    control_hover: Color,
    control_down: Color,
    control_edge: Color,
    field: Color,
    trough: Color,
    thumb: Color,
    track_off: Color,
    knob: Color,
    /// The knob of a switch that is on.
    knob_on: Color,
    knob_edge: Color,
    knob_hover: Color,
    knob_down: Color,
    row_hover: Color,
    hover: Color,
    line: Color,
    shadow: Color,
    popup_shadow: Color,
    swatch_edge: Color,
    // Text
    text: Color,
    text_dim: Color,
    // Accent
    accent: Color,
    accent_hover: Color,
    accent_down: Color,
    accent_tint: Color,
    accent_edge: Color,
    accent_ink: Color,
};

pub const dark: Palette = .{
    .window = .hex(0x1c1c1e),
    .side = .hex(0x161618),
    .title_bar = .hex(0x232326),
    .group = .hex(0x28282b),
    .popup = .hex(0x2c2c30),
    .control = .hex(0x38383c),
    .control_hover = .hex(0x424247),
    .control_down = .hex(0x303034),
    .control_edge = argb(0x17ffffff),
    .field = .hex(0x121214),
    .trough = .hex(0x121214),
    .thumb = .hex(0x414146),
    .track_off = .hex(0x75757d),
    .knob = .hex(0xffffff),
    .knob_on = .hex(0x1b1b1d),
    .knob_edge = .hex(0xffffff),
    .knob_hover = argb(0x12000000),
    .knob_down = argb(0x24000000),
    .row_hover = argb(0x0affffff),
    .hover = argb(0x14ffffff),
    .line = argb(0x14ffffff),
    .shadow = argb(0x59000000),
    .popup_shadow = argb(0x8c000000),
    .swatch_edge = argb(0x40ffffff),
    .text = .hex(0xf2f2f3),
    .text_dim = .hex(0xadadb3),
    .accent = .hex(0xf2f2f3),
    .accent_hover = .hex(0xffffff),
    .accent_down = .hex(0xd4d4d8),
    .accent_tint = argb(0x26ffffff),
    .accent_edge = argb(0x4dffffff),
    .accent_ink = .hex(0x1b1b1d),
};

pub const light: Palette = .{
    .window = .hex(0xffffff),
    .side = .hex(0xf5f5f6),
    .title_bar = .hex(0xf0f0f1),
    .group = .hex(0xf5f5f6),
    .popup = .hex(0xffffff),
    .control = .hex(0xffffff),
    .control_hover = .hex(0xf5f5f6),
    .control_down = .hex(0xe9e9eb),
    .control_edge = argb(0x24000000),
    .field = .hex(0xffffff),
    .trough = .hex(0xe6e6e9),
    .thumb = .hex(0xffffff),
    .track_off = .hex(0x8a8a92),
    .knob = .hex(0xffffff),
    .knob_on = .hex(0xffffff),
    .knob_edge = argb(0x24000000),
    .knob_hover = argb(0x12000000),
    .knob_down = argb(0x24000000),
    .row_hover = argb(0x08000000),
    .hover = argb(0x0c000000),
    .line = argb(0x17000000),
    .shadow = argb(0x24000000),
    .popup_shadow = argb(0x33000000),
    .swatch_edge = argb(0x26000000),
    .text = .hex(0x1b1b1d),
    .text_dim = .hex(0x5f5f66),
    .accent = .hex(0x1b1b1d),
    .accent_hover = .hex(0x343437),
    .accent_down = .hex(0x000000),
    .accent_tint = argb(0x17000000),
    .accent_edge = argb(0x40000000),
    .accent_ink = .hex(0xffffff),
};

/// The colour picker's scales: white to black, and the way round the hues.
pub const white: Color = .hex(0xffffff);
pub const black: Color = .hex(0x000000);
pub const hues = [_]Color{ .hex(0xff0000), .hex(0xffff00), .hex(0x00ff00), .hex(0x00ffff), .hex(0x0000ff), .hex(0xff00ff), .hex(0xff0000) };
/// A colour in hexadecimal, without its "#".
pub const hex_digits = 6;
/// The base of the numbers that people and Plasma write.
pub const decimal = 10;
/// A whole, as a person reads it.
pub const percent = 100;
/// What an arrow key moves in the picker, of the whole scale.
pub const shade_step = 0.01;
pub const hue_step = 1.0 / 180.0;

// Spacing
pub const s1 = 4;
pub const s2 = 8;
pub const s3 = 12;
pub const s4 = 16;
pub const s5 = 24;
pub const s6 = 32;

// The window
pub const window_width = 760;
pub const window_height = 608;
/// The band of the switch between the pages.
pub const page_switch = control_height + 2 * s3;
/// The pages are as high as the highest, so that the preview never changes its size with them.
pub const page_height = 4 * row + 3 * hairline + s2 + body.line + 2 * s5;
/// Boxes stand this far from the edge of the window, so that the text inside them is on its margin.
pub const box_margin = s6 - s3;

// Shadows. The sample's are 3 and 28 wide, from Qt; these measure the same in nanoui.
pub const shadow_blur = 3;
pub const shadow_drop = 1;
pub const shadow_spread = -0.75;
pub const popup_blur = 25;
pub const popup_drop = 8;
pub const popup_spread = -2;

// Sizes
pub const title_bar_height = 36;
pub const control_height = 32;
pub const small_control = 28;
pub const row = 48;
pub const control_column = 184;
/// One page on the switch between them.
pub const page_cell = 120;
pub const value_column = 40;
/// The field of the song on the search line.
pub const song_field = 336;
pub const icon = 16;
pub const icon_large = 32;
pub const icon_cover = 24;
/// nanoui draws an icon 1.2 times as large as it is asked for, and rounds the pixels up.
pub const icon_scale = 0.8333;
pub const switch_width = 38;
pub const switch_height = 22;
pub const knob_inset = 2;
pub const slider_knob = 18;
pub const track = 4;
pub const hairline = 1;
pub const focus_width = 2;
pub const focus_gap = 2;
pub const caret = 1;
/// What nanoui puts above and below the line of a field without a box.
pub const bare_field = 2;
/// The strokes of an icon, on its grid of 24.
pub const icon_stroke = 1.875;
pub const icon_stroke_large = 0.9375;
pub const icon_stroke_cover = 1.25;
/// Turns of the busy icon in a second, in radians.
pub const busy_spin = 2.0 * std.math.pi;

// The search results
pub const source_column = 112;
pub const timing_column = 68;
pub const length_column = 68;
pub const difference_column = 68;
pub const result_rows = 4;
pub const result_height = body.line + small.line + 2 * s2;

// The search window
pub const cover = 56;
/// The longest side of a cover that is kept, in pixels, and the largest file that is one.
pub const cover_side = 512;
pub const cover_bytes = 5 << 20;
/// The first lines of the lyrics, in two columns.
pub const lines_down = 3;
pub const line_time_column = 48;
/// The part with these lines and the buttons.
pub const lower_height = 2 * s4 + small.line + s2 + lines_down * body.line + (lines_down - 1) * s1 + control_height + s5;
/// The first row of the results stands this far from the top of the window.
pub const results_top = title_bar_height + s5 + cover + s4 + control_height + s4 + small.line + s2;
/// Milliseconds in a second, and seconds in a minute.
pub const second = 1000;
pub const minute = 60;

// Popups
pub const shades = 112;
pub const font_list = 240;
pub const font_rows = 4;

// The preview. Pixels are blue, green, red and opacity, a byte each.
pub const pixel_bytes = 4;
pub const channel_max = 255;
/// The card at the largest size stays this far from its edges.
pub const preview_margin = box_margin;
/// Wider than any card at the largest type size.
pub const preview_room = 4096;
/// The most pixels it is drawn with, across or down.
pub const preview_side = 4096;
pub const preview_atlas = 2 * preview_side;
/// How much of the line has been sung.
pub const preview_sung = 0.5;
/// The longest side of a wallpaper that is kept, in pixels.
pub const wallpaper_side = 2560;
/// Which part of a wallpaper that is higher than the preview is seen, from its top to its end.
pub const wallpaper_focus = 0.561;
/// A larger file is no wallpaper.
pub const wallpaper_bytes = 64 << 20;

/// KWin's blur (6.8, src/plugins/blur/blur.cpp) for each strength from 1 to 15: how many
/// times it halves the picture, and how far apart it samples.
pub const blurs = [_]struct { usize, f32 }{
    .{ 1, 1.5 },            .{ 1, 2 },   .{ 2, 2.5 },            .{ 2, 3 },              .{ 3, 2.6 },
    .{ 3, 3.2 },            .{ 3, 3.8 }, .{ 3, 4.4 },            .{ 3, 5 },              .{ 4, 3 + 5.0 / 6.0 },
    .{ 4, 3 + 10.0 / 6.0 }, .{ 4, 5.5 }, .{ 4, 3 + 20.0 / 6.0 }, .{ 4, 3 + 25.0 / 6.0 }, .{ 4, 8 },
};
/// What KWin uses until a person chooses.
pub const blur_default = blurs.len;
/// How much stronger it makes the colours, and the share of each in the brightness.
pub const blur_saturation = 1.5;
pub const luminance = [3]f32{ 0.0722, 0.7152, 0.2126 };
/// The weights of its two filters: of the middle when it halves, and of all together.
pub const blur_middle = 4;
pub const blur_down = 8;
pub const blur_up = 12;

/// Milliseconds that the program is given to tell its state.
pub const patience = 10_000;
/// Milliseconds after which a window that is made is surely drawn.
pub const opened = 3_000;
/// Milliseconds between two tries to send what the socket did not take.
pub const resend = 20;
/// How many such tries it gets when the window has been closed.
pub const farewell = 25;

// The catalogue: its columns, and the values it shows
pub const catalogue_names = 96;
pub const catalogue_cell = control_column + s5;
pub const catalogue_half = control_column - s6;
pub const catalogue_messages = [5]f32{ 112, 224, 208, 176, 224 };
pub const catalogue_size = 40;
pub const catalogue_sizes = [2]i32{ 16, 96 };
pub const catalogue_opacity = 70;
pub const catalogue_color = 0x7dc4e4;

// Corners
pub const radius_small = 6;
pub const radius = 8;
pub const radius_large = 12;

/// How fast a colour or a knob goes to its new state, about 0.1 s in all.
pub const pace = 30;
/// A disabled control fades as a whole.
pub const disabled = 0.4;

/// A type size fixes its line box and the baseline inside it, so every font and script sits alike.
pub const Type = struct { size: f32, line: f32, base: f32 };
pub const body: Type = .{ .size = 14, .line = 20, .base = 15 };
pub const title: Type = .{ .size = 20, .line = 28, .base = 21 };
pub const small: Type = .{ .size = 12, .line = 16, .base = 12 };

/// The font of English, and our own name for its faces of the normal width: see `installed.zig`.
pub const latin_family = "Noto Sans";
pub const latin = "utadashi Latin";
/// The weights of the interface, as CSS has them.
pub const weights = [_]u16{ 400, 500 };
/// A larger file is no font for English.
pub const font_bytes = 16 << 20;

/// The interface fonts, first choice first. The Han forms are those of the language.
pub fn fonts(language: Language) []const u8 {
    return switch (language) {
        .en => latin ++ ", " ++ latin_family ++ ", Noto Sans CJK TC",
        .zh_tw => "Noto Sans CJK TC",
        .zh_cn => "Noto Sans CJK SC",
    };
}

/// nanoui forgets the width of a face when the normal width, 100, is asked for, and may take
/// a condensed one. The nearest to this is the normal one.
pub const font_stretch = 101;

/// The fonts of text fields, which cannot ask for a width: only a family without condensed faces will do.
pub fn fieldFonts(language: Language) []const u8 {
    return fonts(if (language == .en) .zh_tw else language);
}

fn argb(value: u32) Color {
    const opacity: f32 = @floatFromInt(value >> 24);
    return Color.hex(@truncate(value)).alpha(opacity / 255);
}

/// 0xRRGGBB of an opaque colour.
pub fn rgb(color: Color) u24 {
    var value: u24 = 0;
    for ([_]f32{ color.r, color.g, color.b }) |channel| {
        value = value << 8 | @as(u24, @intFromFloat(@round(std.math.clamp(channel, 0, 1) * 255)));
    }
    return value;
}

/// The colour that a person typed, when it is whole.
pub fn parse(text: []const u8) ?u24 {
    if (text.len != hex_digits) return null;
    return std.fmt.parseInt(u24, text, 16) catch null;
}

/// Hue, strength and brightness, each from 0 to 1.
pub const Hsv = struct {
    hue: f32 = 0,
    strength: f32 = 0,
    brightness: f32 = 0,

    pub fn color(self: Hsv) Color {
        const place = self.hue * (hues.len - 1);
        const from: usize = @min(@as(usize, @intFromFloat(place)), hues.len - 2);
        const pure = hues[from].mix(hues[from + 1], place - @as(f32, @floatFromInt(from)));
        const tinted = white.mix(pure, self.strength);
        return black.mix(tinted, self.brightness);
    }

    /// Grey has no hue of its own and black no strength either: those keep what `self` had.
    pub fn at(self: Hsv, value: u24) Hsv {
        const c: Color = .hex(value);
        const high = @max(c.r, c.g, c.b);
        const spread = high - @min(c.r, c.g, c.b);
        var next: Hsv = .{ .hue = self.hue, .strength = self.strength, .brightness = high };
        if (high > 0) next.strength = spread / high;
        if (spread == 0) return next;
        const sixth = if (high == c.r) (c.g - c.b) / spread else if (high == c.g) 2 + (c.b - c.r) / spread else 4 + (c.r - c.g) / spread;
        next.hue = @mod(sixth, 6) / 6;
        return next;
    }
};

test "a colour comes back from hue, strength and brightness" {
    for ([_]u24{ 0x7dc4e4, 0x1c1c1e, 0xff0000, 0xa4a4aa, 0x00ff80, 0xffffff, 0 }) |value| {
        try std.testing.expectEqual(value, rgb((Hsv{}).at(value).color()));
    }
}

test "grey and black keep the hue that was picked" {
    const picked: Hsv = .{ .hue = 0.5, .strength = 0.7, .brightness = 1 };
    try std.testing.expectEqual(0.5, picked.at(0x808080).hue);
    try std.testing.expectEqual(0.7, picked.at(0).strength);
}
