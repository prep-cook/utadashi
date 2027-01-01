//! One shaped row of text: where its sung part ends, how it scrolls when the card is
//! narrower than the text, and the masks a frame is composed from.

const std = @import("std");
const c = @import("c");
const types = @import("types");
const tokens = @import("tokens.zig");
const blit = @import("blit.zig");
const glyph_ink = @import("glyphs.zig");
const shadows = @import("shadow.zig");

/// A horizontal stretch from the left edge of the text, in logical pixels.
pub const Span = struct { left: f64, right: f64 };

const unit: f64 = c.PANGO_SCALE;

/// `size` and `tracking` are in logical pixels.
pub const Font = struct {
    family: []const u8,
    size: f64,
    weight: c.PangoWeight,
    tracking: f64,
};

/// The glyphs' coverage, in buffer pixels from the layout's origin. `whole` is where all
/// the ink is; for a line wider than a mask can be, `mask` holds only a stretch of it.
const Glyphs = struct { mask: blit.Mask, whole: blit.Box, scale: f64 };

const Cast = struct { mask: blit.Mask, shadow: tokens.Shadow, scale: f64 };

/// Where the layout put the grapheme of the character at byte `index`. A negative `width`
/// marks a right-to-left one, which fills from its right edge.
const Letter = struct { index: usize, start: f64, width: f64 };

/// Stands for text cut off.
const ellipsis = "…";

