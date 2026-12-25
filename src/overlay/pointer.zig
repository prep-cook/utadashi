//! The mouse on the panel: hover, buttons and dragging.

const std = @import("std");
const c = @import("c");
const geometry = @import("geometry.zig");
const Drag = @import("drag.zig").Drag;
const CursorShape = @import("cursor.zig").CursorShape;
const Scroll = @import("scroll.zig").Scroll;
const Overlay = @import("overlay.zig").Overlay;
const Point = geometry.Point;

/// BTN_LEFT in linux/input-event-codes.h.
pub const left_button = 0x110;
/// BTN_RIGHT there.
pub const right_button = 0x111;

pub const Pointer = struct {
    proxy: ?*c.wl_pointer = null,
    inside: bool = false,
    at: Point = .{ .x = 0, .y = 0 },
    /// Of the last press or release, which tells the compositor what was clicked.
    serial: u32 = 0,
    /// Of the last press alone.
    press_serial: u32 = 0,
    /// Where the left button went down, and where the panel and its card were then.
    /// Null when it is up.
    press: ?struct { at: Point, panel: geometry.Rect, card: geometry.Rect } = null,
    /// The right button went down on the panel and is not known to be up.
    right_held: bool = false,
    drag: ?Drag = null,
    /// Marks the compositor having applied `drag.in_flight`.
    sync: ?*c.wl_callback = null,
    cursor: CursorShape = .{},
    scroll: Scroll = .{},

    /// Starts dragging from the held left button, unless it is already up again.
    pub fn beginDrag(self: *Pointer) void {
        const press = self.press orelse return;
        self.drag = .begin(press.at, press.panel, press.card);
        self.drag.?.motion(self.at);
        self.cursor.update(true);
    }

    pub fn endDrag(self: *Pointer) void {
        self.drag = null;
        if (self.sync) |sync| c.wl_callback_destroy(sync);
        self.sync = null;
        self.cursor.update(false);
    }

    /// Records that `panel` was committed. Call right after the commit.
    pub fn trackMove(self: *Pointer, owner: *Overlay, panel: geometry.Rect) !void {
        const drag = if (self.drag) |*drag| drag else return;
        drag.sent(panel);
        if (self.sync) |sync| c.wl_callback_destroy(sync);
        self.sync = c.wl_display_sync(owner.display) orelse return error.OutOfMemory;
        _ = c.wl_callback_add_listener(self.sync, &sync_listener, owner);
    }

    /// The surface moved under a pointer that did not. The compositor sends no motion
    /// for that, so `at` is moved the other way. True when it changed. A drag follows
    /// its own moves.
    pub fn surfaceMoved(self: *Pointer, from: geometry.Rect, to: geometry.Rect) bool {
        if (!self.inside or self.drag != null or (from.x == to.x and from.y == to.y)) return false;
        self.at.x += @floatFromInt(from.x - to.x);
        self.at.y += @floatFromInt(from.y - to.y);
        return true;
    }

    /// The surface or the mouse is gone, so no release or leave will follow.
    pub fn forget(self: *Pointer, owner: *Overlay) void {
        self.cursor.leave();
        self.endDrag();
        self.press = null;
        self.right_held = false;
        self.scroll = .{};
        if (self.inside) owner.emit(.left);
        self.inside = false;
    }

    pub fn deinit(self: *Pointer) void {
        self.endDrag();
        self.cursor.deinit();
        if (self.proxy) |proxy| c.wl_pointer_release(proxy);
        self.proxy = null;
    }
};

pub const seat_listener: c.struct_wl_seat_listener = .{ .capabilities = onCapabilities, .name = onSeatName };
const pointer_listener: c.struct_wl_pointer_listener = .{
    .enter = onEnter,
    .leave = onLeave,
    .motion = onMotion,
    .button = onButton,
    .axis = onAxis,
    .frame = onPointerFrame,
    .axis_source = onAxisSource,
    .axis_stop = onAxisStop,
    .axis_discrete = onAxisDiscrete,
    .axis_value120 = onAxisValue120,
};
const sync_listener: c.struct_wl_callback_listener = .{ .done = onMoveApplied };

fn onCapabilities(data: ?*anyopaque, seat: ?*c.struct_wl_seat, capabilities: u32) callconv(.c) void {
    const owner: *Overlay = .from(data);
    const pointer = &owner.pointer;
    const present = capabilities & c.WL_SEAT_CAPABILITY_POINTER != 0;
    owner.has_keyboard = capabilities & c.WL_SEAT_CAPABILITY_KEYBOARD != 0;
    if (present and pointer.proxy == null) {
        pointer.proxy = c.wl_seat_get_pointer(seat) orelse return owner.fail(error.OutOfMemory);
        _ = c.wl_pointer_add_listener(pointer.proxy, &pointer_listener, owner);
    } else if (!present and pointer.proxy != null) {
        pointer.forget(owner);
        pointer.deinit();
    }
}

fn onSeatName(_: ?*anyopaque, _: ?*c.struct_wl_seat, _: [*c]const u8) callconv(.c) void {}

fn onEnter(data: ?*anyopaque, wl_pointer: ?*c.wl_pointer, serial: u32, proxy: ?*c.wl_surface, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    const owner: *Overlay = .from(data);
    // Null when the event crossed with the destruction of the surface it names.
    const surface = owner.surface orelse return;
    const on_popup = if (owner.popup) |*popup| popup.isOn(proxy) else false;
    if (!on_popup and surface.proxy != proxy) return;
    owner.pointer.cursor.enter(owner.globals.cursor_shape, wl_pointer.?, serial) catch |err| return owner.fail(err);
    owner.pointer.cursor.update(owner.pointer.drag != null);
    if (on_popup) return owner.popup.?.pointerAt(owner, pointFrom(x, y));
    owner.pointer.at = pointFrom(x, y);
    owner.pointer.inside = true;
    owner.emit(.{ .entered = owner.pointer.at });
}

