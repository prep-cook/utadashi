//! The icons of the control bar, as strokes on a square `tokens.icon_grid` wide.

const std = @import("std");

pub const Point = struct { x: f64, y: f64 };

pub const Stroke = union(enum) {
    path: []const Point,
    circle: struct { centre: Point, radius: f64 },
    box: struct { x: f64, y: f64, width: f64, height: f64, radius: f64 },
    /// From `from` up into an arc around `centre` that starts on its left and ends at the
    /// angle `end`, then on to `to`.
    arch: struct { from: Point, centre: Point, radius: f64, end: f64, to: ?Point = null },
};

pub const Glyph = []const Stroke;

pub const earlier: Glyph = &.{
    .{ .path = &.{ .{ .x = 19, .y = 12 }, .{ .x = 5, .y = 12 } } },
    .{ .path = &.{ .{ .x = 11, .y = 6 }, .{ .x = 5, .y = 12 }, .{ .x = 11, .y = 18 } } },
};
pub const later: Glyph = &.{
    .{ .path = &.{ .{ .x = 5, .y = 12 }, .{ .x = 19, .y = 12 } } },
    .{ .path = &.{ .{ .x = 13, .y = 6 }, .{ .x = 19, .y = 12 }, .{ .x = 13, .y = 18 } } },
};
const lock_body: Stroke = .{ .box = .{ .x = 4.5, .y = 11, .width = 15, .height = 9.5, .radius = 2.5 } };
pub const lock_closed: Glyph = &.{
    lock_body,
    .{ .arch = .{ .from = .{ .x = 8, .y = 11 }, .centre = .{ .x = 12, .y = 7.5 }, .radius = 4, .end = 2 * std.math.pi, .to = .{ .x = 16, .y = 11 } } },
};
pub const lock_open: Glyph = &.{
    lock_body,
    .{ .arch = .{ .from = .{ .x = 8, .y = 11 }, .centre = .{ .x = 12, .y = 7.5 }, .radius = 4, .end = 5.9 } },
};
/// A magnifier.
pub const search: Glyph = &.{
    .{ .circle = .{ .centre = .{ .x = 11, .y = 11 }, .radius = 7 } },
    .{ .path = &.{ .{ .x = 20, .y = 20 }, .{ .x = 16.2, .y = 16.2 } } },
};
pub const settings: Glyph = &.{
    .{ .path = &.{ .{ .x = 4, .y = 7 }, .{ .x = 13, .y = 7 } } },
    .{ .path = &.{ .{ .x = 18, .y = 7 }, .{ .x = 20, .y = 7 } } },
    .{ .path = &.{ .{ .x = 4, .y = 17 }, .{ .x = 6, .y = 17 } } },
    .{ .path = &.{ .{ .x = 11, .y = 17 }, .{ .x = 20, .y = 17 } } },
    .{ .circle = .{ .centre = .{ .x = 15.5, .y = 7 }, .radius = 2.5 } },
    .{ .circle = .{ .centre = .{ .x = 8.5, .y = 17 }, .radius = 2.5 } },
};
pub const quit: Glyph = &.{
    .{ .path = &.{ .{ .x = 6.5, .y = 6.5 }, .{ .x = 17.5, .y = 17.5 } } },
    .{ .path = &.{ .{ .x = 17.5, .y = 6.5 }, .{ .x = 6.5, .y = 17.5 } } },
};

/// The letter of the two size buttons, its round tip as one point.
const letter_a: [2]Stroke = .{
    .{ .path = &.{ .{ .x = 2, .y = 16 }, .{ .x = 6.04, .y = 6.31 }, .{ .x = 6.5, .y = 6 }, .{ .x = 6.96, .y = 6.31 }, .{ .x = 11, .y = 16 } } },
    .{ .path = &.{ .{ .x = 3.3, .y = 13 }, .{ .x = 9.7, .y = 13 } } },
};
const shaft: Stroke = .{ .path = &.{ .{ .x = 18, .y = 16 }, .{ .x = 18, .y = 7 } } };
pub const smaller: Glyph = &(letter_a ++ [_]Stroke{ shaft, .{ .path = &.{ .{ .x = 14, .y = 12 }, .{ .x = 18, .y = 16 }, .{ .x = 22, .y = 12 } } } });
pub const larger: Glyph = &(letter_a ++ [_]Stroke{ shaft, .{ .path = &.{ .{ .x = 14, .y = 11 }, .{ .x = 18, .y = 7 }, .{ .x = 22, .y = 11 } } } });
pub const more: Glyph = &.{
    .{ .circle = .{ .centre = .{ .x = 5, .y = 12 }, .radius = 1 } },
    .{ .circle = .{ .centre = .{ .x = 12, .y = 12 }, .radius = 1 } },
    .{ .circle = .{ .centre = .{ .x = 19, .y = 12 }, .radius = 1 } },
};