/// One Pango layout, reshaped only when the text or the font changes. It owns the masks
/// drawn from it, which last as long as the text, the font and the scale.
pub const Line = struct {
    layout: *c.PangoLayout,
    size: f64 = 0,
    tracking: f64 = 0,
    /// Of the requested family, so a fallback font does not move the baseline.
    ascent: f64 = 0,
    descent: f64 = 0,
    glyphs: ?Glyphs = null,
    shadow: ?Cast = null,
    /// Both follow from the shaping and are found when first asked for: asking Pango
    /// for each letter costs too much to do for every frame.
    letters: ?std.ArrayList(Letter) = null,
    /// Every run goes left to right.
    left_to_right: ?bool = null,

    pub fn init() Line {
        const context = c.pango_font_map_create_context(c.pango_cairo_font_map_get_default()).?;
        defer c.g_object_unref(context);
        // Unhinted metrics make one shaping valid at every output scale. The surface is
        // translucent, so subpixel antialiasing would leave coloured edges.
        const options = c.cairo_font_options_create();
        defer c.cairo_font_options_destroy(options);
        c.cairo_font_options_set_antialias(options, c.CAIRO_ANTIALIAS_GRAY);
        c.cairo_font_options_set_hint_style(options, c.CAIRO_HINT_STYLE_NONE);
        c.cairo_font_options_set_hint_metrics(options, c.CAIRO_HINT_METRICS_OFF);
        c.pango_cairo_context_set_font_options(context, options);
        c.pango_context_set_round_glyph_positions(context, 0);
        const layout = c.pango_layout_new(context).?;
        c.pango_layout_set_single_paragraph_mode(layout, 1);
        return .{ .layout = layout };
    }

    pub fn deinit(self: *Line) void {
        self.dropShaped();
        c.g_object_unref(self.layout);
        self.* = undefined;
    }

    /// The Han forms are those of `language`, a tag such as `zh-tw`, instead of the system's.
    pub fn speak(self: *Line, language: [:0]const u8) void {
        c.pango_context_set_language(c.pango_layout_get_context(self.layout), c.pango_language_from_string(language.ptr));
        c.pango_layout_context_changed(self.layout);
    }

    pub fn set(self: *Line, text: []const u8, font: Font) void {
        if (!self.hasFont(font)) self.setFont(font);
        if (self.holds(text)) return;
        self.dropShaped();
        c.pango_layout_set_text(self.layout, text.ptr, @intCast(text.len));
    }

    /// Shows the status and returns the width to keep for it. Where it is wider than
    /// `room`, its text is cut and ends in an ellipsis, so that the tail stays readable. A
    /// title may be of any length. With a tail that changes, the widest one says where the
    /// text is cut and how much width it takes, so that neither changes with it.
    pub fn setStatus(self: *Line, status: types.Panel.Status, font: Font, room: f64) f64 {
        const widest = status.widest orelse status.tail;
        const kept = self.keptFor(status.text[0..types.lineEnd(status.text)], widest, font, room);
        const reserved = self.width();
        self.setJoined(&.{ kept.text, kept.end, status.tail }, font);
        return @max(reserved, self.width());
    }

    /// What of `text` is shown before `tail`, and what it ends in. Leaves the line showing it.
    fn keptFor(self: *Line, text: []const u8, tail: []const u8, font: Font, room: f64) struct { text: []const u8, end: []const u8 } {
        self.setJoined(&.{ text, tail }, font);
        if (self.width() <= room) return .{ .text = text, .end = "" };
        self.setJoined(&.{tail}, font);
        var end = self.cutFor(text, font, room - self.width());
        while (true) {
            self.setJoined(&.{ text[0..end], ellipsis, tail }, font);
            if (self.width() <= room or end == 0) return .{ .text = text[0..end], .end = ellipsis };
            // Put together it can come out a little wider than the parts.
            end -= 1;
            // Back to where a character starts.
            while (end > 0 and std.meta.isError(std.unicode.utf8ByteSequenceLength(text[end]))) end -= 1;
        }
    }

    fn setJoined(self: *Line, parts: []const []const u8, font: Font) void {
        const joined = std.mem.concat(std.heap.c_allocator, u8, parts) catch @panic("out of memory");
        defer std.heap.c_allocator.free(joined);
        self.set(joined, font);
    }

    /// How many bytes of `text` Pango keeps when it ends it in an ellipsis within `room`.
    fn cutFor(self: *Line, text: []const u8, font: Font, room: f64) usize {
        self.set(text, font);
        c.pango_layout_set_width(self.layout, @trunc(@max(room, 0) * unit));
        c.pango_layout_set_ellipsize(self.layout, c.PANGO_ELLIPSIZE_END);
        defer {
            c.pango_layout_set_width(self.layout, -1);
            c.pango_layout_set_ellipsize(self.layout, c.PANGO_ELLIPSIZE_NONE);
        }
        if (c.pango_layout_is_ellipsized(self.layout) == 0) return text.len;
        // The run of the ellipsis stands for everything from its place on.
        var cut: usize = 0;
        const runs = c.pango_layout_get_iter(self.layout).?;
        defer c.pango_layout_iter_free(runs);
        while (true) {
            const run = c.pango_layout_iter_get_run_readonly(runs);
            if (run != null) cut = @max(cut, @as(usize, @intCast(run.*.item.*.offset)));
            if (c.pango_layout_iter_next_run(runs) == 0) return cut;
        }
    }

    pub fn holds(self: *const Line, text: []const u8) bool {
        return std.mem.eql(u8, std.mem.span(c.pango_layout_get_text(self.layout)), text);
    }

    /// Forgets everything that follows from the text and the font.
    fn dropShaped(self: *Line) void {
        self.dropMasks();
        if (self.letters) |*letters| letters.deinit(std.heap.c_allocator);
        self.letters = null;
        self.left_to_right = null;
    }

    fn dropMasks(self: *Line) void {
        if (self.glyphs) |glyphs| glyphs.mask.deinit();
        self.glyphs = null;
        self.dropShadow();
    }

    fn dropShadow(self: *Line) void {
        if (self.shadow) |shadow| shadow.mask.deinit();
        self.shadow = null;
    }

    /// Rendering text costs far more than composing it, so it happens once per text, font
    /// and scale. The mask covers at least the ink within `seen`, a box in buffer pixels
    /// from the layout's origin; a line that fits a mask is all there.
    pub fn glyphMask(self: *Line, scale: f64, seen: blit.Box) blit.Mask {
        if (self.glyphs) |glyphs| {
            if (glyphs.scale == scale and covers(glyphs.mask, seen.intersect(glyphs.whole))) return glyphs.mask;
        }
        self.dropMasks();
        const whole = self.inkBox(scale);
        const box = window(whole, seen);
        const columns: u32 = @intCast(box.right - box.left);
        const stride: u32 = @intCast(c.cairo_format_stride_for_width(c.CAIRO_FORMAT_A8, @intCast(columns)));
        var mask: blit.Mask = .init(columns, @intCast(box.bottom - box.top), stride);
        mask.x = box.left;
        mask.y = box.top;
        const surface = c.cairo_image_surface_create_for_data(mask.pixels.ptr, c.CAIRO_FORMAT_A8, @intCast(columns), @intCast(mask.height), @intCast(stride)).?;
        defer c.cairo_surface_destroy(surface);
        const cr = c.cairo_create(surface).?;
        defer c.cairo_destroy(cr);
        c.cairo_translate(cr, @floatFromInt(-box.left), @floatFromInt(-box.top));
        c.cairo_scale(cr, scale, scale);
        glyph_ink.draw(cr, self.layout, mask);
        c.cairo_surface_flush(surface);
        self.glyphs = .{ .mask = mask, .whole = whole, .scale = scale };
        return mask;
    }

    /// Where the ink is, with a pixel around for antialiasing.
    fn inkBox(self: *const Line, scale: f64) blit.Box {
        var ink: c.PangoRectangle = undefined;
        c.pango_layout_get_extents(self.layout, &ink, null);
        return .{
            .left = @intFromFloat(@floor(pixels(ink.x) * scale) - 1),
            .top = @intFromFloat(@floor(pixels(ink.y) * scale) - 1),
            .right = @intFromFloat(@ceil((pixels(ink.x) + pixels(ink.width)) * scale) + 1),
            .bottom = @intFromFloat(@ceil((pixels(ink.y) + pixels(ink.height)) * scale) + 1),
        };
    }

    /// The coverage of the shadow the glyphs cast, placed like `glyphMask`.
    pub fn shadowMask(self: *Line, shadow: tokens.Shadow, scale: f64, seen: blit.Box) blit.Mask {
        const room = shadows.reach(shadow, scale);
        // The shadow of ink just outside falls inside.
        const reach: i32 = @intCast(room);
        const glyphs = self.glyphMask(scale, .{ .left = seen.left -| reach, .top = seen.top -| reach, .right = seen.right +| reach, .bottom = seen.bottom +| reach });
        if (self.shadow) |cast| {
            if (cast.scale == scale and std.meta.eql(cast.shadow, shadow)) return cast.mask;
        }
        self.dropShadow();
        var padded: blit.Mask = .init(glyphs.width + 2 * room, glyphs.height + 2 * room, glyphs.width + 2 * room);
        defer padded.deinit();
        for (0..glyphs.height) |y| @memcpy(padded.row(y + room)[room..][0..glyphs.width], glyphs.row(y));
        var mask = shadows.cast(padded, shadow, scale);
        mask.x = glyphs.x - @as(i32, @intCast(room));
        mask.y = glyphs.y - @as(i32, @intCast(room));
        self.shadow = .{ .mask = mask, .shadow = shadow, .scale = scale };
        return mask;
    }

    fn hasFont(self: *Line, font: Font) bool {
        const current = c.pango_layout_get_font_description(self.layout) orelse return false;
        return self.size == font.size and self.tracking == font.tracking and
            c.pango_font_description_get_weight(current) == font.weight and
            std.mem.eql(u8, std.mem.span(c.pango_font_description_get_family(current)), font.family);
    }

    fn setFont(self: *Line, font: Font) void {
        const description = c.pango_font_description_new().?;
        defer c.pango_font_description_free(description);
        const name = c.g_strndup(font.family.ptr, font.family.len);
        defer c.g_free(name);
        c.pango_font_description_set_family(description, name);
        c.pango_font_description_set_absolute_size(description, font.size * unit);
        c.pango_font_description_set_weight(description, font.weight);
        self.dropShaped();
        self.size = font.size;
        self.tracking = font.tracking;
        c.pango_layout_set_font_description(self.layout, description);
        const attributes = c.pango_attr_list_new().?;
        defer c.pango_attr_list_unref(attributes);
        c.pango_attr_list_insert(attributes, c.pango_attr_letter_spacing_new(@round(font.tracking * unit)));
        c.pango_layout_set_attributes(self.layout, attributes);

        const metrics = c.pango_context_get_metrics(c.pango_layout_get_context(self.layout), description, null).?;
        defer c.pango_font_metrics_unref(metrics);
        self.ascent = pixels(c.pango_font_metrics_get_ascent(metrics));
        self.descent = pixels(c.pango_font_metrics_get_descent(metrics));
    }

    /// Of the baseline below the layout's origin.
    pub fn baseline(self: *const Line) f64 {
        return pixels(c.pango_layout_get_baseline(self.layout));
    }

    pub fn isRightToLeft(self: *const Line) bool {
        const row = c.pango_layout_get_line_readonly(self.layout, 0).?;
        return c.pango_layout_line_get_resolved_direction(row) == c.PANGO_DIRECTION_RTL;
    }

    pub fn width(self: *const Line) f64 {
        var w: c_int = 0;
        c.pango_layout_get_size(self.layout, &w, null);
        return @ceil(pixels(w));
    }

    /// From the layout's origin to where its ink begins, and how wide the ink is. A
    /// full-width bracket at an end is half blank, which `width` counts.
    pub fn inkSpan(self: *const Line) struct { left: f64, width: f64 } {
        var drawn: c.PangoRectangle = undefined;
        c.pango_layout_get_extents(self.layout, &drawn, null);
        return .{ .left = pixels(drawn.x), .width = pixels(drawn.width) };
    }

    /// The sung stretches, and the x the singing has reached.
    pub const Progress = struct {
        spans: []const Span,
        head: f64,
    };

    /// `buffer` receives the stretches, those that touch joined into one.
    pub fn progress(self: *Line, sung: types.Sung, buffer: []Span) Progress {
        const rtl = self.isRightToLeft();
        const fraction = std.math.clamp(sung.fraction, 0, 1);
        const text = std.mem.span(c.pango_layout_get_text(self.layout));
        var found: Spans = .{ .buffer = buffer };
        // A line timed as a whole: its width says how far the singing is.
        if (sung.from == 0 and sung.to >= text.len and self.goesLeftToRight()) {
            var width_units: c_int = 0;
            c.pango_layout_get_size(self.layout, &width_units, null);
            const head = pixels(width_units) * fraction;
            if (head > 0) found.add(0, head);
            return .{ .spans = found.slice(), .head = head };
        }

        const letters = self.positions();
        const first = std.sort.partitionPoint(Letter, letters, sung.from, startsBefore);
        const end = std.sort.partitionPoint(Letter, letters, sung.to, startsBefore);
        var left = std.math.inf(f64);
        var right: f64 = 0;
        for (letters[0..first]) |letter| {
            const from = @min(letter.start, letter.start + letter.width);
            const to = @max(letter.start, letter.start + letter.width);
            left = @min(left, from);
            right = @max(right, to);
            found.add(from, to);
        }
        var head: f64 = if (first == 0) (if (rtl) self.width() else 0) else if (rtl) left else right;

        const word = letters[first..@max(first, end)];
        var total: f64 = 0;
        for (word, 0..) |letter, i| {
            if (!repeats(word, i)) total += @abs(letter.width);
        }
        var remaining = total * fraction;
        for (word, 0..) |letter, i| {
            if (remaining <= 0) break;
            if (repeats(word, i)) continue;
            const taken = @min(remaining, @abs(letter.width));
            head = letter.start + std.math.copysign(taken, letter.width);
            found.add(@min(letter.start, head), @max(letter.start, head));
            remaining -= taken;
        }
        return .{ .spans = found.slice(), .head = head };
    }

    /// The characters in the order of the text. Pango divides a ligature's width among its graphemes.
    fn positions(self: *Line) []const Letter {
        if (self.letters) |letters| return letters.items;
        const text = std.mem.span(c.pango_layout_get_text(self.layout));
        var letters: std.ArrayList(Letter) = .empty;
        var index: usize = 0;
        while (index < text.len) : (index += std.unicode.utf8ByteSequenceLength(text[index]) catch unreachable) {
            var rect: c.PangoRectangle = undefined;
            c.pango_layout_index_to_pos(self.layout, @intCast(index), &rect);
            const letter: Letter = .{ .index = index, .start = pixels(rect.x), .width = pixels(rect.width) };
            letters.append(std.heap.c_allocator, letter) catch @panic("out of memory");
        }
        self.letters = letters;
        return letters.items;
    }

    fn goesLeftToRight(self: *Line) bool {
        if (self.left_to_right) |known| return known;
        const runs = c.pango_layout_get_iter(self.layout).?;
        defer c.pango_layout_iter_free(runs);
        var result = true;
        while (true) {
            const run = c.pango_layout_iter_get_run_readonly(runs);
            // An odd embedding level runs right to left.
            if (run != null and run.*.item.*.analysis.level % 2 != 0) result = false;
            if (c.pango_layout_iter_next_run(runs) == 0) break;
        }
        self.left_to_right = result;
        return result;
    }
};

