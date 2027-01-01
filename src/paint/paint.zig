//! Draws one panel frame: the card with its rows, and the control bar.

const std = @import("std");
const c = @import("c");
const types = @import("types");
const tokens = @import("tokens.zig");
const blit = @import("blit.zig");
const glass = @import("glass.zig");
const row = @import("row.zig");
const bar = @import("bar.zig");
const text_line = @import("line.zig");
const motion = @import("motion.zig");
const spots_file = @import("spots.zig");

pub const Buttons = bar.Buttons;
pub const Rect = bar.Rect;
pub const Shape = bar.Shape;
pub const progress = motion.progress;
pub const Spots = spots_file.Spots;
pub const Cards = spots_file.Cards;
pub const bar_room = spots_file.bar_room;
pub const Menu = @import("menu.zig").Menu;
pub const Lines = @import("lines.zig").Lines;
pub const Label = @import("menu.zig").Label;
pub const labelBeside = @import("menu.zig").beside;
/// Between the bar and what stands beside it: a label or the menu.
pub const label_gap = tokens.label_gap;
/// How wide the bar is, or the lone lock of a locked panel.
pub const barWidth = bar.width;
pub const bar_fade_ms = tokens.bar_fade_ms;
/// The side of a button.
pub const button_size = tokens.button;

/// What the compositor should blur behind: the card, and the bar while it shows.
pub const Blur = struct { card: ?Shape = null, bar: ?Shape = null };

/// Buttons to hit test on the surface.
pub fn buttons(panel: types.Panel, spots: Spots) Buttons {
    return bar.buttons(spots.bar, panel);
}

/// Where the bar, or the lone lock of a locked panel, goes on the surface, showing or not.
pub fn barArea(panel: types.Panel, spots: Spots) ?Shape {
    return bar.area(spots.bar, panel);
}

/// The shapes to blur on the surface.
pub fn blurShapes(panel: types.Panel, spots: Spots) Blur {
    if (panel.style.material == .clear) return .{};
    var result: Blur = .{ .bar = bar.shape(spots.bar, panel) };
    if (tokens.Palette.of(panel.style, panel.blurred).card.alpha > 0) {
        const card = spots.cardAt(panel.change);
        const metrics: tokens.Metrics = .of(panel.style);
        result.card = .{ .x = card.x, .y = card.y, .width = card.width, .height = card.height, .radius = metrics.radius };
    }
    return result;
}

