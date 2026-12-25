//! The menu of the right button on the panel: where its rows are, and its picture. Lengths are
//! logical pixels from the corner of the menu, which has the room for its shadow around it.
//! The label of a button of the bar is drawn like it.

const std = @import("std");
const c = @import("c");
const types = @import("types");
const tokens = @import("tokens.zig");
const blit = @import("blit.zig");
const shadows = @import("shadow.zig");
const shapes = @import("shapes.zig");
const Line = @import("line.zig").Line;
const Rect = @import("bar.zig").Rect;

pub const Menu = struct {
    rows: []const Row,
    /// Says which forms Han characters take, as `zh-tw`.
    language: [:0]const u8,

    pub const Row = union(enum) { rule, entry: struct { label: []const u8, enabled: bool } };

    /// The menu alone, its width by the longest text.
    pub fn size(self: Menu) types.Size {
        var line = self.newLine();
        defer line.deinit();
        var widest: f64 = 0;
        for (self.rows) |row| {
            if (row == .rule) continue;
            line.set(row.entry.label, font);
            widest = @max(widest, line.width());
        }
        var height: f64 = 2 * tokens.menu_padding;
        for (self.rows) |row| height += heightOf(row);
        return .{ .width = @trunc(widest + 2 * (tokens.menu_padding + tokens.menu_text_inset) + tokens.menu_text_room), .height = @trunc(height) };
    }

    /// Where a menu of `card` stands on its surface.
    pub fn place(_: Menu, card: types.Size) Placed {
        return placed(card);
    }

    /// The box of a row in a menu `width` wide.
    pub fn rowBox(self: Menu, index: usize, width: u32) Rect {
        var top: f64 = tokens.menu_padding;
        for (self.rows[0..index]) |row| top += heightOf(row);
        return .{ .x = tokens.menu_padding, .y = top, .width = @as(f64, @floatFromInt(width)) - 2 * tokens.menu_padding, .height = heightOf(self.rows[index]) };
    }

    /// Fills a canvas made for the surface of `place`, with the row `hot` highlighted.
    pub fn draw(self: Menu, canvas: types.Canvas, card: types.Size, hot: ?usize, dark: bool) void {
        const colors: tokens.MenuColors = .of(dark);
        const box = boxOf(card);
        const pen: Pen = .onCard(canvas, box, tokens.menu_radius, colors);
        defer pen.deinit();

        var line = self.newLine();
        defer line.deinit();
        for (self.rows, 0..) |row, index| {
            var at = self.rowBox(index, card.width);
            at.x += box.x;
            at.y += box.y;
            switch (row) {
                .rule => pen.rule(at, colors.rule),
                .entry => |entry| {
                    if (index == hot) pen.fill(at, tokens.menu_row_radius, colors.highlight);
                    var color = colors.text;
                    if (!entry.enabled) color.alpha *= tokens.menu_disabled;
                    line.set(entry.label, font);
                    pen.write(&line, at.x + tokens.menu_text_inset, at.y + tokens.menu_baseline, color);
                },
            }
        }
    }

    fn newLine(self: Menu) Line {
        var line: Line = .init();
        line.speak(self.language);
        return line;
    }

    fn heightOf(row: Row) f64 {
        return switch (row) {
            .rule => 2 * tokens.menu_rule_margin + tokens.hairline,
            .entry => tokens.menu_row,
        };
    }
};