/// Stretches gathered into a buffer of fixed size. What does not fit is left out, which
/// takes hundreds of changes of direction in one line.
const Spans = struct {
    buffer: []Span,
    len: usize = 0,

    fn add(self: *Spans, left: f64, right: f64) void {
        if (self.len > 0) {
            const last = &self.buffer[self.len - 1];
            if (left <= last.right and right >= last.left) {
                last.left = @min(last.left, left);
                last.right = @max(last.right, right);
                return;
            }
        }
        if (self.len == self.buffer.len) return;
        self.buffer[self.len] = .{ .left = left, .right = right };
        self.len += 1;
    }

    fn slice(self: Spans) []const Span {
        return self.buffer[0..self.len];
    }
};

/// The later characters of a grapheme report the grapheme's place again.
fn repeats(letters: []const Letter, i: usize) bool {
    return i > 0 and letters[i - 1].start == letters[i].start;
}

fn startsBefore(index: usize, letter: Letter) bool {
    return letter.index < index;
}

/// Whether the mask has all of `box`, which lies within the ink.
fn covers(mask: blit.Mask, box: blit.Box) bool {
    if (box.left >= box.right or box.top >= box.bottom) return true;
    return box.left >= mask.x and box.right <= mask.x + @as(i32, @intCast(mask.width)) and
        box.top >= mask.y and box.bottom <= mask.y + @as(i32, @intCast(mask.height));
}