/// One card's content as it was last prepared, with its layouts.
const Shown = struct {
    line: text_line.Line,
    translation: text_line.Line,
    /// The previous and the next line.
    before: text_line.Line,
    after: text_line.Line,
    /// The card keeps their rows.
    context: bool = false,
    /// Of what those rows were last fitted to.
    context_fitted: ?u64 = null,
    /// What it was set from.
    kind: std.meta.Tag(types.Panel.Content) = .status,
    /// The card keeps a row under the line.
    translated: bool = false,
    /// That row has nothing in it.
    blank: bool = false,
    /// Which status or song it holds.
    source: u64 = 0,
    /// Of what the rows were last fitted to; null while they hold a lyric.
    fitted: ?u64 = null,
    /// The width kept for the rows of a status or a song.
    held: f64 = 0,
    /// `Panel.min_width`.
    min_width: f64 = 0,
    sung: types.Sung = .{},
    /// False until there is content.
    live: bool = false,

    fn init() Shown {
        return .{ .line = .init(), .translation = .init(), .before = .init(), .after = .init() };
    }

    fn deinit(self: *Shown) void {
        self.line.deinit();
        self.translation.deinit();
        self.before.deinit();
        self.after.deinit();
    }

    /// Whether it was last set from this content, a countdown in it aside.
    fn holds(self: *const Shown, content: types.Panel.Content) bool {
        if (self.kind != content) return false;
        return switch (content) {
            .lyric => |lyric| self.line.holds(lyric.text),
            .status, .song => self.source == sourceOf(content),
        };
    }

    fn sourceOf(content: types.Panel.Content) u64 {
        var hash: std.hash.Wyhash = .init(0);
        const rows: [2]?types.Panel.Status = switch (content) {
            .lyric => unreachable,
            .status => |status| .{ status, null },
            .song => |card| .{ card.title, card.below },
        };
        for (rows) |one| {
            const status = one orelse continue;
            hash.update(status.text);
            hash.update("\x00");
            if (status.widest == null) hash.update(status.tail);
            hash.update("\x00");
        }
        return hash.final();
    }

    /// The rows of a status or a song are kept within `room`, the widest a card's content may be.
    fn set(self: *Shown, panel: types.Panel, metrics: tokens.Metrics, room: f64) void {
        const family = panel.style.font;
        const lyric_font: text_line.Font = .{ .family = family, .size = metrics.lyric, .weight = c.PANGO_WEIGHT_MEDIUM, .tracking = metrics.lyric_tracking };
        const small: text_line.Font = .{ .family = family, .size = metrics.translation, .weight = c.PANGO_WEIGHT_NORMAL, .tracking = metrics.translation_tracking };
        self.kind = panel.content;
        self.min_width = panel.min_width;
        self.live = true;
        self.context = panel.context != null;
        if (panel.context) |context| self.setContext(context, family, metrics, room);
        if (panel.content == .lyric) {
            const lyric = panel.content.lyric;
            self.fitted = null;
            self.held = 0;
            self.line.set(lyric.text, lyric_font);
            if (lyric.translation) |translation| self.translation.set(translation, small);
            self.translated = lyric.translation != null;
            self.blank = self.translated and lyric.translation.?.len == 0;
            self.sung = lyric.sung;
            return;
        }
        self.source = sourceOf(panel.content);
        self.sung = if (panel.content == .status and panel.content.status.told) .{ .to = panel.content.status.text.len, .fraction = 1 } else .{};
        self.translated = keepsTranslation(panel.content);
        self.blank = self.translated and switch (panel.content) {
            .lyric => unreachable,
            .status => true,
            .song => |card| card.below.?.text.len == 0 and card.below.?.tail.len == 0,
        };
        // Cutting a text takes several shapings, so only when something it depends on changes.
        var hash: std.hash.Wyhash = .init(self.source);
        hash.update(std.mem.asBytes(&room));
        hash.update(std.mem.asBytes(&metrics.lyric));
        hash.update(family);
        switch (panel.content) {
            .lyric => unreachable,
            .status => |status| hash.update(status.tail),
            .song => |card| {
                hash.update(card.title.tail);
                if (card.below) |below| hash.update(below.tail);
            },
        }
        const fitted = hash.final();
        if (self.fitted == fitted) return;
        self.fitted = fitted;
        switch (panel.content) {
            .lyric => unreachable,
            .status => |status| self.held = self.line.setStatus(status, .{ .family = family, .size = metrics.status, .weight = c.PANGO_WEIGHT_NORMAL, .tracking = 0 }, room),
            .song => |card| {
                self.held = self.line.setStatus(card.title, lyric_font, room);
                if (card.below) |below| self.held = @max(self.held, self.translation.setStatus(below, small, room));
            },
        }
    }

    /// The rows are cut where they are wider than the widest card holds, never scrolled.
    fn setContext(self: *Shown, context: types.Panel.Context, family: []const u8, metrics: tokens.Metrics, room: f64) void {
        // A card is an even number of pixels wide.
        const most = room - @mod(room, 2);
        var hash: std.hash.Wyhash = .init(0);
        hash.update(context.previous);
        hash.update("\x00");
        hash.update(context.next);
        hash.update("\x00");
        hash.update(family);
        hash.update(std.mem.asBytes(&metrics.context));
        hash.update(std.mem.asBytes(&most));
        const fitted = hash.final();
        if (self.context_fitted == fitted) return;
        self.context_fitted = fitted;
        const font: text_line.Font = .{ .family = family, .size = metrics.context, .weight = c.PANGO_WEIGHT_NORMAL, .tracking = metrics.context_tracking };
        _ = self.before.setStatus(.{ .text = context.previous }, font, most);
        _ = self.after.setStatus(.{ .text = context.next }, font, most);
    }

    /// In whole logical pixels.
    fn cardSize(self: *const Shown, metrics: tokens.Metrics, available: f64) types.Size {
        return .{ .width = @trunc(self.cardWidth(metrics, available)), .height = @trunc(rowsHeight(metrics, self.context, self.translated)) };
    }

    /// Logical width of a card that fits the content and `Panel.min_width`, at most
    /// `available`. A card is never narrower than the two ends of its shadow.
    fn cardWidth(self: *const Shown, metrics: tokens.Metrics, available: f64) f64 {
        var content = @max(self.line.width(), self.held);
        if (self.translated and !self.blank) content = @max(content, self.translation.width());
        if (self.context) content = @max(content, self.before.width(), self.after.width());
        const wanted = @min(2 * @ceil(@max(content + 2 * metrics.pad_x, self.min_width) / 2), 2 * @floor(available / 2));
        return @max(2 * @ceil(leastCard(metrics) / 2), wanted);
    }
};

