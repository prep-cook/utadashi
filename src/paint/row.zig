//! Composes one row of a card: a line's shadow and glyphs, scrolled and faded where it
//! is cut, with the sweep of the singing.

const std = @import("std");
const tokens = @import("tokens.zig");
const blit = @import("blit.zig");
const text_line = @import("line.zig");

const Span = text_line.Span;

/// A stretch text shows in, fading over its ends. A fade of 0 leaves that end alone.
pub const Window = struct {
    left: f64,
    right: f64,
    fade_left: f64 = 0,
    fade_right: f64 = 0,

    fn visible(self: Window, x: f64) f64 {
        var result: f64 = 1;
        if (self.fade_left > 0) result *= std.math.clamp((x - self.left) / self.fade_left, 0, 1);
        if (self.fade_right > 0) result *= std.math.clamp((self.right - x) / self.fade_right, 0, 1);
        return result;
    }
};

/// The sung stretches of a line and the gradient along them, from the reading start.
pub const Sweep = struct {
    spans: []const Span,
    head: f64,
    /// Half the width of the soft edge at `head`.
    half: f64,
    right_to_left: bool,
    text_width: f64,
    accent: u24,
    tint: u24,
    /// The ends of all spans together.
    low: f64,
    high: f64,

    /// Joins touching spans in `spans`. Null when nothing is sung.
    pub fn init(spans: []Span, head: f64, text_width: f64, right_to_left: bool, accent: u24, tint: u24, pixel: f64) ?Sweep {
        if (spans.len == 0) return null;
        std.mem.sort(Span, spans, {}, struct {
            fn before(_: void, a: Span, b: Span) bool {
                return a.left < b.left;
            }
        }.before);
        var count: usize = 1;
        for (spans[1..]) |span| {
            const last = &spans[count - 1];
            if (span.left <= last.right + pixel) {
                last.right = @max(last.right, span.right);
            } else {
                spans[count] = span;
                count += 1;
            }
        }
        return .{
            .spans = spans[0..count],
            .head = head,
            .half = @max(text_width * tokens.sung_edge, pixel) / 2,
            .right_to_left = right_to_left,
            .text_width = text_width,
            .accent = accent,
            .tint = tint,
            .low = spans[0].left,
            .high = spans[count - 1].right,
        };
    }

    /// How much of the column at `x`, from the text's left, is sung.
    fn coverage(self: Sweep, x: f64) f64 {
        var result: f64 = 0;
        for (self.spans) |span| {
            // Ink reaches past the ends of the text, and is coloured with them.
            const open_left = span.left < 1;
            const open_right = span.right > self.text_width - 1;
            var left: f64 = if (open_left) -std.math.inf(f64) else span.left;
            var right: f64 = if (open_right) std.math.inf(f64) else span.right;
            var soft: f64 = 1;
            if (!self.right_to_left and !open_right and @abs(span.right - self.head) < 1) {
                soft = std.math.clamp((span.right + self.half - x) / (2 * self.half), 0, 1);
                right = std.math.inf(f64);
            }
            if (self.right_to_left and !open_left and @abs(span.left - self.head) < 1) {
                soft = std.math.clamp((x - span.left + self.half) / (2 * self.half), 0, 1);
                left = -std.math.inf(f64);
            }
            if (x >= left and x < right) result = @max(result, soft);
        }
        return result;
    }

    fn color(self: Sweep, x: f64) u24 {
        const from_start = if (self.right_to_left) self.high - x else x - self.low;
        const along = std.math.clamp(from_start / @max(self.high - self.low, 1), 0, 1);
        return tokens.mix(self.accent, self.tint, along);
    }
};

/// What a row is painted with.
pub const Ink = struct {
    color: tokens.Color,
    shadow: ?tokens.Shadow,
    sweep: ?Sweep = null,
    /// Of the whole row, for a line change.
    alpha: f64 = 1,
};

/// Where a row goes. Lengths are logical pixels.
pub const Place = struct {
    /// The stretch text is centred in, and scrolls within when it is wider.
    view: Span,
    /// Set while a card narrower than the line's own cuts its ends.
    cut: ?Window = null,
    top: f64,
    height: f64,
    /// Nothing is painted outside this.
    card: blit.Box,
    /// How far through the text the reading is, 0 to 1, which a long line scrolls with.
    reading: f64 = 0,
    /// The reading is on the move, and a long line scrolls between pixels with it.
    moving: bool = false,
    /// Width of the fade where a long line is cut.
    fade: f64,
};