/// The part of the ink a mask is made of: all of it where Cairo can hold that, else what
/// is seen and as much again on either side, so scrolling renders only now and then.
fn window(whole: blit.Box, seen: blit.Box) blit.Box {
    const limit = tokens.mask_width_max;
    var box = whole;
    box.bottom = @min(box.bottom, box.top +| limit);
    if (whole.right - whole.left <= limit) return box;
    const view = seen.intersect(whole);
    const shown = @max(view.right - view.left, 0);
    const extra = @max(@min(shown, @divFloor(limit - shown, 2)), 0);
    // An even number of columns along, or the shadow's half resolution would shift.
    box.left = whole.left + @divFloor(@max(view.left - extra - whole.left, 0), 2) * 2;
    box.right = @min(whole.right, @max(view.right +| extra, box.left + 1), box.left + limit);
    return box;
}

fn pixels(value: c_int) f64 {
    return @as(f64, @floatFromInt(value)) / unit;
}

/// How far a line `text_width` wide has moved left inside a view `view` wide.
pub fn scrollOffset(head: f64, text_width: f64, view: f64) f64 {
    return std.math.clamp(head - view * tokens.scroll_anchor, 0, @max(text_width - view, 0));
}

fn testLine(text: []const u8) Line {
    var line: Line = .init();
    line.set(text, testFont((types.Style{}).size));
    return line;
}

