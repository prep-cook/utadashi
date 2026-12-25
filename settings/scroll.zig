//! Keeps the marked row of a list in view.

const std = @import("std");
const Frame = @import("frame.zig").Frame;

/// Moves the scrolling box `index` as little as shows `row` whole.
pub fn reveal(f: Frame, index: u32, row: usize, height: f32, rows: f32) void {
    const id = f.c.node(index).id;
    const now = f.c.scroll.get(id) orelse 0;
    const next = offset(now, row, height, rows);
    if (next != now) f.c.scroll.put(f.c.gpa, id, next) catch @panic("OOM");
}

fn offset(now: f32, row: usize, height: f32, rows: f32) f32 {
    const start = @as(f32, @floatFromInt(row)) * height;
    return std.math.clamp(now, @max(0, start - (rows - 1) * height), start);
}

test "a row in view does not move the list" {
    try std.testing.expectEqual(28, offset(28, 2, 28, 4));
    try std.testing.expectEqual(56, offset(0, 5, 28, 4));
    try std.testing.expectEqual(28, offset(84, 1, 28, 4));
}
