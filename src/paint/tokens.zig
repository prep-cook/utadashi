//! Every size, ratio and colour of the panel (docs/DESIGN.md section 2).
//! Lengths are logical pixels, or ratios of the lyric size F.

const std = @import("std");
const types = @import("types");

/// 0xRRGGBB and its opacity.
pub const Color = struct { rgb: u24, alpha: f64 = 1.0 };

pub const channel_max = 255;

const white = 0xffffff;
const black = 0x000000;
const halo_light = 0xfff8ec;
/// Text darker than this relative luminance belongs on a light card.
const dark_text = 0.18;

// The card. Its lengths follow F and are whole logical pixels.
const pad_top_ratio = 0.34;
const pad_bottom_ratio = 0.4;
const pad_x_ratio = 0.9;

// The rows. Font sizes are not rounded: metrics are unhinted.
const lyric_line_height = 1.3;
const lyric_tracking = 0.02;
const translation_ratio = 0.45;
const translation_line_height = 1.4;
const translation_tracking = 0.04;
/// The previous and the next line; their rows are as high for their size as the translation's.
const context_ratio = 0.5;
/// Between those rows and the lyric row. A line and its translation have no gap.
const context_gap_ratio = 0.15;
/// Between the translation row and the next line's: more, so that as much is seen there
/// as above the line.
const context_gap_translated_ratio = 0.25;
const status_ratio = 0.6;
const status_line_height = 1.4;
const small_minimum = 12;
const fade_ratio = 1.0;

/// The line being sung where it is not sung yet.
const text_alpha = 0.96;
/// The translation and the status line.
const dim_alpha = 0.8;
/// The same with no card behind them.
const bare_dim_alpha = 0.95;

/// The lengths that follow the lyric size F.
pub const Metrics = struct {
    lyric: f64,
    translation: f64,
    status: f64,
    context: f64,
    context_row: f64,
    context_gap: f64,
    context_gap_translated: f64,
    context_tracking: f64,
    /// Heights of the three kinds of row.
    lyric_row: f64,
    translation_row: f64,
    status_row: f64,
    /// Letter spacing, in logical pixels.
    lyric_tracking: f64,
    translation_tracking: f64,
    pad_x: f64,
    pad_top: f64,
    pad_bottom: f64,
    /// Above and below the only row of a card.
    pad_single: f64,
    radius: f64,
    /// Width of the fade at a clipped end of a long line.
    fade: f64,

    pub fn of(style: types.Style) Metrics {
        const f: f64 = style.size;
        const translation = @max(f * translation_ratio, small_minimum);
        const status = @max(f * status_ratio, small_minimum);
        const context = @max(f * context_ratio, small_minimum);
        return .{
            .lyric = f,
            .translation = translation,
            .status = status,
            .context = context,
            .context_row = @round(context * translation_line_height),
            .context_gap = @round(f * context_gap_ratio),
            .context_gap_translated = @round(f * context_gap_translated_ratio),
            .context_tracking = context * lyric_tracking,
            .lyric_row = @round(f * lyric_line_height),
            .translation_row = @round(translation * translation_line_height),
            .status_row = @round(status * status_line_height),
            .lyric_tracking = f * lyric_tracking,
            .translation_tracking = translation * translation_tracking,
            .pad_x = @round(f * pad_x_ratio),
            .pad_top = @round(f * pad_top_ratio),
            .pad_bottom = @round(f * pad_bottom_ratio),
            .pad_single = @round(f * (pad_top_ratio + pad_bottom_ratio) / 2),
            .radius = @round(f * style.radius),
            .fade = @ceil(f * fade_ratio),
        };
    }
};

/// The widest card holds at least this many letters of the lyric size between its sides.
pub const least_text_letters = 4;
/// Where the view holds the word being sung while a long line scrolls, as a ratio of the view.
pub const scroll_anchor = 0.5;
/// The widest text mask, in buffer pixels. A line beyond it is cut.
pub const mask_width_max = 32767;
/// Stretches of one sung line: more letters in the current word than a lyric line can hold.
pub const spans_max = 512;
/// Width of the soft edge between sung and unsung, as a ratio of the line.
pub const sung_edge = 0.02;
/// How far the tint at the singing end goes from the accent: toward white on a dark
/// card, and by brightening on a light one.
const tint_toward_white = 0.45;
const tint_brighten = 1.18;