/// The colour of each column of a row.
const Columns = struct {
    scale: f64,
    /// The text's left edge.
    origin: f64,
    own: ?Window,
    cut: ?Window,
    color: tokens.Color,
    alpha: f64,
    sweep: ?Sweep,
    /// The last pixel of an unsung column and its opacity. Most columns of a row share
    /// it, and working it out thousands of times would cost more than the compositing.
    plain: u32 = 0,
    plain_alpha: f64 = -1,

    /// Sets what the columns are painted with until the next call.
    fn paint(self: *Columns, color: tokens.Color, sweep: ?Sweep) void {
        self.color = color;
        self.sweep = sweep;
        self.plain_alpha = -1;
    }

    pub fn at(self: *Columns, column: i32) u32 {
        const x = (@as(f64, @floatFromInt(column)) + 1.0 / 2.0) / self.scale;
        var alpha = self.alpha;
        if (self.own) |window| alpha *= window.visible(x);
        if (self.cut) |window| alpha *= window.visible(x);
        if (self.sweep) |sweep| {
            const sung = sweep.coverage(x - self.origin);
            if (sung > 0) {
                const rgb = tokens.mix(self.color.rgb, sweep.color(x - self.origin), sung);
                return blit.premultiplied(rgb, std.math.lerp(self.color.alpha, 1, sung) * alpha);
            }
        }
        if (alpha != self.plain_alpha) {
            self.plain_alpha = alpha;
            self.plain = blit.premultiplied(self.color.rgb, self.color.alpha * alpha);
        }
        return self.plain;
    }
};

pub fn draw(target: blit.Target, scale: f64, line: *text_line.Line, place: Place, ink: Ink) void {
    if (ink.alpha <= 0) return;
    const width = line.width();
    const view = place.view.right - place.view.left;
    const overflows = width > view;
    const head = if (line.isRightToLeft()) (1 - place.reading) * width else place.reading * width;
    const offset = text_line.scrollOffset(head, width, view);
    // A line that fits is centred. Text stands on whole buffer pixels, so that the masks
    // are not resampled, and a line that scrolls comes to rest on them at either end.
    const rest = @round((if (overflows) place.view.left else place.view.left + @floor((view - width) / 2)) * scale);
    const scrolled = if (overflows) offset / (width - view) * @round((width - view) * scale) else 0;
    const origin = rest - if (place.moving) scrolled else @round(scrolled);
    const x: i32 = @floor(origin);
    const part = blit.share(origin - @floor(origin));
    const baseline = place.top + (place.height - line.ascent - line.descent) / 2 + line.ascent;
    const y: i32 = @round((baseline - line.baseline()) * scale);

    var own: ?Window = null;
    if (overflows) {
        const fade = @min(place.fade, view / 2);
        own = .{
            .left = place.view.left,
            .right = place.view.right,
            .fade_left = if (offset > 0) fade else 0,
            .fade_right = if (offset < width - view) fade else 0,
        };
    }
    var columns: Columns = .{
        .scale = scale,
        .origin = origin / scale,
        .own = own,
        .cut = place.cut,
        .color = .{ .rgb = 0 },
        .alpha = ink.alpha,
        .sweep = null,
    };
    // The card, from the text's origin: nothing else of a long line has to be rendered.
    const seen: blit.Box = .{ .left = place.card.left - x - 1, .top = place.card.top - y, .right = place.card.right - x, .bottom = place.card.bottom - y };
    if (ink.shadow) |shadow| {
        columns.paint(.{ .rgb = shadow.rgb }, null);
        blit.composite(target, line.shadowMask(shadow, scale, seen), x, part, y, place.card, &columns);
    }
    columns.paint(ink.color, ink.sweep);
    blit.composite(target, line.glyphMask(scale, seen), x, part, y, place.card, &columns);
}

test "the sweep colours what is sung, softly at its head, and past the ends of the text" {
    var one = [_]Span{.{ .left = 0, .right = 40 }};
    const sweep = Sweep.init(&one, 40, 100, false, 0x000000, 0x0000ff, 0.5).?;
    try std.testing.expectEqual(1, sweep.coverage(-5));
    try std.testing.expectEqual(1, sweep.coverage(38.9));
    try std.testing.expectEqual(0.5, sweep.coverage(40));
    try std.testing.expectEqual(0, sweep.coverage(41));
    try std.testing.expectEqual(0x000000, sweep.color(0));
    try std.testing.expectEqual(0x0000ff, sweep.color(40));
    var whole = [_]Span{ .{ .left = 60, .right = 100 }, .{ .left = 0, .right = 60 } };
    const full = Sweep.init(&whole, 100, 100, false, 0, 0, 0.5).?;
    try std.testing.expectEqual(1, full.spans.len);
    try std.testing.expectEqual(1, full.coverage(105));
    var none = [_]Span{};
    try std.testing.expectEqual(null, Sweep.init(&none, 0, 100, false, 0, 0, 0.5));
}

test "right-to-left text is soft at its left and starts its gradient at the right" {
    var one = [_]Span{.{ .left = 60, .right = 100 }};
    const sweep = Sweep.init(&one, 60, 100, true, 0x000000, 0x0000ff, 0.5).?;
    try std.testing.expectEqual(0.5, sweep.coverage(60));
    try std.testing.expectEqual(0, sweep.coverage(58));
    try std.testing.expectEqual(1, sweep.coverage(105));
    try std.testing.expectEqual(0x000000, sweep.color(100));
    try std.testing.expectEqual(0x0000ff, sweep.color(60));
}