/// The name of the button under the pointer. It has the menu's surface and room for its shadow.
pub const Label = struct {
    text: []const u8,
    /// As for a `Menu`.
    language: [:0]const u8,

    /// The pane alone, as wide as what is seen of its text. Even, so that it centres on a
    /// button in whole pixels.
    pub fn size(self: Label) types.Size {
        var line = self.newLine();
        defer line.deinit();
        line.set(self.text, label_font);
        const width: u32 = @ceil(line.inkSpan().width + 2 * tokens.label_inset);
        return .{ .width = width + width % 2, .height = tokens.label_height };
    }

    /// Where a pane of `card` stands on its surface.
    pub fn place(_: Label, card: types.Size) Placed {
        return placed(card);
    }

    /// Fills a canvas made for the surface of `place`.
    pub fn draw(self: Label, canvas: types.Canvas, card: types.Size, dark: bool) void {
        const colors: tokens.MenuColors = .of(dark);
        const box = boxOf(card);
        const pen: Pen = .onCard(canvas, box, tokens.label_radius, colors);
        defer pen.deinit();
        var line = self.newLine();
        defer line.deinit();
        line.set(self.text, label_font);
        const seen = line.inkSpan();
        pen.write(&line, box.x + (box.width - seen.width) / 2 - seen.left, box.y + tokens.label_baseline, colors.text);
    }

    fn newLine(self: Label) Line {
        var line: Line = .init();
        line.speak(self.language);
        return line;
    }
};

/// Where a label `size` large goes on an output of `area`: centred on `button` but within the
/// output, on the side of the bar `strip` away from the card, which is above it where `under`.
/// Without room there it goes on the other side, over the card and not over the button.
pub fn beside(size: types.Size, button: Rect, strip: Rect, under: bool, area: types.Size) Rect {
    const w: f64 = @floatFromInt(size.width);
    const h: f64 = @floatFromInt(size.height);
    const above = strip.y - tokens.label_gap - h;
    const below = strip.y + strip.height + tokens.label_gap;
    const fits = if (under) below + h <= @as(f64, @floatFromInt(area.height)) else above >= 0;
    return .{
        .x = std.math.clamp(button.x + (button.width - w) / 2, 0, @max(@as(f64, @floatFromInt(area.width)) - w, 0)),
        .y = if (under == fits) below else above,
        .width = w,
        .height = h,
    };
}

/// Of a menu or a label on its surface.
pub const Placed = struct { surface: types.Size, x: u32, y: u32 };

pub fn placed(card: types.Size) Placed {
    return .{
        .surface = .{
            .width = std.mem.alignForward(u32, card.width + 2 * tokens.menu_margin_x, tokens.menu_grid),
            .height = std.mem.alignForward(u32, card.height + tokens.menu_margin_top + tokens.menu_margin_bottom, tokens.menu_grid),
        },
        .x = tokens.menu_margin_x,
        .y = tokens.menu_margin_top,
    };
}

pub fn boxOf(card: types.Size) Rect {
    return .{ .x = tokens.menu_margin_x, .y = tokens.menu_margin_top, .width = @floatFromInt(card.width), .height = @floatFromInt(card.height) };
}

/// The system's, not the one of the lyrics.
pub const font: @import("line.zig").Font = .{ .family = "sans-serif", .size = tokens.menu_text, .weight = c.PANGO_WEIGHT_NORMAL, .tracking = 0 };
const label_font: @import("line.zig").Font = .{ .family = "sans-serif", .size = tokens.label_text, .weight = c.PANGO_WEIGHT_NORMAL, .tracking = 0 };