/// How far the fill of frosted glass goes toward white.
const milk = 0.18;
// Glass, as CSS would say it: a hairline inside the edge, two shadows.
pub const hairline_alpha = 0.24;
/// Added along the top edge.
pub const hairline_top_alpha = 0.28;
pub const hairline = 1.0;
pub const glass_light = white;
/// A faint line of the fill's colour, clipped to the shape: the compositor blurs whole
/// pixels only, and this hides the steps in the corners.
pub const rim = 2.0;
pub const rim_alpha = 0.14;
/// The least opacity of a background that nothing blurs.
const unblurred_opacity = 0.88;
/// The least opacity of the bar, whose icons need a back even on a panel without one.
const bar_opacity_min = 0.38;

/// One layer of a shadow: moved down by `y`, blurred with the standard deviation `sigma`.
/// An `alpha` above 1 thickens a glow, which the blur alone leaves too thin around a stroke.
pub const Layer = struct { y: f64, sigma: f64, alpha: f64 };
pub const Shadow = struct { rgb: u24, layers: [2]Layer };

/// Box shadows of the card and the bar: CSS `0 2px 6px` and `0 14px 40px`.
pub const glass_shadow: Shadow = .{ .rgb = black, .layers = .{
    .{ .y = 2, .sigma = 3, .alpha = 0.25 },
    .{ .y = 14, .sigma = 20, .alpha = 0.38 },
} };
/// The transparent room the shadow needs around the card and the bar.
pub const margin_x = 40;
pub const margin_top = 26;
pub const margin_bottom = 54;

/// The shadow of a lyric on the card, and the two of a lyric with nothing behind it.
const carded: Layer = .{ .y = 1, .sigma = 3, .alpha = 0.35 };
const bare: [2]Layer = .{ .{ .y = 0, .sigma = 2, .alpha = 0.75 }, .{ .y = 2, .sigma = 8, .alpha = 0.6 } };
/// How much thicker the light glow of dark text is than the dark shadows of light text.
const halo_gain = 2.5;
/// From this background opacity up, the text has only the shadow of the card design.
const shadow_full_opacity = 0.7;

/// What a pane has besides its colour.
pub const Finish = struct {
    /// Times the fill is laid over itself.
    coats: u8 = 1,
    hairline: bool = false,
    rim: bool = false,

    /// Without blur there is no glass to tint: frosted keeps the plain fill, which the
    /// least opacity keeps readable.
    fn of(material: types.Material, blurred: bool) Finish {
        return switch (material) {
            // The approved frosted glass has its milk twice.
            .frosted => .{ .coats = if (blurred) 2 else 1, .hairline = true },
            .blurred => .{ .rim = true },
            .clear => .{},
        };
    }
};

