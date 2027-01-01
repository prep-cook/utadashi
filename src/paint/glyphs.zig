//! Draws a layout's glyphs into a mask without leaving anything behind. Cairo and Pixman each
//! keep a picture of every glyph they draw, thousands of them, and have no call to let go of
//! them. A line keeps the mask it is drawn into, so nothing else has to be kept.

const std = @import("std");
const c = @import("c");
const tokens = @import("tokens.zig");
const blit = @import("blit.zig");

/// `PangoGlyphInfo`, which has bit fields and so does not come over from C.
const Glyph = extern struct {
    index: c.PangoGlyph,
    width: c.PangoGlyphUnit,
    x: c.PangoGlyphUnit,
    y: c.PangoGlyphUnit,
    attributes: packed struct(c_uint) { starts_cluster: bool, colored: bool, rest: u30 },
};

/// Draws what `pango_cairo_show_layout` would at the origin of `cr`, whose target has the
/// pixels of `mask`.
pub fn draw(cr: *c.cairo_t, layout: *c.PangoLayout, mask: blit.Mask) void {
    const runs = c.pango_layout_get_iter(layout).?;
    defer c.pango_layout_iter_free(runs);
    while (true) {
        const run = c.pango_layout_iter_get_run_readonly(runs);
        if (run != null) {
            var box: c.PangoRectangle = undefined;
            c.pango_layout_iter_get_run_extents(runs, null, &box);
            const x = units(box.x);
            const y = units(c.pango_layout_iter_get_run_baseline(runs));
            if (!drawRun(cr, run, x, y, mask)) {
                c.cairo_save(cr);
                defer c.cairo_restore(cr);
                // Cairo would round the point it moves to.
                c.cairo_translate(cr, x, y);
                c.pango_cairo_show_glyph_item(cr, c.pango_layout_get_text(layout), run);
            }
        }
        if (c.pango_layout_iter_next_run(runs) == 0) return;
    }
}

/// False, with nothing drawn, when the run has a glyph that is not a plain outline: one in
/// colour, one that no font has, or one of a bitmap font.
fn drawRun(cr: *c.cairo_t, run: *c.PangoGlyphItem, x: f64, y: f64, mask: blit.Mask) bool {
    const string: *c.PangoGlyphString = run.glyphs;
    const glyphs = @as([*]const Glyph, @ptrCast(@alignCast(string.glyphs)))[0..@intCast(string.num_glyphs)];
    for (glyphs) |glyph| {
        if (glyph.attributes.colored) return false;
        if (glyph.index != c.PANGO_GLYPH_EMPTY and glyph.index & c.PANGO_GLYPH_UNKNOWN_FLAG != 0) return false;
    }
    const font = scaledFont(cr, run.item.*.analysis.font orelse return false) orelse return false;
    const face: c.FT_Face = c.cairo_ft_scaled_font_lock_face(font) orelse return false;
    defer c.cairo_ft_scaled_font_unlock_face(font);
    if (face.*.face_flags & c.FT_FACE_FLAG_SCALABLE == 0) return false;
    // Fontconfig asks for it when a family has no bold of its own.
    const made_bold = c.cairo_ft_font_face_get_synthesize(c.cairo_scaled_font_get_font_face(font)) & c.CAIRO_FT_SYNTHESIZE_BOLD != 0;

    c.cairo_surface_flush(c.cairo_get_target(cr));
    defer c.cairo_surface_mark_dirty(c.cairo_get_target(cr));
    var pen: f64 = x;
    for (glyphs) |glyph| {
        defer pen += units(glyph.width);
        if (glyph.index == c.PANGO_GLYPH_EMPTY) continue;
        var across = pen + units(glyph.x);
        var down = y + units(glyph.y);
        c.cairo_user_to_device(cr, &across, &down);
        // A glyph that does not load is left out, as Cairo does.
        if (c.FT_Load_Glyph(face, glyph.index, c.FT_LOAD_NO_HINTING | c.FT_LOAD_NO_BITMAP) != 0) continue;
        const slot: c.FT_GlyphSlot = face.*.glyph;
        if (made_bold) c.FT_GlyphSlot_Embolden(slot);
        const column: Place = .of(across);
        const row: Place = .of(down);
        c.FT_Outline_Translate(&slot.*.outline, column.part, -row.part);
        if (c.FT_Render_Glyph(slot, c.FT_RENDER_MODE_NORMAL) != 0) continue;
        cover(mask, slot.*.bitmap, column.pixel + slot.*.bitmap_left, row.pixel - slot.*.bitmap_top);
    }
    return true;
}

/// The font at the scale of `cr`, which owns it.
fn scaledFont(cr: *c.cairo_t, font: *c.PangoFont) ?*c.cairo_scaled_font_t {
    const plain = c.pango_cairo_font_get_scaled_font(@ptrCast(font)) orelse return null;
    var matrix: c.cairo_matrix_t = undefined;
    c.cairo_scaled_font_get_font_matrix(plain, &matrix);
    const options = c.cairo_font_options_create();
    defer c.cairo_font_options_destroy(options);
    c.cairo_scaled_font_get_font_options(plain, options);
    c.cairo_set_font_face(cr, c.cairo_scaled_font_get_font_face(plain));
    c.cairo_set_font_matrix(cr, &matrix);
    c.cairo_set_font_options(cr, options);
    return c.cairo_get_scaled_font(cr);
}

/// Where a glyph's origin is along one axis, as Cairo has it: `part` is in FreeType's units.
const Place = struct {
    pixel: i32,
    part: c.FT_Pos,

    fn of(at: f64) Place {
        const place: i32 = @intFromFloat(@floor(at * tokens.glyph_places + 1.0 / 2.0));
        return .{
            .pixel = @divFloor(place, tokens.glyph_places),
            .part = @mod(place, tokens.glyph_places) * @divExact(tokens.outline_units, tokens.glyph_places),
        };
    }
};

/// Adds the coverage of one glyph. Where two meet, as joined letters do, both count.
fn cover(mask: blit.Mask, bitmap: c.FT_Bitmap, x: i32, y: i32) void {
    if (bitmap.pixel_mode != c.FT_PIXEL_MODE_GRAY or bitmap.buffer == null) return;
    const ink: blit.Box = .{ .left = x, .top = y, .right = x + @as(i32, @intCast(bitmap.width)), .bottom = y + @as(i32, @intCast(bitmap.rows)) };
    const seen = ink.intersect(.{ .left = 0, .top = 0, .right = @intCast(mask.width), .bottom = @intCast(mask.height) });
    if (seen.left >= seen.right) return;
    var row = seen.top;
    while (row < seen.bottom) : (row += 1) {
        const from = bitmap.buffer + @as(usize, @intCast(row - y)) * @as(usize, @intCast(bitmap.pitch));
        const source = from[@intCast(seen.left - x)..@intCast(seen.right - x)];
        for (mask.row(@intCast(row))[@intCast(seen.left)..@intCast(seen.right)], source) |*sum, part| sum.* +|= part;
    }
}

fn units(value: c_int) f64 {
    return @as(f64, @floatFromInt(value)) / c.PANGO_SCALE;
}