/// Draws in buffer pixels, with every straight edge on one.
pub const Pen = struct {
    cr: *c.cairo_t,
    scale: f64,

    /// Draws on the canvas of a menu, a label or a list, which begins with the card at `box`.
    pub fn onCard(canvas: types.Canvas, box: Rect, radius: f64, colors: tokens.MenuColors) Pen {
        const target = c.cairo_image_surface_create_for_data(canvas.pixels.ptr, c.CAIRO_FORMAT_ARGB32, @intCast(canvas.width), @intCast(canvas.height), @intCast(canvas.stride)).?;
        // The context holds on to it.
        defer c.cairo_surface_destroy(target);
        const self: Pen = .{ .cr = c.cairo_create(target).?, .scale = canvas.scale };
        self.paintCard(canvas, box, radius, colors);
        return self;
    }

    pub fn deinit(self: Pen) void {
        c.cairo_destroy(self.cr);
    }

    /// The line of a separator whose rows are `at`.
    pub fn rule(self: Pen, at: Rect, color: tokens.Color) void {
        self.fill(.{ .x = at.x + tokens.menu_text_inset, .y = at.y + tokens.menu_rule_margin, .width = at.width - 2 * tokens.menu_text_inset, .height = tokens.hairline }, 0, color);
    }

    fn on(self: Pen, length: f64) f64 {
        return @round(length * self.scale);
    }

    fn path(self: Pen, box: Rect, radius: f64) void {
        const x = self.on(box.x);
        const y = self.on(box.y);
        // A hairline does not vanish.
        shapes.roundedPath(self.cr, x, y, @max(self.on(box.x + box.width) - x, 1), @max(self.on(box.y + box.height) - y, 1), radius * self.scale);
    }

    pub fn fill(self: Pen, box: Rect, radius: f64, color: tokens.Color) void {
        shapes.setColor(self.cr, color);
        self.path(box, radius);
        c.cairo_fill(self.cr);
    }

    pub fn write(self: Pen, line: *Line, x: f64, baseline: f64, color: tokens.Color) void {
        shapes.setColor(self.cr, color);
        c.cairo_save(self.cr);
        defer c.cairo_restore(self.cr);
        c.cairo_translate(self.cr, self.on(x), self.on(baseline));
        c.cairo_scale(self.cr, self.scale, self.scale);
        c.cairo_move_to(self.cr, 0, -line.baseline());
        c.pango_cairo_show_layout(self.cr, line.layout);
    }

    /// Writes every pixel: the shadow around the card, its hairline, and the card inside that.
    fn paintCard(self: Pen, canvas: types.Canvas, box: Rect, radius: f64, colors: tokens.MenuColors) void {
        c.cairo_set_operator(self.cr, c.CAIRO_OPERATOR_CLEAR);
        c.cairo_paint(self.cr);
        c.cairo_set_operator(self.cr, c.CAIRO_OPERATOR_OVER);
        self.paintShadow(canvas, box, radius, colors.shadow);

        const line = @max(self.on(tokens.hairline), 1) / self.scale;
        const inside = inset(box, line);
        shapes.setColor(self.cr, colors.edge);
        self.path(box, radius);
        self.path(inside, radius - line);
        c.cairo_set_fill_rule(self.cr, c.CAIRO_FILL_RULE_EVEN_ODD);
        c.cairo_fill(self.cr);
        c.cairo_set_fill_rule(self.cr, c.CAIRO_FILL_RULE_WINDING);
        self.fill(inside, radius - line, colors.card);
    }

    fn paintShadow(self: Pen, canvas: types.Canvas, box: Rect, radius: f64, shadow: tokens.Shadow) void {
        const stride: u32 = @intCast(c.cairo_format_stride_for_width(c.CAIRO_FORMAT_A8, @intCast(canvas.width)));
        const shape: blit.Mask = .init(canvas.width, canvas.height, stride);
        defer shape.deinit();
        {
            const surface = maskSurface(shape);
            defer c.cairo_surface_destroy(surface);
            const pen: Pen = .{ .cr = c.cairo_create(surface).?, .scale = self.scale };
            defer c.cairo_destroy(pen.cr);
            pen.fill(inset(box, tokens.menu_shadow_inset), radius - tokens.menu_shadow_inset, .{ .rgb = 0 });
        }
        const cast = shadows.cast(shape, shadow, self.scale);
        defer cast.deinit();
        const surface = maskSurface(cast);
        defer c.cairo_surface_destroy(surface);
        shapes.setColor(self.cr, .{ .rgb = shadow.rgb });
        c.cairo_mask_surface(self.cr, surface, 0, 0);
    }
};

/// Over the pixels of `mask`, so it lasts no longer than they do.
fn maskSurface(mask: blit.Mask) *c.cairo_surface_t {
    return c.cairo_image_surface_create_for_data(mask.pixels.ptr, c.CAIRO_FORMAT_A8, @intCast(mask.width), @intCast(mask.height), @intCast(mask.stride)).?;
}

fn inset(box: Rect, by: f64) Rect {
    return .{ .x = box.x + by, .y = box.y + by, .width = box.width - 2 * by, .height = box.height - 2 * by };
}