fn testFont(size: f64) Font {
    return .{ .family = "sans-serif", .size = size, .weight = c.PANGO_WEIGHT_MEDIUM, .tracking = 0 };
}

test "the sweep stops inside the word being sung" {
    var line = testLine("Morning light");
    defer line.deinit();
    var buffer: [32]Span = undefined;
    const start = line.progress(.{ .from = 8, .to = 13, .fraction = 0 }, &buffer).head;
    const half = line.progress(.{ .from = 8, .to = 13, .fraction = 0.5 }, &buffer).head;
    const end = line.progress(.{ .from = 8, .to = 13, .fraction = 1 }, &buffer).head;
    try std.testing.expectApproxEqAbs((start + end) / 2, half, 0.1);
    try std.testing.expectApproxEqAbs(line.width(), end, 1);
}

test "the sweep can stop inside a ligature" {
    // Lam and alef are always drawn as one glyph.
    var line = testLine("لا");
    defer line.deinit();
    var buffer: [8]Span = undefined;
    const lam = line.progress(.{ .from = 0, .to = 2, .fraction = 1 }, &buffer).head;
    try std.testing.expectApproxEqAbs(line.width() / 2, lam, 1);
}

test "the sweep of a long line goes as far as the singing" {
    const latin: [types.line_chars_max]u8 = @splat('a');
    const hebrew: [types.line_chars_max][2]u8 = @splat("ש".*);
    for ([_][]const u8{ &latin, @ptrCast(&hebrew) }) |text| {
        var line = testLine(text);
        defer line.deinit();
        var buffer: [tokens.spans_max]Span = undefined;
        const rtl = line.isRightToLeft();
        const head = line.progress(.{ .to = text.len, .fraction = 0.9 }, &buffer).head;
        try std.testing.expectApproxEqRel(line.width() * @as(f64, if (rtl) 0.1 else 0.9), head, 0.01);
        // As one word late in the line, of a word-timed one.
        const half = text.len / 2;
        const late = line.progress(.{ .from = half, .to = text.len, .fraction = 0.8 }, &buffer).head;
        try std.testing.expectApproxEqRel(line.width() * @as(f64, if (rtl) 0.1 else 0.9), late, 0.01);
    }
}