/// The two corners of a card and the two ends of its shadow.
fn leastCard(metrics: tokens.Metrics) f64 {
    return 2 * (metrics.radius + tokens.margin_x) + 1;
}

/// The `max_width` of `Painter.prepare` on an output `output` wide. The card gets the chosen
/// part of it, but never so little that no text fits beside its padding or `leastCard` does
/// not, and never more than the output. The room for the shadow at either side is added: those
/// margins may reach past the edges of the output.
pub fn widest(style: types.Style, output: u32) u32 {
    const metrics: tokens.Metrics = .of(style);
    const chosen: f64 = @round(@as(f32, @floatFromInt(output)) * style.width);
    const least = @ceil(@max(2 * metrics.pad_x + tokens.least_text_letters * metrics.lyric, leastCard(metrics)));
    const card: u32 = @trunc(@min(@max(chosen, least), @as(f64, @floatFromInt(output))));
    return card + 2 * tokens.margin_x;
}

/// `translated` is for a translation row or the room of one.
fn rowsHeight(metrics: tokens.Metrics, context: bool, translated: bool) f64 {
    if (context) return contextCardHeight(metrics, translated);
    if (!translated) return metrics.lyric_row + 2 * metrics.pad_single;
    return metrics.pad_top + metrics.lyric_row + metrics.translation_row + metrics.pad_bottom;
}

/// Whether the card has a translation row or the room of one.
fn keepsTranslation(content: types.Panel.Content) bool {
    return switch (content) {
        .status => |status| !status.single,
        .song => |card| card.below != null,
        .lyric => |lyric| lyric.translation != null,
    };
}

/// `translated` is for a translation row or the room of one.
fn contextCardHeight(metrics: tokens.Metrics, translated: bool) f64 {
    const around = 2 * (metrics.pad_single + metrics.context_row) + metrics.context_gap;
    return around + metrics.lyric_row + if (translated) metrics.translation_row + metrics.context_gap_translated else metrics.context_gap;
}

/// The height of the card of `panel` in whole logical pixels, known before it is prepared:
/// no text changes it.
pub fn heightOf(panel: types.Panel) u32 {
    return @trunc(rowsHeight(.of(panel.style), panel.context != null, keepsTranslation(panel.content)));
}

/// What the rows of one frame share.
const Frame = struct {
    target: blit.Target,
    scale: f64,
    /// The card as it is in this frame.
    card: Rect,
    metrics: tokens.Metrics,
    palette: tokens.Palette,

    /// `rect` in buffer pixels.
    fn box(self: Frame, rect: anytype) blit.Box {
        return .{
            .left = @round(rect.x * self.scale),
            .top = @round(rect.y * self.scale),
            .right = @round((rect.x + rect.width) * self.scale),
            .bottom = @round((rect.y + rect.height) * self.scale),
        };
    }
};