/// Colour roles, all following from the three colours a person picks and the opacity.
pub const Palette = struct {
    /// The card's fill. Fully transparent when there is no card.
    card: Color,
    bar: Color,
    /// Of the card and of the bar.
    finish: Finish,
    text: Color,
    /// A song's name, which has no sung part.
    title: Color,
    /// The translation and the status line.
    dim: Color,
    accent: u24,
    /// Where the singing has reached.
    tint: u24,
    /// Of the line being sung, and of the dim rows. Null draws none.
    shadow: ?Shadow,
    dim_shadow: ?Shadow,
    /// Text and icons of the bar, and the fills behind a button.
    icon: Color,
    icon_active: Color,
    hover: Color,
    pressed: Color,
    divider: Color,

    pub fn of(style: types.Style, blurred: bool) Palette {
        const light = luminance(style.text) < dark_text;
        const chosen: f64 = std.math.clamp(style.opacity, 0, 1);
        // Clear glass asks for no blur, so it does not stand in for a missing one.
        const solid = !blurred and style.material != .clear;
        const fill: f64 = if (solid and chosen != 0) @max(chosen, @as(f64, unblurred_opacity)) else chosen;
        const bar_fill = @max(fill, if (solid) @as(f64, unblurred_opacity) else bar_opacity_min);
        const ground = if (style.material == .frosted and blurred) mix(style.background, white, milk) else style.background;
        // 1 with no card at all, 0 from the designed opacity up. In `f32`, the precision the
        // opacity has, so that the designed value gives exactly 0.
        const open: f64 = std.math.clamp(1 - @as(f32, @floatCast(fill)) / @as(f32, shadow_full_opacity), 0, 1);
        const strong = if (contrast(style.accent, ground) > contrast(style.text, ground)) style.accent else style.text;
        return .{
            .card = .{ .rgb = ground, .alpha = fill },
            .bar = .{ .rgb = ground, .alpha = bar_fill },
            .finish = .of(style.material, blurred),
            .text = .{ .rgb = style.text, .alpha = text_alpha },
            .title = .{ .rgb = strong, .alpha = text_alpha },
            .dim = .{ .rgb = strong, .alpha = std.math.lerp(dim_alpha, bare_dim_alpha, open) },
            .accent = style.accent,
            .tint = tint(style.accent, light),
            .shadow = if (light) halo(open) else shade(carded, open),
            .dim_shadow = if (light) halo(open) else shade(.{ .y = 0, .sigma = bare[0].sigma, .alpha = 0 }, open),
            .icon = .{ .rgb = strong, .alpha = icon_alpha },
            .icon_active = .{ .rgb = strong },
            .hover = .{ .rgb = strong, .alpha = hover_alpha },
            .pressed = .{ .rgb = strong, .alpha = pressed_alpha },
            .divider = .{ .rgb = strong, .alpha = divider_alpha },
        };
    }

    /// Between `rest`, the shadow on a card, and the two of bare text.
    fn shade(rest: Layer, open: f64) ?Shadow {
        const first: Layer = .{
            .y = std.math.lerp(rest.y, bare[0].y, open),
            .sigma = std.math.lerp(rest.sigma, bare[0].sigma, open),
            .alpha = std.math.lerp(rest.alpha, bare[0].alpha, open),
        };
        if (first.alpha == 0) return null;
        const second: Layer = .{ .y = bare[1].y, .sigma = bare[1].sigma, .alpha = bare[1].alpha * open };
        return .{ .rgb = black, .layers = .{ first, second } };
    }

    /// Dark text needs no shadow on a light card, and a light glow without one.
    fn halo(open: f64) ?Shadow {
        if (open == 0) return null;
        var layers = bare;
        for (&layers) |*layer| {
            layer.y = 0;
            layer.alpha *= halo_gain * open;
        }
        return .{ .rgb = halo_light, .layers = layers };
    }
};

fn tint(accent: u24, light_card: bool) u24 {
    if (!light_card) return mix(accent, white, tint_toward_white);
    var result: u24 = 0;
    for (channels(accent)) |x| result = result << 8 | @as(u24, @round(@min(x * tint_brighten, channel_max)));
    return result;
}

pub fn channels(rgb: u24) [3]f64 {
    return .{ @floatFromInt(rgb >> 16), @floatFromInt(rgb >> 8 & channel_max), @floatFromInt(rgb & channel_max) };
}

/// `a` with `ratio` of `b` mixed in.
pub fn mix(a: u24, b: u24, ratio: f64) u24 {
    var result: u24 = 0;
    for (channels(a), channels(b)) |x, y| result = result << 8 | @as(u24, @round(x + (y - x) * ratio));
    return result;
}

/// Relative luminance as WCAG defines it, 0 to 1.
fn luminance(rgb: u24) f64 {
    var sum: f64 = 0;
    for (channels(rgb), [_]f64{ 0.2126, 0.7152, 0.0722 }) |value, weight| {
        const v = value / channel_max;
        sum += weight * (if (v <= 0.04045) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4));
    }
    return sum;
}

/// Contrast ratio as WCAG defines it, from 1.
fn contrast(a: u24, b: u24) f64 {
    const x = luminance(a) + 0.05;
    const y = luminance(b) + 0.05;
    return @max(x, y) / @min(x, y);
}

/// The places within a pixel, along either axis, where Cairo draws a glyph. It goes to the
/// nearest one.
pub const glyph_places = 4;
/// FreeType's units in a pixel.
pub const outline_units = 64;

/// Pixels composited and rows blurred at once, and columns whose colours are worked out at a time.
pub const blit_lanes = 8;
pub const blit_chunk = 256;

/// A shadow whose every blur is at least this wide, in buffer pixels, is cast at half
/// the resolution: it looks the same and costs a quarter.
pub const half_resolution_sigma = 3.0;
/// Passes of the box blur that stands in for a Gaussian.
pub const blur_passes = 3;
/// A box `w` wide has the variance `(w * w - 1) / box_variance_divisor`.
pub const box_variance_divisor = 12.0;