fn onLeave(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, proxy: ?*c.wl_surface) callconv(.c) void {
    const owner: *Overlay = .from(data);
    if (owner.popup) |*popup| if (popup.isOn(proxy)) {
        popup.pointerLeft(owner);
        return owner.pointer.cursor.leave();
    };
    owner.pointer.forget(owner);
}

fn onMotion(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    const owner: *Overlay = .from(data);
    const pointer = &owner.pointer;
    if (owner.popup) |*popup| if (popup.inside) return popup.pointerAt(owner, pointFrom(x, y));
    pointer.at = pointFrom(x, y);
    if (owner.popup) |*popup| popup.slide(owner);
    if (pointer.drag) |*drag| {
        drag.motion(pointer.at);
    } else if (pointer.inside) owner.emit(.{ .moved = pointer.at });
}

fn onButton(data: ?*anyopaque, _: ?*c.wl_pointer, serial: u32, _: u32, code: u32, state: u32) callconv(.c) void {
    const owner: *Overlay = .from(data);
    const pointer = &owner.pointer;
    const pressed = state == c.WL_POINTER_BUTTON_STATE_PRESSED;
    const on_popup = if (owner.popup) |popup| popup.inside else false;
    if (!pointer.inside and !on_popup) return;
    pointer.serial = serial;
    if (pressed) pointer.press_serial = serial;
    if (owner.popup) |*popup| if (popup.button(owner, code, pressed)) return;
    if (code == right_button) pointer.right_held = pressed;
    if (code == left_button) {
        if (pressed) {
            const surface = owner.surface.?;
            pointer.press = if (surface.rect) |panel| .{ .at = pointer.at, .panel = panel, .card = surface.card } else null;
        } else {
            pointer.press = null;
            owner.finishDrag();
        }
    }
    owner.emit(.{ .button = .{ .at = pointer.at, .code = code, .pressed = pressed, .serial = pointer.press_serial } });
}

fn onAxis(data: ?*anyopaque, wl_pointer: ?*c.wl_pointer, _: u32, axis: u32, value: c.wl_fixed_t) callconv(.c) void {
    const owner: *Overlay = .from(data);
    if (axis != c.WL_POINTER_AXIS_VERTICAL_SCROLL) return;
    owner.pointer.scroll.axis(c.wl_fixed_to_double(value));
    // `frame` came with version 5; before it each event stands alone.
    if (c.wl_pointer_get_version(wl_pointer) < 5) endScroll(owner);
}

fn onAxisDiscrete(data: ?*anyopaque, _: ?*c.wl_pointer, axis: u32, steps: i32) callconv(.c) void {
    const owner: *Overlay = .from(data);
    if (axis == c.WL_POINTER_AXIS_VERTICAL_SCROLL) owner.pointer.scroll.discrete(steps);
}

fn onAxisValue120(data: ?*anyopaque, _: ?*c.wl_pointer, axis: u32, value: i32) callconv(.c) void {
    const owner: *Overlay = .from(data);
    if (axis == c.WL_POINTER_AXIS_VERTICAL_SCROLL) owner.pointer.scroll.value120(value);
}

fn onPointerFrame(data: ?*anyopaque, _: ?*c.wl_pointer) callconv(.c) void {
    endScroll(.from(data));
}

fn onAxisSource(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32) callconv(.c) void {}

fn onAxisStop(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32) callconv(.c) void {}

fn endScroll(owner: *Overlay) void {
    const over_popup = if (owner.popup) |popup| popup.inside else false;
    // While there is a popup the wheel is not the panel's, not even short of a step.
    if (owner.popup != null and !over_popup) owner.pointer.scroll = .{};
    const steps = owner.pointer.scroll.end();
    if (steps == 0) return;
    if (over_popup) return owner.emit(.{ .popup = .{ .wheel = steps } });
    // A drag places the card by the size it had when it began.
    if (owner.popup == null and owner.pointer.inside and owner.pointer.drag == null) owner.emit(.{ .scrolled = steps });
}

fn onMoveApplied(data: ?*anyopaque, callback: ?*c.wl_callback, _: u32) callconv(.c) void {
    const owner: *Overlay = .from(data);
    c.wl_callback_destroy(callback);
    owner.pointer.sync = null;
    owner.pointer.drag.?.acknowledged();
}

fn pointFrom(x: c.wl_fixed_t, y: c.wl_fixed_t) Point {
    return .{ .x = c.wl_fixed_to_double(x), .y = c.wl_fixed_to_double(y) };
}

test "the pointer keeps its place on the screen when the surface moves under it" {
    const before: geometry.Rect = .{ .x = 500, .y = 500, .width = 300, .height = 212 };
    const after: geometry.Rect = .{ .x = 540, .y = 517, .width = 220, .height = 195 };
    var pointer: Pointer = .{ .inside = true, .at = .{ .x = 100.5, .y = 40 } };
    try std.testing.expect(pointer.surfaceMoved(before, after));
    try std.testing.expectEqual(Point{ .x = 60.5, .y = 23 }, pointer.at);
    // A new size alone leaves it.
    try std.testing.expect(!pointer.surfaceMoved(after, .{ .x = 540, .y = 517, .width = 400, .height = 195 }));
    pointer.inside = false;
    try std.testing.expect(!pointer.surfaceMoved(after, before));
    // During a drag the pointer and the panel move together.
    pointer.inside = true;
    pointer.drag = .begin(pointer.at, before, before);
    try std.testing.expect(!pointer.surfaceMoved(after, before));
    try std.testing.expectEqual(Point{ .x = 60.5, .y = 23 }, pointer.at);
}
