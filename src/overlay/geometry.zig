//! Where the panel goes and which part of it takes clicks. All of it is logical
//! pixels, relative to the output or the surface, except `bufferSize`.

const std = @import("std");
const types = @import("types");

pub const Point = struct { x: f64, y: f64 };

pub const Rect = struct {
    x: i32,
    y: i32,
    width: u32,
    height: u32,

    pub fn size(self: Rect) types.Size {
        return .{ .width = self.width, .height = self.height };
    }

    pub fn center(self: Rect) Point {
        return .{
            .x = @as(f64, @floatFromInt(self.x)) + @as(f64, @floatFromInt(self.width)) / 2,
            .y = @as(f64, @floatFromInt(self.y)) + @as(f64, @floatFromInt(self.height)) / 2,
        };
    }

    /// The right and bottom edges are outside, as in a `wl_region`.
    pub fn contains(self: Rect, point: Point) bool {
        const left: f64 = @floatFromInt(self.x);
        const top: f64 = @floatFromInt(self.y);
        return point.x >= left and point.x < left + @as(f64, @floatFromInt(self.width)) and
            point.y >= top and point.y < top + @as(f64, @floatFromInt(self.height));
    }
};

/// Which parts of the surface take the pointer; the rest is clicked through. With
/// none, the region is empty: `wl_surface.set_input_region(NULL)` would mean the
/// opposite, the whole surface.
pub const Input = [2]?Rect;

/// One frame's surface: where on the output it is, where on it the card is, and what
/// takes the pointer.
pub const Layout = struct {
    surface: Rect,
    card: Rect,
    input: Input = @splat(null),
    /// Where the panel belongs from this frame on, when it takes another place.
    place: ?Point = null,
};

/// Where a card belongs: the point it is centred on, on an output of `area`.
pub const Place = struct { anchor: Point, area: types.Size };

pub fn anchorAt(placement: types.Placement, area: types.Size) Point {
    return .{
        .x = @as(f64, placement.x) * @as(f64, @floatFromInt(area.width)),
        .y = @as(f64, placement.y) * @as(f64, @floatFromInt(area.height)),
    };
}

/// A card of `size` centred on the anchor, moved as little as needed to be fully on
/// the output. The anchor is the centre, so that a card of another height moves each
/// of its edges by half the difference only.
pub fn stand(where: Place, size: types.Size) Rect {
    const width: f64 = @floatFromInt(size.width);
    const height: f64 = @floatFromInt(size.height);
    return .{
        .x = origin(where.anchor.x - width / 2, size.width, where.area.width),
        .y = origin(where.anchor.y - height / 2, size.height, where.area.height),
        .width = size.width,
        .height = size.height,
    };
}

/// The point a card of `size` is seen centred on: the anchor, unless a side of the
/// output holds the card back.
pub fn seenAt(where: Place, size: types.Size) Point {
    const width: f64 = @floatFromInt(size.width);
    const height: f64 = @floatFromInt(size.height);
    return .{
        .x = kept(where.anchor.x - width / 2, size.width, where.area.width) + width / 2,
        .y = kept(where.anchor.y - height / 2, size.height, where.area.height) + height / 2,
    };
}

/// The surface of `size` that puts its `card` where `stand` says. The margins around
/// the card may reach past the edges of the output.
pub fn place(where: Place, size: types.Size, card: Rect) Rect {
    const standing = stand(where, card.size());
    return .{ .x = standing.x - card.x, .y = standing.y - card.y, .width = size.width, .height = size.height };
}

fn origin(wanted: f64, length: u32, available: u32) i32 {
    return @round(kept(wanted, length, available));
}

fn kept(wanted: f64, length: u32, available: u32) f64 {
    return std.math.clamp(wanted, 0, @as(f64, @floatFromInt(available -| length)));
}

/// `scale` is in 120ths, the unit of wp_fractional_scale_v1. The protocol rounds half away from zero.
pub fn bufferSize(size: types.Size, scale: u32) types.Size {
    return .{ .width = (size.width * scale + 60) / 120, .height = (size.height * scale + 60) / 120 };
}

const full_hd: types.Size = .{ .width = 1920, .height = 1080 };
/// A card inside its margins, as the painter lays them out.
const inset: Rect = .{ .x = 40, .y = 72, .width = 400, .height = 100 };
const around: types.Size = .{ .width = 480, .height = 226 };

test "placement is the card's centre, and the margins do not count" {
    const where: Place = .{ .anchor = anchorAt(.{ .x = 0.5, .y = 0.75 }, full_hd), .area = full_hd };
    try std.testing.expectEqual(Rect{ .x = 760, .y = 760, .width = 400, .height = 100 }, stand(where, inset.size()));
    try std.testing.expectEqual(Rect{ .x = 720, .y = 688, .width = 480, .height = 226 }, place(where, around, inset));
}

test "a card touches the edges, its margins leaving the output" {
    const small: types.Size = .{ .width = 800, .height = 600 };
    try std.testing.expectEqual(Rect{ .x = 360, .y = 428, .width = 480, .height = 226 }, place(.{ .anchor = .{ .x = 1900, .y = 1070 }, .area = small }, around, inset));
    try std.testing.expectEqual(Rect{ .x = -40, .y = -72, .width = 480, .height = 226 }, place(.{ .anchor = .{ .x = -20, .y = 30 }, .area = small }, around, inset));
    try std.testing.expectEqual(0, stand(.{ .anchor = .{ .x = 400, .y = 500 }, .area = small }, .{ .width = 900, .height = 100 }).x);
}

test "cards of other sizes stay centred on the anchor" {
    const where: Place = .{ .anchor = .{ .x = 640, .y = 500 }, .area = full_hd };
    for ([_]types.Size{ .{ .width = 400, .height = 86 }, .{ .width = 118, .height = 66 }, .{ .width = 902, .height = 52 } }) |size| {
        try std.testing.expectEqual(where.anchor, stand(where, size).center());
    }
}

test "a saved place survives the round trip through fractions" {
    const area: types.Size = .{ .width = 2743, .height = 1543 };
    var x: i32 = 0;
    while (x <= 2743 - 401) : (x += 1) {
        const rect: Rect = .{ .x = x, .y = 900, .width = 401, .height = 77 };
        const center = rect.center();
        const saved: types.Placement = .{ .x = @floatCast(center.x / 2743), .y = @floatCast(center.y / 1543) };
        try std.testing.expectEqual(rect, stand(.{ .anchor = anchorAt(saved, area), .area = area }, rect.size()));
    }
}

test "buffer size is rounded, not truncated" {
    try std.testing.expectEqual(types.Size{ .width = 126, .height = 63 }, bufferSize(.{ .width = 101, .height = 50 }, 150));
    try std.testing.expectEqual(types.Size{ .width = 152, .height = 75 }, bufferSize(.{ .width = 101, .height = 50 }, 180));
    try std.testing.expectEqual(types.Size{ .width = 202, .height = 100 }, bufferSize(.{ .width = 101, .height = 50 }, 240));
}

test "a rectangle holds its top left and not its bottom right edge" {
    const rect: Rect = .{ .x = 10, .y = 20, .width = 30, .height = 40 };
    try std.testing.expect(rect.contains(.{ .x = 10, .y = 20 }));
    try std.testing.expect(rect.contains(.{ .x = 39.9, .y = 59.9 }));
    for ([_]Point{ .{ .x = 9.9, .y = 20 }, .{ .x = 10, .y = 19.9 }, .{ .x = 40, .y = 20 }, .{ .x = 10, .y = 60 } }) |out| {
        try std.testing.expect(!rect.contains(out));
    }
}