// The control bar has one size at every F.
pub const button = 30;
pub const button_radius = 15;
pub const bar_padding = 4;
pub const button_gap = 2;
/// Room on each side of a divider, beside `button_gap`.
pub const divider_margin = 5;
pub const divider_width = 1;
pub const divider_height = 14;
pub const bar_height = button + 2 * bar_padding;
pub const bar_radius = 19;
/// Between the bar and the card.
pub const bar_gap = 8;
const icon_alpha = 0.78;
const hover_alpha = 0.16;
const pressed_alpha = 0.28;
const divider_alpha = 0.2;

/// An icon is drawn on a square `icon_grid` wide, shown `icon` pixels wide.
pub const icon = 17;
pub const icon_grid = 24;
/// In grid units.
pub const icon_stroke = 1.8;

// The menu of the right button. It looks like the popups of the windows, in the light or
// the dark colours of the desktop.
/// Between the menu's edge and its entries.
pub const menu_padding = 4;
pub const menu_row = 28;
/// The rows of a separator: its line and the room above and below.
pub const menu_rule_margin = 4;
/// From the side of an entry to its text, and to a separator's line.
pub const menu_text_inset = 12;
/// The room to the right of the longest text, beside `menu_text_inset`.
pub const menu_text_room = 24;
pub const menu_radius = 12;
pub const menu_row_radius = 8;
pub const menu_text = 14;
/// Of the text below the top of its row, whatever the font.
pub const menu_baseline = 19;
/// Of a text that cannot be chosen, times its own opacity.
pub const menu_disabled = 0.4;
/// The transparent room for the shadow.
pub const menu_margin_x = 28;
pub const menu_margin_top = 20;
pub const menu_margin_bottom = 36;
/// The surface is a multiple of this in each direction, so that at a scale in quarters it
/// is whole pixels, and the compositor does not stretch it.
pub const menu_grid = 4;
/// How much smaller than the menu the shape is that casts the shadow, on each side.
pub const menu_shadow_inset = 2;

// The list of the lines of a song, a pane of the menu's surface with rows of the menu's.
pub const lines_width = 360;
/// Rows seen at once.
pub const lines_shown = 9;
pub const lines_heading = 34;
pub const lines_heading_text = 13;
/// Of the heading's text below its top.
pub const lines_heading_baseline = 22;
/// Of the heading and the mark, times the text's own opacity.
pub const lines_muted = 0.6;
pub const lines_mark_text = small_minimum;
/// Of the mark's text below the top of its row.
pub const lines_mark_baseline = 18;
/// Between a row's text and the mark beside it.
pub const lines_mark_gap = menu_text_inset;
/// The room the rows leave at the right for the scroll mark.
pub const lines_thumb_room = 8;
/// From the right edge of the list to the left edge of the scroll mark.
pub const lines_thumb_inset = 8;
pub const lines_thumb_width = 3;
pub const lines_thumb_radius = 1.5;
/// Above and below the run of the scroll mark.
pub const lines_thumb_end = 2;
/// The shortest it gets, however long the song.
pub const lines_thumb_min = 16;
pub const lines_thumb_alpha = 0.3;

// The name of the button under the pointer, on a small pane of the menu's surface.
pub const label_height = menu_row;
pub const label_radius = menu_row_radius;
/// From the side of the pane to its text.
pub const label_inset = menu_text_inset;
pub const label_text = small_minimum;
/// Of the text below the top of its pane.
pub const label_baseline = 18;
/// Between the pane and the bar.
pub const label_gap = bar_gap;

pub const MenuColors = struct {
    card: Color,
    /// A hairline inside the edge, with nothing of the card behind it.
    edge: Color,
    text: Color,
    rule: Color,
    highlight: Color,
    shadow: Shadow,

    pub fn of(is_dark: bool) MenuColors {
        return if (is_dark) .{
            .card = .{ .rgb = 0x2c2c30 },
            .edge = .{ .rgb = white, .alpha = 0.09 },
            .text = .{ .rgb = 0xf2f2f3 },
            .rule = .{ .rgb = white, .alpha = 0.08 },
            .highlight = .{ .rgb = white, .alpha = 0.15 },
            .shadow = cast(0.55),
        } else .{
            .card = .{ .rgb = white },
            .edge = .{ .rgb = black, .alpha = 0.14 },
            .text = .{ .rgb = 0x1b1b1d },
            .rule = .{ .rgb = black, .alpha = 0.09 },
            .highlight = .{ .rgb = black, .alpha = 0.09 },
            .shadow = cast(0.2),
        };
    }

    fn cast(alpha: f64) Shadow {
        return .{ .rgb = black, .layers = .{ .{ .y = 8, .sigma = 12.5, .alpha = alpha }, .{ .y = 0, .sigma = 0, .alpha = 0 } } };
    }
};

