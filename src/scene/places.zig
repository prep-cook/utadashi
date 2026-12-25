//! Where the parts of the panel are on the output and on its surface.

const std = @import("std");
const types = @import("types");
const paint = @import("paint");
const overlay = @import("overlay");

/// Where the bar stays: its middle on the output, and under the cards or not, if that is
/// kept too.
pub const Kept = struct { middle: f64, under: ?bool = null };

/// Where the bar is, on the surface at `on`.
pub fn barKept(spots: paint.Spots, on: overlay.Rect) Kept {
    return .{ .middle = @as(f64, @floatFromInt(on.x)) + spots.bar.x + spots.bar.width / 2, .under = barUnder(spots) };
}

/// The cards and the bar on the output, and the surface around them. The bar is centred on
/// the card as a side of the output holds it, and stays on the output itself. A line change
/// begins at `from`, if not at rest. A bar that is `kept` stays at its middle, and on its
/// side of the cards while it has room there.
pub fn standing(where: overlay.Place, sizes: paint.Cards(types.Size), from: ?paint.Rect, bar_width: f64, kept: ?Kept) paint.Spots {
    const middle = if (kept) |held| held.middle else overlay.seenAt(where, sizes.card).x;
    const bar = overlay.stand(.{ .anchor = .{ .x = middle, .y = where.anchor.y }, .area = where.area }, .{ .width = @round(bar_width), .height = 0 });
    return .around(.{
        .card = exact(overlay.stand(where, sizes.card)),
        .leaving = if (sizes.leaving) |size| exact(overlay.stand(where, size)) else null,
        .from = from,
    }, @floatFromInt(bar.x), bar_width, @floatFromInt(where.area.height), if (kept) |held| held.under else null);
}

/// The middle of the card on the output, in the whole pixels it is hit in.
pub fn seenCenter(spots: paint.Spots, change: f32) overlay.Point {
    const card = whole(spots.cardAt(change)).center();
    return .{ .x = card.x + spots.surface.x, .y = card.y + spots.surface.y };
}

/// The card as painted, with the surface where the overlay has it.
pub fn cardOnOutput(spots: paint.Spots, change: f32, on: overlay.Rect) paint.Rect {
    var card = spots.cardAt(change);
    card.x += @floatFromInt(on.x);
    card.y += @floatFromInt(on.y);
    return card;
}

fn exact(rect: overlay.Rect) paint.Rect {
    return .{ .x = @floatFromInt(rect.x), .y = @floatFromInt(rect.y), .width = @floatFromInt(rect.width), .height = @floatFromInt(rect.height) };
}

/// The same point of the screen, on the surface at `to` instead of the one at `from`.
pub fn onSurface(at: overlay.Point, from: overlay.Rect, to: overlay.Rect) overlay.Point {
    return .{ .x = at.x + @as(f64, @floatFromInt(from.x - to.x)), .y = at.y + @as(f64, @floatFromInt(from.y - to.y)) };
}

/// The whole logical pixels nearest to each side, which is all a region can have.
pub fn whole(rect: anytype) overlay.Rect {
    const x: i32 = @round(rect.x);
    const y: i32 = @round(rect.y);
    return .{ .x = x, .y = y, .width = @intCast(@as(i32, @round(rect.x + rect.width)) - x), .height = @intCast(@as(i32, @round(rect.y + rect.height)) - y) };
}

/// The bar and the gap between it and the card, so that the pointer can reach it.
pub fn reach(card: overlay.Rect, bar: overlay.Rect) overlay.Rect {
    const card_bottom = card.y + @as(i32, @intCast(card.height));
    const top = if (bar.y < card.y) bar.y else card_bottom;
    const bottom = if (bar.y < card.y) card.y else bar.y + @as(i32, @intCast(bar.height));
    return .{ .x = bar.x, .y = top, .width = bar.width, .height = @intCast(bottom - top) };
}

/// The buttons of the open bar, which takes the pointer while it fades out too.
pub fn openButtons(panel: types.Panel, spots: paint.Spots) paint.Buttons {
    var open = panel;
    open.hovered = true;
    return paint.buttons(open, spots);
}

pub fn buttonOn(panel: types.Panel, spots: paint.Spots, at: overlay.Point) ?types.Button {
    const buttons = openButtons(panel, spots);
    for (std.enums.values(types.Button)) |which| {
        const rect = buttons.get(which) orelse continue;
        if (at.x >= rect.x and at.x < rect.x + rect.width and at.y >= rect.y and at.y < rect.y + rect.height) return which;
    }
    return null;
}

/// Whether the bar is under the card and not above it.
pub fn barUnder(spots: paint.Spots) bool {
    return spots.bar.y > spots.card.y;
}

/// How high the middle of a card `height` high is that has its side at the bar where the bar
/// on the surface at `on` wants it.
pub fn middleAtBar(spots: paint.Spots, on: overlay.Rect, height: u32) f64 {
    const gap = paint.bar_room - spots.bar.height;
    const half = @as(f64, @floatFromInt(height)) / 2;
    const bar = @as(f64, @floatFromInt(on.y)) + spots.bar.y;
    return if (barUnder(spots)) bar - gap - half else bar + spots.bar.height + gap + half;
}

/// Where the menu of the bar opens from: the height of the bar with the room beside it, at the
/// button `more`, so that it is over neither, on whichever side it finds room.
pub fn besideBar(spots: paint.Spots, more: paint.Rect) overlay.PopupFrom {
    return .{
        .at = .{ .x = more.x, .y = spots.bar.y - paint.label_gap },
        .beside = .{ .height = @round(spots.bar.height + 2 * paint.label_gap), .up = !barUnder(spots) },
    };
}

/// Where the list of a song's lines, `width` wide, opens from: under the card and centred on
/// it, or above where there is no room below.
pub fn underCard(card: overlay.Rect, width: u32) overlay.PopupFrom {
    const gap = paint.label_gap;
    return .{
        .at = .{ .x = @as(f64, @floatFromInt(card.x)) + (@as(f64, @floatFromInt(card.width)) - @as(f64, @floatFromInt(width))) / 2, .y = @as(f64, @floatFromInt(card.y)) - gap },
        .beside = .{ .height = card.height + 2 * gap, .up = false },
    };
}
