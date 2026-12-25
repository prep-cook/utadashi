//! The cursor over the panel, named to the compositor with cursor-shape-v1. Without
//! that protocol the compositor keeps whatever cursor it had.

const std = @import("std");
const c = @import("c");

/// What the pointer is on. A drag shows its own cursor whatever is wanted.
pub const Cursor = enum { default, button };

pub const CursorShape = struct {
    device: ?*c.struct_wp_cursor_shape_device_v1 = null,
    /// Of the `wl_pointer.enter` in force, which `set_shape` has to quote. Null outside.
    serial: ?u32 = null,
    wanted: Cursor = .default,
    /// What the compositor was last told since the pointer entered.
    sent: ?u32 = null,

    pub fn enter(self: *CursorShape, manager: ?*c.struct_wp_cursor_shape_manager_v1, pointer: *c.wl_pointer, serial: u32) !void {
        self.serial = serial;
        // The cursor is undefined after every enter.
        self.sent = null;
        if (self.device == null) {
            const found = manager orelse return;
            self.device = c.wp_cursor_shape_manager_v1_get_pointer(found, pointer) orelse return error.OutOfMemory;
        }
    }

    pub fn leave(self: *CursorShape) void {
        self.serial = null;
        self.sent = null;
        self.wanted = .default;
    }

    pub fn update(self: *CursorShape, dragging: bool) void {
        const device = self.device orelse return;
        const serial = self.serial orelse return;
        const wanted = shapeFor(self.wanted, dragging);
        if (self.sent == wanted) return;
        c.wp_cursor_shape_device_v1_set_shape(device, serial, wanted);
        self.sent = wanted;
    }

    pub fn deinit(self: *CursorShape) void {
        if (self.device) |device| c.wp_cursor_shape_device_v1_destroy(device);
        self.* = .{};
    }
};

fn shapeFor(wanted: Cursor, dragging: bool) u32 {
    if (dragging) return c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_GRABBING;
    return switch (wanted) {
        .default => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT,
        .button => c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_POINTER,
    };
}

test "a drag shows the grabbing cursor, over a button too" {
    try std.testing.expectEqual(@as(u32, c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT), shapeFor(.default, false));
    try std.testing.expectEqual(@as(u32, c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_POINTER), shapeFor(.button, false));
    try std.testing.expectEqual(@as(u32, c.WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_GRABBING), shapeFor(.button, true));
}

test "the pointer leaving forgets what was asked for" {
    var shape: CursorShape = .{ .serial = 7, .wanted = .button, .sent = 1 };
    shape.leave();
    try std.testing.expectEqual(CursorShape{}, shape);
}
