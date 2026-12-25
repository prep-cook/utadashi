//! The list of a song's lines, for choosing the one being sung: where its rows are, and its
//! picture. It is a card of the menu's kind. Lengths are logical pixels from its corner.

const std = @import("std");
const c = @import("c");
const types = @import("types");
const tokens = @import("tokens.zig");
const menu = @import("menu.zig");
const Line = @import("line.zig").Line;
const Font = @import("line.zig").Font;
const Rect = @import("bar.zig").Rect;

pub const Lines = struct {
    /// The text of every row, of which `tokens.lines_shown` are seen at once.
    rows: []const []const u8,
    heading: []const u8,
    /// Stands at the right of the row of the line on the panel.
    mark: []const u8,
    /// As for a `menu.Menu`.
    language: [:0]const u8,

    /// What is seen of the list: the first row, the highlighted one and the one of the line
    /// on the panel, by their places among all.
    pub const View = struct { top: usize = 0, hot: ?usize = null, now: ?usize = null };

    pub const width = tokens.lines_width;
    pub const shown = tokens.lines_shown;

    /// The list alone, without its shadow.
    pub fn size(self: Lines) types.Size {
        return .{ .width = width, .height = @intCast(rowsTop() + self.seen() * tokens.menu_row + tokens.menu_padding) };
    }

    /// Where a list of `card` stands on its surface.
    pub fn place(_: Lines, card: types.Size) menu.Placed {
        return menu.placed(card);
    }

    /// How many rows are seen.
    pub fn seen(self: Lines) usize {
        return @min(self.rows.len, shown);
    }

    /// The box of the row `slot` rows below the first one seen.
    pub fn rowBox(self: Lines, slot: usize) Rect {
        const thumb: f64 = if (self.rows.len > shown) tokens.lines_thumb_room else 0;
        return .{ .x = tokens.menu_padding, .y = @floatFromInt(rowsTop() + slot * tokens.menu_row), .width = width - 2 * tokens.menu_padding - thumb, .height = tokens.menu_row };
    }

    fn rowsTop() usize {
        return tokens.menu_padding + tokens.lines_heading + 2 * tokens.menu_rule_margin + tokens.hairline;
    }

    /// Fills a canvas made for the surface of `place`.
    pub fn draw(self: Lines, canvas: types.Canvas, card: types.Size, view: View, dark: bool) void {
        const colors: tokens.MenuColors = .of(dark);
        const box = menu.boxOf(card);
        const pen: menu.Pen = .onCard(canvas, box, tokens.menu_radius, colors);
        defer pen.deinit();
        var muted = colors.text;
        muted.alpha *= tokens.lines_muted;

        var line: Line = .init();
        defer line.deinit();
        line.speak(self.language);
        line.set(self.heading, heading_font);
        pen.write(&line, box.x + tokens.menu_padding + tokens.menu_text_inset, box.y + tokens.menu_padding + tokens.lines_heading_baseline, muted);
        pen.rule(.{ .x = box.x + tokens.menu_padding, .y = box.y + tokens.menu_padding + tokens.lines_heading, .width = box.width - 2 * tokens.menu_padding, .height = 0 }, colors.rule);

        for (0..self.seen()) |slot| {
            const index = view.top + slot;
            var at = self.rowBox(slot);
            at.x += box.x;
            at.y += box.y;
            if (index == view.hot) pen.fill(at, tokens.menu_row_radius, colors.highlight);
            const left = at.x + tokens.menu_text_inset;
            var right = at.x + at.width - tokens.menu_text_inset;
            if (index == view.now) {
                line.set(self.mark, mark_font);
                pen.write(&line, right - line.width(), at.y + tokens.lines_mark_baseline, muted);
                right -= line.width() + tokens.lines_mark_gap;
            }
            _ = line.setStatus(.{ .text = self.rows[index], .tail = "" }, menu.font, right - left);
            pen.write(&line, left, at.y + tokens.menu_baseline, colors.text);
        }
        if (self.rows.len > shown) {
            var thumb = self.thumbBox(view.top);
            thumb.x += box.x;
            thumb.y += box.y;
            var color = colors.text;
            color.alpha *= tokens.lines_thumb_alpha;
            pen.fill(thumb, tokens.lines_thumb_radius, color);
        }
    }

    /// The scroll mark: as long as what is seen is of all, and as far down as `top` is.
    fn thumbBox(self: Lines, top: usize) Rect {
        const track: f64 = @floatFromInt(self.seen() * tokens.menu_row - 2 * tokens.lines_thumb_end);
        const all: f64 = @floatFromInt(self.rows.len);
        const height = @max(track * @as(f64, @floatFromInt(self.seen())) / all, tokens.lines_thumb_min);
        const part = @as(f64, @floatFromInt(top)) / @as(f64, @floatFromInt(self.rows.len - self.seen()));
        return .{ .x = width - tokens.lines_thumb_inset, .y = @as(f64, @floatFromInt(rowsTop() + tokens.lines_thumb_end)) + (track - height) * part, .width = tokens.lines_thumb_width, .height = height };
    }
};

const heading_font: Font = .{ .family = menu.font.family, .size = tokens.lines_heading_text, .weight = c.PANGO_WEIGHT_NORMAL, .tracking = 0 };
const mark_font: Font = .{ .family = menu.font.family, .size = tokens.lines_mark_text, .weight = c.PANGO_WEIGHT_NORMAL, .tracking = 0 };

test "the scroll mark runs the whole way, and a short list has none and its own height" {
    const rows: [20][]const u8 = @splat("la");
    const long: Lines = .{ .rows = &rows, .heading = "h", .mark = "m", .language = "en" };
    try std.testing.expectEqual(303, long.size().height);
    try std.testing.expectEqual(49, long.thumbBox(0).y);
    const last = long.thumbBox(11);
    try std.testing.expectEqual(297, last.y + last.height);
    const short: Lines = .{ .rows = rows[0..3], .heading = "h", .mark = "m", .language = "en" };
    try std.testing.expectEqual(4 + 34 + 9 + 3 * 28 + 4, short.size().height);
    try std.testing.expectEqual(344, long.rowBox(0).width);
    try std.testing.expectEqual(352, short.rowBox(0).width);
}