test "a label is centred on its button, stays on the output and leaves the lyrics alone" {
    const size: types.Size = .{ .width = 100, .height = tokens.label_height };
    const strip: Rect = .{ .x = 200, .y = 500, .width = 300, .height = tokens.bar_height };
    const button: Rect = .{ .x = 300, .y = 504, .width = 30, .height = 30 };
    const area: types.Size = .{ .width = 1000, .height = 600 };
    const above = beside(size, button, strip, false, area);
    try std.testing.expectEqual(button.x + 15, above.x + 50);
    try std.testing.expectEqual(strip.y - 8, above.y + above.height);
    try std.testing.expectEqual(strip.y + strip.height + 8, beside(size, button, strip, true, area).y);
    var side = button;
    side.x = 4;
    try std.testing.expectEqual(0, beside(size, side, strip, false, area).x);
    side.x = 966;
    try std.testing.expectEqual(900, beside(size, side, strip, false, area).x);
    // No room on that side, by one pixel.
    var tight = strip;
    tight.y = 8 + tokens.label_height;
    try std.testing.expectEqual(0, beside(size, button, tight, false, area).y);
    tight.y -= 1;
    try std.testing.expectEqual(tight.y + tight.height + 8, beside(size, button, tight, false, area).y);
    tight.y = 600 - tight.height - 8 - tokens.label_height;
    try std.testing.expectEqual(600 - tokens.label_height, beside(size, button, tight, true, area).y);
    tight.y += 1;
    try std.testing.expectEqual(tight.y - 8 - tokens.label_height, beside(size, button, tight, true, area).y);
}

test "a label holds its text, however long" {
    for ([_]struct { language: [:0]const u8, text: []const u8 }{
        .{ .language = "en", .text = "Smaller (wheel down)" },
        .{ .language = "zh-tw", .text = "縮小（滾輪向下）" },
        .{ .language = "ja", .text = "縮小（ホイール下）" },
        .{ .language = "en", .text = "Quit" },
    }) |case| {
        const label: Label = .{ .text = case.text, .language = case.language };
        var line = label.newLine();
        defer line.deinit();
        line.set(case.text, label_font);
        const size = label.size();
        const room = @as(f64, @floatFromInt(size.width)) - line.inkSpan().width;
        try std.testing.expect(room >= 2 * tokens.label_inset and room < 2 * tokens.label_inset + 2);
        try std.testing.expectEqual(0, size.width % 2);
    }
}

test "what is seen of a label's text has as much room on the left as on the right" {
    for ([_][]const u8{ "縮小（滾輪向下）", "歌詞不對", "（ロック" }) |text| {
        const label: Label = .{ .text = text, .language = "zh-tw" };
        const size = label.size();
        const on = label.place(size);
        const width = 2 * on.surface.width;
        const height = 2 * on.surface.height;
        const pixels = try std.testing.allocator.alignedAlloc(u8, .of(u32), width * height * @sizeOf(u32));
        defer std.testing.allocator.free(pixels);
        label.draw(.{ .pixels = pixels, .width = width, .height = height, .stride = width * @sizeOf(u32), .scale = 2 }, size, true);
        const colors = std.mem.bytesAsSlice(u32, pixels);
        // Inside the hairline and clear of the round corners.
        const left = 2 * on.x + tokens.label_inset;
        const right = 2 * (on.x + size.width) - tokens.label_inset;
        const top = 2 * on.y + tokens.label_inset;
        const card = colors[top * width + left];
        var first: usize = right;
        var last: usize = left;
        for (top..2 * (on.y + size.height) - tokens.label_inset) |y| {
            for (left..right) |x| {
                if (colors[y * width + x] == card) continue;
                first = @min(first, x);
                last = @max(last, x);
            }
        }
        const before = first - 2 * on.x;
        const after = 2 * (on.x + size.width) - 1 - last;
        try std.testing.expect(@max(before, after) - @min(before, after) <= 2);
    }
}