/// The only two animations, in milliseconds.
pub const bar_fade_ms = 100;
pub const line_change_ms = 200;
/// The old line is gone by `line_change_out` of a line change and the new one starts at
/// `line_change_in`: two lines at half strength on top of each other cannot be read.
pub const line_change_out = 0.6;
pub const line_change_in = 0.4;

/// For the tests: the sung and the unsung part differ in their channels, so that a pixel
/// tells which it is.
pub const told_apart: types.Style = .{ .text = 0xf6f3ec, .accent = 0x5fe0b0 };

test "sizes follow F, and the small fonts keep a minimum" {
    const small = Metrics.of(.{ .size = 16 });
    try std.testing.expectEqual(12, small.translation);
    try std.testing.expectEqual(12, small.status);
    const mock = Metrics.of(.{ .size = 44 });
    try std.testing.expectEqual(19.8, mock.translation);
    try std.testing.expectEqual(.{ 57, 28, 15, 18, 40, 24 }, .{
        mock.lyric_row, mock.translation_row, mock.pad_top, mock.pad_bottom, mock.pad_x, mock.radius,
    });
}

test "an unblurred background is nearly solid, unless there is none" {
    try std.testing.expectEqual(unblurred_opacity, Palette.of(.{ .opacity = 0.3 }, false).card.alpha);
    try std.testing.expectEqual(0.95, @as(f32, @floatCast(Palette.of(.{ .opacity = 0.95 }, false).card.alpha)));
    try std.testing.expectEqual(0, Palette.of(.{ .opacity = 0 }, false).card.alpha);
    try std.testing.expectEqual(0.3, @as(f32, @floatCast(Palette.of(.{ .opacity = 0.3 }, true).card.alpha)));
}

test "frosted glass is tinted with milk only where it is blurred" {
    const frosted: types.Style = .{ .material = .frosted };
    const background = frosted.background;
    try std.testing.expect(luminance(Palette.of(frosted, true).card.rgb) > luminance(background));
    try std.testing.expectEqual(Palette.of(frosted, true).card.rgb, Palette.of(frosted, true).bar.rgb);
    try std.testing.expectEqual(background, Palette.of(frosted, false).card.rgb);
    try std.testing.expectEqual(background, Palette.of(.{ .material = .blurred }, true).card.rgb);
}

test "clear glass keeps a low opacity without blur, the other two are made solid" {
    for (std.enums.values(types.Material)) |material| {
        const palette: Palette = .of(.{ .opacity = 0.3, .material = material }, false);
        const expected: f64 = if (material == .clear) @as(f32, 0.3) else unblurred_opacity;
        try std.testing.expectEqual(expected, palette.card.alpha);
        const bar: f64 = if (material == .clear) bar_opacity_min else unblurred_opacity;
        try std.testing.expectEqual(bar, palette.bar.alpha);
    }
}

test "bare text gets the strong shadows, a card the soft one, and in between is in between" {
    const full = Palette.of(.{}, true);
    try std.testing.expectEqual(carded.alpha, full.shadow.?.layers[0].alpha);
    try std.testing.expectEqual(0, full.shadow.?.layers[1].alpha);
    try std.testing.expectEqual(null, full.dim_shadow);
    const none = Palette.of(.{ .opacity = 0 }, true);
    try std.testing.expectEqual(bare, none.shadow.?.layers);
    try std.testing.expectEqual(bare, none.dim_shadow.?.layers);
    const half = Palette.of(.{ .opacity = 0.35 }, true).shadow.?.layers;
    try std.testing.expect(half[0].alpha > carded.alpha and half[0].alpha < bare[0].alpha);
    try std.testing.expect(half[1].alpha > 0 and half[1].alpha < bare[1].alpha);
}

test "dark text has no shadow on a light card and a light glow without one" {
    const paper: types.Style = .{ .background = 0xf6f2e9, .text = 0x262a2c, .opacity = 0.78 };
    try std.testing.expectEqual(null, Palette.of(paper, true).shadow);
    try std.testing.expectEqual(null, Palette.of(paper, true).dim_shadow);
    var clear = paper;
    clear.opacity = 0;
    try std.testing.expectEqual(halo_light, Palette.of(clear, true).shadow.?.rgb);
}

