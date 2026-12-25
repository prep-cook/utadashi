//! Where the parts of a frame are: the surface that holds them, the card, the one it takes
//! the place of, and the control bar.
//!
//! There is room around everything for the shadows. The bar's room is always reserved, so
//! hovering does not resize the surface.

const std = @import("std");
const types = @import("types");
const tokens = @import("tokens.zig");
const motion = @import("motion.zig");
const Rect = @import("bar.zig").Rect;

/// What the bar and the gap between it and the card take.
pub const bar_room = tokens.bar_height + tokens.bar_gap;
/// The same with the label of a button beside the bar.
const label_room = bar_room + tokens.label_gap + tokens.label_height;

/// The card of the content and, during a line change, the one it takes the place of: how
/// large they are, or where on the output they stand. `from` is what was on screen when
/// the line change began, if that was not `leaving` at rest.
pub fn Cards(comptime T: type) type {
    return struct { card: T, leaving: ?T = null, from: ?T = null };
}

/// Whole logical pixels.
pub const Spots = struct {
    /// On the output. It holds both cards of a line change, so that it is placed once and
    /// the card moves within it.
    surface: Rect,
    /// On the surface, as is the rest: where the card of the content comes to rest.
    card: Rect,
    /// Where the card it takes the place of comes to rest, or would have.
    leaving: ?Rect,
    /// Where the line change began.
    from: ?Rect,
    /// What the bar takes when it shows, or the lone lock of a locked panel.
    bar: Rect,

    /// `bar_x` is the bar's left side on the output, which is `height` high. `kept` is as for
    /// `isUnder`.
    pub fn around(on_output: Cards(Rect), bar_x: f64, bar_width: f64, height: f64, kept: ?bool) Spots {
        const from = on_output.from orelse on_output.leaving;
        const cards = if (from) |old| join(on_output.card, outward(old)) else on_output.card;
        const below = isUnder(cards, height, kept);
        const bar: Rect = .{
            .x = bar_x,
            .y = if (below) cards.y + cards.height + tokens.bar_gap else cards.y - bar_room,
            .width = bar_width,
            .height = tokens.bar_height,
        };
        const all = join(cards, bar);
        const surface: Rect = .{
            .x = all.x - tokens.margin_x,
            .y = all.y - tokens.margin_top,
            .width = all.width + 2 * tokens.margin_x,
            .height = all.height + tokens.margin_top + tokens.margin_bottom,
        };
        return .{
            .surface = surface,
            .card = within(on_output.card, surface),
            .leaving = if (on_output.leaving) |old| within(old, surface) else null,
            .from = if (from) |old| within(old, surface) else null,
            .bar = within(bar, surface),
        };
    }

    /// The card `change` of the way through a line change. Its sides move between pixels,
    /// from those of the old card to those of the new one: both are on the output, and so
    /// is all in between.
    pub fn cardAt(self: Spots, change: f64) Rect {
        const old = self.from orelse return self.card;
        const way = motion.easeOut(change);
        const x = std.math.lerp(old.x, self.card.x, way);
        const y = std.math.lerp(old.y, self.card.y, way);
        return .{
            .x = x,
            .y = y,
            .width = std.math.lerp(old.x + old.width, self.card.x + self.card.width, way) - x,
            .height = std.math.lerp(old.y + old.height, self.card.y + self.card.height, way) - y,
        };
    }

    pub fn size(self: Spots) types.Size {
        return .{ .width = @round(self.surface.width), .height = @round(self.surface.height) };
    }
};

/// Whether the bar goes under `cards` and not above them, on an output `height` high: above
/// where there is room for it and its label, else under them where there is, else as the bar
/// alone has room. A side it is `kept` on needs room for the bar only.
fn isUnder(cards: Rect, height: f64, kept: ?bool) bool {
    const above = cards.y;
    const below = height - cards.y - cards.height;
    if (kept) |under| if ((if (under) below else above) >= bar_room) return under;
    if (above >= label_room) return false;
    return below >= label_room or above < bar_room;
}

fn join(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .width = @max(a.x + a.width, b.x + b.width) - x, .height = @max(a.y + a.height, b.y + b.height) - y };
}

/// The whole pixels that `rect` touches.
fn outward(rect: Rect) Rect {
    const x = @floor(rect.x);
    const y = @floor(rect.y);
    return .{ .x = x, .y = y, .width = @ceil(rect.x + rect.width) - x, .height = @ceil(rect.y + rect.height) - y };
}

fn within(rect: Rect, surface: Rect) Rect {
    return .{ .x = rect.x - surface.x, .y = rect.y - surface.y, .width = rect.width, .height = rect.height };
}

test "with no room above the card for the bar and a label the bar goes under it, on a surface as large" {
    const card: Rect = .{ .x = 500, .y = label_room, .width = 400, .height = 100 };
    const above: Spots = .around(.{ .card = card }, 604, 192, 1080, null);
    try std.testing.expectEqual(tokens.bar_gap, above.card.y - above.bar.y - above.bar.height);
    try std.testing.expectEqual(tokens.margin_top, above.bar.y);
    var high = card;
    high.y -= 1;
    const under: Spots = .around(.{ .card = high }, 604, 192, 1080, null);
    try std.testing.expectEqual(above.size(), under.size());
    try std.testing.expectEqual(tokens.margin_top, under.card.y);
    try std.testing.expectEqual(tokens.bar_gap, under.bar.y - under.card.y - under.card.height);
    // The bar's shadow still has its room.
    try std.testing.expectEqual(tokens.margin_bottom, under.surface.height - under.bar.y - under.bar.height);
}

test "with room for a label on neither side the bar goes where it would without, and a kept side needs only the bar's" {
    const card: Rect = .{ .x = 0, .y = bar_room, .width = 400, .height = 500 };
    const tight = bar_room + 500 + label_room - 1;
    try std.testing.expect(!isUnder(card, tight, null));
    try std.testing.expect(isUnder(card, tight + 1, null));
    var high = card;
    high.y -= 1;
    try std.testing.expect(isUnder(high, tight - 1, null));
    // Kept above with room for the bar alone, and under with room for everything above.
    try std.testing.expect(!isUnder(card, 1080, false));
    try std.testing.expect(isUnder(high, 1080, false));
    const low: Rect = .{ .x = 0, .y = 400, .width = 400, .height = 100 };
    try std.testing.expect(!isUnder(low, 1080, null));
    try std.testing.expect(isUnder(low, 1080, true));
    try std.testing.expect(!isUnder(low, 500 + bar_room - 1, true));
}

test "at a side the surface holds both cards and the bar, and the card stays between them" {
    // From a line as wide as it gets to a short one, both held on the output.
    const spots: Spots = .around(.{
        .card = .{ .x = 47, .y = 800, .width = 126, .height = 100 },
        .leaving = .{ .x = 0, .y = 800, .width = 840, .height = 100 },
    }, 14, 192, 1080, null);
    try std.testing.expectEqual(Rect{ .x = -tokens.margin_x, .y = 800 - bar_room - tokens.margin_top, .width = 840 + 2 * tokens.margin_x, .height = 100 + bar_room + tokens.margin_top + tokens.margin_bottom }, spots.surface);
    try std.testing.expectEqual(spots.leaving.?, spots.cardAt(0));
    try std.testing.expectEqual(spots.card, spots.cardAt(1));
    const half = spots.cardAt(0.5);
    try std.testing.expectApproxEqAbs(47.0 * 0.875, half.x + spots.surface.x, 0.001);
    try std.testing.expectApproxEqAbs(840.0 - (840.0 - 173.0) * 0.875, half.x + half.width + spots.surface.x, 0.001);
}