test "right-to-left text fills from the right" {
    var line = testLine("שלום עולם");
    defer line.deinit();
    var buffer: [32]Span = undefined;
    try std.testing.expectEqual(line.width(), line.progress(.{}, &buffer).head);
    const half = line.progress(.{ .from = 0, .to = 8, .fraction = 0.5 }, &buffer);
    var right: f64 = 0;
    for (half.spans) |span| right = @max(right, span.right);
    try std.testing.expectApproxEqAbs(line.width(), right, 1);
    try std.testing.expect(half.head > line.width() / 2 and half.head < line.width());
    // Words already sung stay on the right of the one being sung.
    const second = line.progress(.{ .from = 9, .to = 17, .fraction = 0 }, &buffer);
    try std.testing.expect(second.head < line.width() * 0.7 and second.spans[0].right > line.width() - 1);
}

test "a combining mark does not count twice" {
    var line = testLine("e\u{301}e");
    defer line.deinit();
    var buffer: [8]Span = undefined;
    const half = line.progress(.{ .from = 0, .to = 4, .fraction = 0.5 }, &buffer).head;
    try std.testing.expectApproxEqAbs(line.width() / 2, half, 1);
}

test "a long line scrolls with the singing and stops at its ends" {
    try std.testing.expectEqual(0, scrollOffset(10, 1000, 200));
    try std.testing.expectEqual(400, scrollOffset(500, 1000, 200));
    try std.testing.expectEqual(800, scrollOffset(990, 1000, 200));
    try std.testing.expectEqual(0, scrollOffset(100, 150, 200));
}

test "the layout is shaped again only for new text or a new font" {
    var line = testLine("one");
    defer line.deinit();
    const serial = c.pango_layout_get_serial(line.layout);
    line.set("one", testFont((types.Style{}).size));
    try std.testing.expectEqual(serial, c.pango_layout_get_serial(line.layout));
    // A fractional size, as a translation has, is not shaped again either.
    line.set("one", testFont(19.8));
    const fractional = c.pango_layout_get_serial(line.layout);
    line.set("one", testFont(19.8));
    try std.testing.expectEqual(fractional, c.pango_layout_get_serial(line.layout));
    const narrow = line.width();
    line.set("one two", testFont(19.8));
    try std.testing.expect(line.width() > narrow);
    const before = line.ascent;
    line.set("one two", testFont(60));
    try std.testing.expect(line.ascent > before);
}

test "letters are tracked apart" {
    var line = testLine("moonlight");
    defer line.deinit();
    const close = line.width();
    var font = testFont((types.Style{}).size);
    font.tracking = 4;
    line.set("moonlight", font);
    try std.testing.expectApproxEqAbs(close + 9 * 4, line.width(), 5);
}

test "the masks are made once until the text, the scale or the shadow changes" {
    var line = testLine("moonlight");
    defer line.deinit();
    const shadow: tokens.Shadow = .{ .rgb = 0, .layers = .{ .{ .y = 1, .sigma = 3, .alpha = 0.5 }, .{ .y = 0, .sigma = 1, .alpha = 0 } } };
    var other = shadow;
    other.layers[0].alpha = 0.7;
    const all: blit.Box = .{ .left = std.math.minInt(i32), .top = std.math.minInt(i32), .right = std.math.maxInt(i32), .bottom = std.math.maxInt(i32) };
    const first = line.shadowMask(shadow, 1, all).pixels.ptr;
    const glyphs = line.glyphs.?.mask.pixels.ptr;
    try std.testing.expectEqual(first, line.shadowMask(shadow, 1, all).pixels.ptr);
    try std.testing.expectEqual(glyphs, line.glyphMask(1, all).pixels.ptr);
    _ = line.shadowMask(other, 1, all);
    try std.testing.expectEqual(0.7, line.shadow.?.shadow.layers[0].alpha);
    try std.testing.expectEqual(glyphs, line.glyphs.?.mask.pixels.ptr);
    _ = line.shadowMask(other, 2, all);
    try std.testing.expectEqual(2, line.glyphs.?.scale);
    try std.testing.expectEqual(2, line.shadow.?.scale);
    line.set("moonrise", testFont(32));
    try std.testing.expectEqual(null, line.glyphs);
    try std.testing.expectEqual(null, line.shadow);
}