test "the tint is a lighter accent" {
    for ([_]struct { accent: u24, light_card: bool }{
        .{ .accent = 0x88c0d0, .light_card = false },
        .{ .accent = 0xff6fbe, .light_card = false },
        .{ .accent = 0x0b8a63, .light_card = true },
    }) |case| try std.testing.expect(luminance(tint(case.accent, case.light_card)) > luminance(case.accent));
    // The designed pairs, within a few steps.
    for (channels(tint(0x5fe0b0, false)), channels(0xa5f5d4)) |a, b| try std.testing.expectApproxEqAbs(b, a, 8);
    for (channels(tint(0x0b8a63, true)), channels(0x12a377)) |a, b| try std.testing.expectApproxEqAbs(b, a, 8);
}

test "a name takes the colour that stands out, and the unsung part its own" {
    const plain = Palette.of(.{}, true);
    try std.testing.expectEqual(plain.accent, plain.title.rgb);
    try std.testing.expectEqual(plain.accent, plain.dim.rgb);
    try std.testing.expectEqual(plain.accent, plain.icon.rgb);
    try std.testing.expect(plain.text.rgb != plain.accent);
    const nord = Palette.of(.{ .background = 0x2e3440, .text = 0xeceff4, .accent = 0x88c0d0 }, true);
    try std.testing.expectEqual(nord.text.rgb, nord.title.rgb);
    // On the milk of frosted glass, not on the colour below it.
    const grey: types.Style = .{ .material = .frosted, .background = 0x707070, .text = black, .accent = white };
    try std.testing.expectEqual(black, Palette.of(grey, true).title.rgb);
    try std.testing.expectEqual(white, Palette.of(grey, false).title.rgb);
}

// Behind the 70 % of the design a white wallpaper shows: there the lyric and the dim
// text reach 2.4:1, not the 4.5:1 they have on the nearly solid card without blur.
// Clear glass is not made solid, so it has the 2.4:1 with or without blur.
test "text stays readable on any wallpaper in dark colour sets and every material" {
    const styles = [_]types.Style{
        .{},
        // Rosé Pine.
        .{ .background = 0x191724, .text = 0xe0def4, .accent = 0xebbcba },
    };
    for (styles) |chosen| for (std.enums.values(types.Material)) |material| {
        var style = chosen;
        style.material = material;
        for ([_]struct { blurred: bool, text: f64, rest: f64 }{
            .{ .blurred = true, .text = 4.5, .rest = 2.4 },
            .{ .blurred = false, .text = 4.5, .rest = 4.5 },
        }) |case| {
            const palette: Palette = .of(style, case.blurred);
            for ([_]u24{ black, white }) |wallpaper| {
                const covered = 1 - std.math.pow(f64, 1 - palette.card.alpha, @floatFromInt(palette.finish.coats));
                const behind = mix(wallpaper, palette.card.rgb, covered);
                const dim = mix(behind, palette.dim.rgb, palette.dim.alpha);
                const least: f64 = if (material == .clear) 2.4 else case.rest;
                try std.testing.expect(contrast(mix(behind, palette.title.rgb, palette.title.alpha), behind) >= case.text);
                try std.testing.expect(contrast(mix(behind, palette.text.rgb, palette.text.alpha), behind) >= least);
                try std.testing.expect(contrast(palette.accent, behind) >= least);
                try std.testing.expect(contrast(dim, behind) >= least);
            }
        }
    };
}

// A lyric is large text, which needs 3:1. The milk of frosted glass leaves its unsung
// part less than the 4.5:1 of the other materials.
test "text stays readable on a solid card of every material" {
    for (std.enums.values(types.Material)) |material| {
        const palette: Palette = .of(.{ .material = material, .opacity = 1 }, true);
        const card = palette.card.rgb;
        const lyric: f64 = if (material == .frosted) 3 else 4.5;
        try std.testing.expect(contrast(mix(card, palette.text.rgb, palette.text.alpha), card) >= lyric);
        try std.testing.expect(contrast(palette.accent, card) >= 4.5);
        try std.testing.expect(contrast(mix(card, palette.dim.rgb, palette.dim.alpha), card) >= 4.5);
    }
}