/// Owns the shaped text and what is rendered from it between frames: the current content
/// and what it replaced, so a line change renders neither again, and the glass.
pub const Painter = struct {
    current: Shown,
    previous: Shown,
    card_pane: ?glass.Pane = null,
    bar_pane: ?glass.Pane = null,
    /// `Panel.change` of the last frame.
    change: f32 = 1,
    /// How strongly the previous content showed when the line change began.
    strength: f64 = 1,

    pub fn init() Painter {
        return .{ .current = .init(), .previous = .init() };
    }

    pub fn deinit(self: *Painter) void {
        self.current.deinit();
        self.previous.deinit();
        if (self.card_pane) |pane| pane.deinit();
        if (self.bar_pane) |pane| pane.deinit();
        self.* = undefined;
    }

    /// Shapes the text for this panel, which `draw` then shows, and returns the sizes of
    /// the cards it takes. New text, or a `change` that went back, starts a line change:
    /// what was current becomes the previous content, unless a change was under way and what
    /// it began from still shows more. `max_width` is that of the card with
    /// its shadow.
    pub fn prepare(self: *Painter, panel: types.Panel, max_width: u32) Cards(types.Size) {
        const metrics: tokens.Metrics = .of(panel.style);
        if (panel.change < 1 and (panel.change < self.change or !self.current.holds(panel.content))) {
            const left = self.leavingAlpha(self.change);
            const arrived = arrivingAlpha(self.change);
            if (arrived >= left) std.mem.swap(Shown, &self.current, &self.previous);
            self.strength = @max(left, arrived);
        }
        self.change = panel.change;
        const available: f64 = @floatFromInt(max_width -| 2 * tokens.margin_x);
        self.current.set(panel, metrics, available - 2 * metrics.pad_x);
        return .{
            .card = self.current.cardSize(metrics, available),
            .leaving = if (panel.change < 1 and self.previous.live) self.previous.cardSize(metrics, available) else null,
        };
    }

    /// `prepare` for the panel on an output `output` wide, where the card is within the part of
    /// it that the style chooses. With a fixed width that part is also the least a card is,
    /// which is written to `panel`. The panel and its preview both size their cards here.
    pub fn prepareOn(self: *Painter, panel: *types.Panel, output: u32) Cards(types.Size) {
        const most = widest(panel.style, output);
        if (panel.style.fixed_width) panel.min_width = @floatFromInt(most);
        return self.prepare(panel.*, most);
    }

    fn leavingAlpha(self: *const Painter, change: f64) f64 {
        return self.strength * @max(1 - change / tokens.line_change_out, 0);
    }

    fn arrivingAlpha(change: f64) f64 {
        return @max((change - tokens.line_change_in) / (1 - tokens.line_change_in), 0);
    }

    /// Fills a canvas made for the surface of `spots` with the panel last prepared.
    pub fn draw(self: *Painter, canvas: types.Canvas, panel: types.Panel, spots: Spots) void {
        const frame: Frame = .{
            .target = .{
                .pixels = std.mem.bytesAsSlice(u32, canvas.pixels),
                .width = canvas.width,
                .height = canvas.height,
                .stride = canvas.stride / @sizeOf(u32),
            },
            .scale = canvas.scale,
            .card = spots.cardAt(panel.change),
            .metrics = .of(panel.style),
            .palette = .of(panel.style, panel.blurred),
        };
        // While it moves the card's sides fall between pixels; at rest they are on them.
        self.drawGlass(frame, spots.leaving != null);
        const change: f64 = std.math.clamp(panel.change, 0, 1);
        if (spots.leaving) |old| drawRows(frame, &self.previous, old, false, self.leavingAlpha(change));
        drawRows(frame, &self.current, spots.card, panel.sweeping, arrivingAlpha(change));

        const target = c.cairo_image_surface_create_for_data(canvas.pixels.ptr, c.CAIRO_FORMAT_ARGB32, @intCast(canvas.width), @intCast(canvas.height), @intCast(canvas.stride)).?;
        defer c.cairo_surface_destroy(target);
        const cr = c.cairo_create(target).?;
        defer c.cairo_destroy(cr);
        c.cairo_scale(cr, canvas.scale, canvas.scale);
        bar.draw(cr, canvas.scale, spots.bar, panel, &self.bar_pane);
    }

    /// Writes every pixel: the card's glass and shadow, or nothing at all.
    fn drawGlass(self: *Painter, frame: Frame, moving: bool) void {
        const fill = frame.palette.card;
        if (fill.alpha <= 0) {
            for (0..frame.target.height) |line| @memset(frame.target.row(line), 0);
            return;
        }
        const box = frame.box(frame.card);
        const radius = frame.metrics.radius;
        const spec: glass.Spec = .{
            // The least card there is: the middle column stands for any width.
            .width = @round((2 * (radius + tokens.margin_x) + 1) * frame.scale),
            .height = @intCast(box.bottom - box.top),
            .radius = radius * frame.scale,
            .scale = frame.scale,
            .fill = fill,
            .finish = frame.palette.finish,
        };
        if (self.card_pane) |pane| {
            if (!std.meta.eql(pane.spec, spec)) {
                pane.deinit();
                self.card_pane = null;
            }
        }
        if (self.card_pane == null) self.card_pane = .render(spec);
        const left: f64 = if (moving) frame.card.x * frame.scale else @floatFromInt(box.left);
        const width: f64 = if (moving) frame.card.width * frame.scale else @floatFromInt(box.right - box.left);
        self.card_pane.?.cover(frame.target, left, box.top, width);
    }

    /// Draws `shown` at `alpha` where its own card rests: the rows do not ride on the moving
    /// sides. Where those are further in, the ends fade out.
    fn drawRows(frame: Frame, shown: *Shown, rest: Rect, moving: bool, alpha: f64) void {
        const metrics = frame.metrics;
        const palette = frame.palette;
        var place: row.Place = .{
            .view = .{ .left = rest.x + metrics.pad_x, .right = rest.x + rest.width - metrics.pad_x },
            .top = rest.y,
            .height = 0,
            .card = frame.box(frame.card),
            .moving = moving,
            .fade = metrics.fade,
        };
        const left = frame.card.x;
        const right = frame.card.x + frame.card.width;
        if (left > rest.x or right < rest.x + rest.width) {
            place.cut = .{
                .left = left,
                .right = right,
                .fade_left = std.math.clamp(2 * (left - rest.x), 0, metrics.fade),
                .fade_right = std.math.clamp(2 * (rest.x + rest.width - right), 0, metrics.fade),
            };
        }
        // A card with one row of text centres it, whatever rows it keeps room for; with
        // context rows that is the middle between the previous and the next line.
        place.height = if (shown.kind == .status) metrics.status_row else metrics.lyric_row;
        if (shown.context) {
            var around = place;
            around.height = metrics.context_row;
            const ink: row.Ink = .{ .color = palette.text, .shadow = palette.dim_shadow, .alpha = alpha };
            around.top = rest.y + metrics.pad_single;
            if (shown.before.width() > 0) row.draw(frame.target, frame.scale, &shown.before, around, ink);
            around.top = rest.y + rest.height - metrics.pad_single - metrics.context_row;
            if (shown.after.width() > 0) row.draw(frame.target, frame.scale, &shown.after, around, ink);
        }
        const above = if (shown.context) metrics.pad_single + metrics.context_row + metrics.context_gap else metrics.pad_top;
        place.top += if (shown.translated and !shown.blank) above else @floor((rest.height - place.height) / 2);
        if (shown.kind == .status and shown.sung.to == 0) {
            return row.draw(frame.target, frame.scale, &shown.line, place, .{ .color = palette.dim, .shadow = palette.dim_shadow, .alpha = alpha });
        }

        var buffer: [tokens.spans_max]text_line.Span = undefined;
        const singing = shown.line.progress(shown.sung, &buffer);
        const width = shown.line.width();
        const right_to_left = shown.line.isRightToLeft();
        if (width > 0) place.reading = if (right_to_left) 1 - singing.head / width else singing.head / width;
        const sweep = row.Sweep.init(buffer[0..singing.spans.len], singing.head, width, right_to_left, palette.accent, palette.tint, 1 / frame.scale);
        const color = if (shown.kind == .song) palette.title else palette.text;
        row.draw(frame.target, frame.scale, &shown.line, place, .{ .color = color, .shadow = palette.shadow, .sweep = sweep, .alpha = alpha });

        if (!shown.translated or shown.blank) return;
        place.top += place.height;
        place.height = metrics.translation_row;
        row.draw(frame.target, frame.scale, &shown.translation, place, .{ .color = palette.dim, .shadow = palette.dim_shadow, .alpha = alpha });
    }
};

test {
    _ = motion;
    _ = tokens;
    _ = blit;
    _ = glass;
    _ = row;
    _ = bar;
    _ = spots_file;
    _ = text_line;
    _ = @import("shadow.zig");
    _ = @import("menu.zig");
    _ = @import("tests.zig");
    _ = @import("scroll_tests.zig");
    _ = @import("context_tests.zig");
    _ = @import("glyphs_tests.zig");
    _ = @import("radius_tests.zig");
    _ = @import("width_tests.zig");
}
