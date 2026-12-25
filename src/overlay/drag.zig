//! Turns surface-local pointer positions into a panel place while the panel itself moves.
//!
//! A position is relative to where the compositor had the panel when it sent the
//! event, which lags behind what we asked for. Measuring it against the new place
//! too early counts the same movement twice, and the panel shakes or runs away. So
//! one move is in flight at a time: `wl_display.sync` after its commit marks the
//! point in the event stream from which positions are relative to the new place. That
//! says nothing about when the move is shown; the overlay waits for that by itself.

const std = @import("std");
const geometry = @import("geometry.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;

pub const Drag = struct {
    /// From the card's centre to the point the person holds.
    grip: Point,
    /// Where the compositor has the panel for the events arriving now.
    applied: Rect,
    in_flight: ?Rect = null,
    /// Where the pointer asks the card's centre to be, on or off the output.
    anchor: Point,
    start: Point,
    /// The anchor of the move in flight.
    asked: Point = undefined,

    /// `press` is relative to `panel`, the surface, and `card` is where on it the card is.
    pub fn begin(press: Point, panel: Rect, card: Rect) Drag {
        const center = toOutput(card.center(), panel);
        const held = toOutput(press, panel);
        return .{ .grip = .{ .x = held.x - center.x, .y = held.y - center.y }, .applied = panel, .anchor = center, .start = center };
    }

    pub fn motion(self: *Drag, local: Point) void {
        const pointer = toOutput(local, self.applied);
        self.anchor = .{ .x = pointer.x - self.grip.x, .y = pointer.y - self.grip.y };
    }

    /// Where the pointer is on a surface at `panel`. The last motion event can be older
    /// than the last move, which brings no event of its own.
    pub fn pointerOn(self: Drag, panel: Rect) Point {
        return .{
            .x = self.anchor.x + self.grip.x - @as(f64, @floatFromInt(panel.x)),
            .y = self.anchor.y + self.grip.y - @as(f64, @floatFromInt(panel.y)),
        };
    }

    /// Whether the pointer has taken the card anywhere.
    pub fn moved(self: Drag) bool {
        return !std.meta.eql(self.anchor, self.start);
    }

    /// The anchor to commit a picture at. While a move is in flight it stays that
    /// move's, because only one place may be on the way.
    pub fn committed(self: Drag) Point {
        return if (self.in_flight != null) self.asked else self.anchor;
    }

    pub fn sent(self: *Drag, panel: Rect) void {
        self.in_flight = panel;
        self.asked = self.anchor;
    }

    pub fn acknowledged(self: *Drag) void {
        if (self.in_flight) |panel| self.applied = panel;
        self.in_flight = null;
    }
};

fn toOutput(local: Point, panel: Rect) Point {
    return .{ .x = local.x + @as(f64, @floatFromInt(panel.x)), .y = local.y + @as(f64, @floatFromInt(panel.y)) };
}

const area = @import("types").Size{ .width = 1920, .height = 1080 };
const inset: Rect = .{ .x = 40, .y = 72, .width = 220, .height = 86 };

/// The surface the drag asks for, for a panel of `size`.
fn wantedBy(drag: Drag, size: Rect) Rect {
    return geometry.place(.{ .anchor = drag.anchor, .area = area }, size.size(), inset);
}

/// A compositor that applies a move only after `lag` more pointer events.
fn dragWithLag(pointer_path: []const Point, lag: usize, start: Rect) !Rect {
    var shown = start;
    const press: Point = .{ .x = 50, .y = 80 };
    var drag: Drag = .begin(press, start, inset);
    var wait: usize = 0;
    for (pointer_path) |pointer| {
        drag.motion(.{ .x = pointer.x - @as(f64, @floatFromInt(shown.x)), .y = pointer.y - @as(f64, @floatFromInt(shown.y)) });
        const wanted = wantedBy(drag, start);
        // The panel is never asked to go anywhere but under the held point.
        try std.testing.expectEqual(pointer.x - press.x, @as(f64, @floatFromInt(wanted.x)));
        if (drag.in_flight == null) {
            drag.sent(wanted);
            wait = lag;
        }
        if (wait == 0) {
            shown = drag.in_flight.?;
            drag.acknowledged();
        } else wait -= 1;
    }
    return wantedBy(drag, start);
}

test "a steady drag follows the pointer whatever the compositor's delay" {
    const start: Rect = .{ .x = 500, .y = 500, .width = 300, .height = 212 };
    var path: [40]Point = undefined;
    for (&path, 0..) |*point, i| point.* = .{ .x = 550 + 7 * @as(f64, @floatFromInt(i)), .y = 580 - 3 * @as(f64, @floatFromInt(i)) };
    for (0..5) |lag| {
        const end = try dragWithLag(&path, lag, start);
        try std.testing.expectEqual(Rect{ .x = 500 + 7 * 39, .y = 500 - 3 * 39, .width = 300, .height = 212 }, end);
    }
}

test "the held point stays held when the panel changes size" {
    var drag: Drag = .begin(.{ .x = 150, .y = 100 }, .{ .x = 500, .y = 500, .width = 300, .height = 212 }, inset);
    // Wider by 200, so the card inside it too, and its left edge 100 further left.
    const wider: Rect = .{ .x = 0, .y = 0, .width = 500, .height = 212 };
    const wider_card: Rect = .{ .x = 40, .y = 72, .width = 420, .height = 86 };
    const moved = geometry.place(.{ .anchor = drag.anchor, .area = area }, wider.size(), wider_card);
    try std.testing.expectEqual(400, moved.x);
    drag.sent(moved);
    drag.acknowledged();
    // The pointer did not move: 150 from the old left edge is 250 from the new one.
    drag.motion(.{ .x = 250, .y = 100 });
    try std.testing.expectEqual(moved, geometry.place(.{ .anchor = drag.anchor, .area = area }, wider.size(), wider_card));
    try std.testing.expect(!drag.moved());
}

test "beginning a drag does not move a panel, and a press without movement is not one" {
    const panel: Rect = .{ .x = 500, .y = 500, .width = 301, .height = 212 };
    var drag: Drag = .begin(.{ .x = 60.25, .y = 90 }, panel, inset);
    drag.motion(.{ .x = 60.25, .y = 90 });
    try std.testing.expectEqual(panel, wantedBy(drag, panel));
    try std.testing.expect(!drag.moved());
    drag.motion(.{ .x = 61.25, .y = 90 });
    try std.testing.expect(drag.moved());
}

test "a picture committed during a move does not start another" {
    var drag: Drag = .begin(.{ .x = 100, .y = 100 }, .{ .x = 500, .y = 500, .width = 300, .height = 212 }, inset);
    drag.motion(.{ .x = 130, .y = 100 });
    const first = drag.committed();
    drag.sent(wantedBy(drag, drag.applied));
    drag.motion(.{ .x = 190, .y = 100 });
    try std.testing.expectEqual(first, drag.committed());
    drag.acknowledged();
    try std.testing.expectEqual(drag.anchor, drag.committed());
}

test "after the last move the pointer is where the drag has it, not where the last event did" {
    const start: Rect = .{ .x = 500, .y = 500, .width = 300, .height = 212 };
    var drag: Drag = .begin(.{ .x = 100, .y = 100 }, start, inset);
    // One event, relative to where the panel started, and then the panel follows it.
    drag.motion(.{ .x = 160, .y = 250 });
    try std.testing.expectEqual(Point{ .x = 100, .y = 100 }, drag.pointerOn(wantedBy(drag, start)));
    // Held at an edge, the panel stops and the pointer goes on over it.
    drag.motion(.{ .x = -550, .y = 100 });
    try std.testing.expectEqual(Point{ .x = -10, .y = 100 }, drag.pointerOn(wantedBy(drag, start)));
}
