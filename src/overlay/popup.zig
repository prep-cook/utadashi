//! The menu over the panel: an `xdg_popup` with a grab, and the mouse and keys on it.
//!
//! A popup goes where its parent goes, and the panel moves with every line that has another
//! width. So the parent is a layer surface of its own, a transparent pixel or column of them
//! where the menu opens from, which stays.

const std = @import("std");
const types = @import("types");
const c = @import("c");
const geometry = @import("geometry.zig");
const right_button = @import("pointer.zig").right_button;
const surface_file = @import("surface.zig");
const Buffer = @import("buffers.zig").Buffer;
const Buffers = @import("buffers.zig").Buffers;
const Overlay = @import("overlay.zig").Overlay;
const Point = geometry.Point;

/// The keys a menu takes.
pub const Key = enum { up, down, home, end, enter, escape };

/// Places are relative to the card.
pub const Event = union(enum) {
    /// The pointer is there, on the card or, with the button still down that opened it, off it.
    pointer: Point,
    left,
    /// The compositor has put it: where the press that opened it was.
    placed: Point,
    /// Where `pointer` said last.
    button: struct { code: u32, pressed: bool },
    key: Key,
    /// The wheel was turned over it: steps, up positive.
    wheel: i32,
    /// The compositor dismissed it, there was a press elsewhere, or the panel's surface is gone.
    closed,
};

/// What a popup opens from, on the panel's surface.
pub const From = struct {
    /// The press; the popup goes to the right of it and below.
    at: Point,
    /// Then `at` is instead the top left of something that high, such as the bar, which the
    /// popup stands above or below: on the side of `up` if it fits there.
    beside: ?struct { height: u32, up: bool } = null,
};

const Window = struct {
    proxy: *c.wl_surface,
    surface: *c.xdg_surface,
    role: *c.xdg_popup,
    fractional: ?surface_file.Fractional,
};

pub const Popup = struct {
    size: types.Size,
    card: geometry.Rect,
    /// The parent, and where on the output it is.
    ground: struct { proxy: *c.wl_surface, layer: *c.zwlr_layer_surface_v1, x: i32, y: i32, buffer: ?Buffer = null },
    from: From,
    /// Of the press that opened it.
    serial: u32,
    keyboard: ?*c.wl_keyboard = null,
    /// Null until the parent is there.
    window: ?Window = null,
    /// Of the card, from the parent. Null until the compositor has placed it.
    place: ?struct { x: i32, y: i32 } = null,
    /// The first configure is acknowledged, before which it may have no picture.
    configured: bool = false,
    drawn: bool = false,
    /// In 120ths.
    scale: u32,
    buffers: Buffers = .{},
    /// The pointer is on it.
    inside: bool = false,
    /// The button that opened it is still down. Until it is up the compositor may tell the
    /// panel where the pointer is, as KWin does.
    sliding: bool,

    /// Null where the compositor has no popups.
    pub fn create(owner: *Overlay, size: types.Size, card: geometry.Rect, from: From, serial: u32) !?Popup {
        const globals = &owner.globals;
        const seat = owner.seat orelse return null;
        if (globals.shell == null) return null;
        const surface = &(owner.surface orelse return null);
        const panel = surface.rect orelse return null;
        const proxy = c.wl_compositor_create_surface(globals.compositor) orelse return error.OutOfMemory;
        errdefer c.wl_surface_destroy(proxy);
        const output = if (surface.output) |output| output.proxy else null;
        const layer = c.zwlr_layer_shell_v1_get_layer_surface(globals.layer_shell, proxy, output, c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, "utadashi") orelse return error.OutOfMemory;
        errdefer c.zwlr_layer_surface_v1_destroy(layer);
        var self: Popup = .{
            .size = size,
            .card = card,
            .ground = .{ .proxy = proxy, .layer = layer, .x = panel.x + @as(i32, @floor(from.at.x)), .y = panel.y + @as(i32, @floor(from.at.y)) },
            .from = from,
            .serial = serial,
            .scale = surface.scale,
            .sliding = owner.pointer.right_held,
        };
        const region = c.wl_compositor_create_region(globals.compositor) orelse return error.OutOfMemory;
        defer c.wl_region_destroy(region);
        c.wl_surface_set_input_region(proxy, region);
        _ = c.zwlr_layer_surface_v1_add_listener(layer, &ground_listener, owner);
        c.zwlr_layer_surface_v1_set_exclusive_zone(layer, -1);
        c.zwlr_layer_surface_v1_set_anchor(layer, c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT);
        c.zwlr_layer_surface_v1_set_size(layer, 1, self.groundHeight());
        c.zwlr_layer_surface_v1_set_margin(layer, self.ground.y, 0, 0, self.ground.x);
        if (owner.has_keyboard) {
            // Only while there is a menu: the panel never takes a key.
            self.keyboard = c.wl_seat_get_keyboard(seat) orelse return error.OutOfMemory;
            _ = c.wl_keyboard_add_listener(self.keyboard, &keyboard_listener, owner);
        }
        c.wl_surface_commit(proxy);
        return self;
    }

    /// The popup goes before its parent.
    pub fn destroy(self: *Popup) void {
        if (self.keyboard) |keyboard| c.wl_keyboard_release(keyboard);
        if (self.window) |window| {
            if (window.fractional) |fractional| fractional.destroy();
            c.xdg_popup_destroy(window.role);
            c.xdg_surface_destroy(window.surface);
            c.wl_surface_destroy(window.proxy);
        }
        c.zwlr_layer_surface_v1_destroy(self.ground.layer);
        c.wl_surface_destroy(self.ground.proxy);
        self.buffers.deinit();
        if (self.ground.buffer) |*buffer| buffer.destroy();
    }

    /// Puts the parent on the screen, and the popup on it.
    fn raise(self: *Popup, owner: *Overlay) !void {
        // New shared memory is all zero, which is transparent.
        const buffer: Buffer = try .create(owner.globals.shm.?, .{ .width = 1, .height = self.groundHeight() });
        self.ground.buffer = buffer;
        c.wl_surface_attach(self.ground.proxy, buffer.proxy, 0, 0);
        c.wl_surface_commit(self.ground.proxy);

        const proxy = c.wl_compositor_create_surface(owner.globals.compositor) orelse return error.OutOfMemory;
        errdefer c.wl_surface_destroy(proxy);
        const surface = c.xdg_wm_base_get_xdg_surface(owner.globals.shell, proxy) orelse return error.OutOfMemory;
        errdefer c.xdg_surface_destroy(surface);
        const positioner = try self.position(owner);
        defer c.xdg_positioner_destroy(positioner);
        const role = c.xdg_surface_get_popup(surface, null, positioner) orelse return error.OutOfMemory;
        errdefer c.xdg_popup_destroy(role);
        const fractional = try surface_file.Fractional.create(owner, proxy, &fractional_listener);
        errdefer if (fractional) |found| found.destroy();
        const region = c.wl_compositor_create_region(owner.globals.compositor) orelse return error.OutOfMemory;
        defer c.wl_region_destroy(region);
        const card = self.card;
        // What is under the shadow stays in reach.
        c.wl_region_add(region, card.x, card.y, @intCast(card.width), @intCast(card.height));
        c.wl_surface_set_input_region(proxy, region);
        _ = c.xdg_surface_add_listener(surface, &surface_listener, owner);
        _ = c.xdg_popup_add_listener(role, &popup_listener, owner);
        c.zwlr_layer_surface_v1_get_popup(self.ground.layer, role);
        c.xdg_surface_set_window_geometry(surface, card.x, card.y, @intCast(card.width), @intCast(card.height));
        c.xdg_popup_grab(role, owner.seat, self.serial);
        c.wl_surface_commit(proxy);
        self.window = .{ .proxy = proxy, .surface = surface, .role = role, .fractional = fractional };
    }

    fn groundHeight(self: *const Popup) u32 {
        return if (self.from.beside) |beside| beside.height else 1;
    }

    /// Where `from` says, else on the other side, else moved until it fits. Beside the bar it
    /// is moved along it at once.
    fn position(self: *const Popup, owner: *Overlay) !*c.xdg_positioner {
        const positioner = c.xdg_wm_base_create_positioner(owner.globals.shell) orelse return error.OutOfMemory;
        c.xdg_positioner_set_size(positioner, @intCast(self.card.width), @intCast(self.card.height));
        c.xdg_positioner_set_anchor_rect(positioner, 0, 0, 1, @intCast(self.groundHeight()));
        const up = if (self.from.beside) |beside| beside.up else false;
        const top = self.from.beside == null or up;
        c.xdg_positioner_set_anchor(positioner, if (top) c.XDG_POSITIONER_ANCHOR_TOP_LEFT else c.XDG_POSITIONER_ANCHOR_BOTTOM_LEFT);
        c.xdg_positioner_set_gravity(positioner, if (up) c.XDG_POSITIONER_GRAVITY_TOP_RIGHT else c.XDG_POSITIONER_GRAVITY_BOTTOM_RIGHT);
        const across: u32 = if (self.from.beside == null) c.XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_FLIP_X else 0;
        c.xdg_positioner_set_constraint_adjustment(positioner, across |
            c.XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_FLIP_Y | c.XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_X | c.XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_Y);
        return positioner;
    }

    /// Whether it takes a picture now. If not, a later turn of the poll loop finds that it does.
    pub fn hasRoom(self: *const Popup) bool {
        return self.configured and self.buffers.available();
    }

    /// Shows what `draw` draws on the whole surface. Only when it `hasRoom`.
    pub fn present(self: *Popup, owner: *Overlay, context: anytype, comptime draw: fn (@TypeOf(context), types.Canvas) void) !void {
        const window = self.window.?;
        const buffer = try self.buffers.take(owner.globals.shm.?, geometry.bufferSize(self.size, self.scale));
        draw(context, buffer.canvas(self.scale));
        surface_file.attachScaled(window.proxy, buffer.proxy, self.size, self.scale, if (window.fractional) |found| found.viewport else null);
        buffer.busy = true;
        c.wl_surface_commit(window.proxy);
        self.drawn = true;
    }

    pub fn isOn(self: *const Popup, proxy: ?*c.wl_surface) bool {
        return if (self.window) |window| window.proxy == proxy else false;
    }

    /// `at` is on its surface.
    pub fn pointerAt(self: *Popup, owner: *Overlay, at: Point) void {
        self.inside = true;
        owner.emit(.{ .popup = .{ .pointer = .{ .x = at.x - @as(f64, @floatFromInt(self.card.x)), .y = at.y - @as(f64, @floatFromInt(self.card.y)) } } });
    }

    pub fn pointerLeft(self: *Popup, owner: *Overlay) void {
        self.inside = false;
        owner.emit(.{ .popup = .left });
    }

    /// The pointer moved, and the panel was told.
    pub fn slide(self: *Popup, owner: *Overlay) void {
        if (!self.sliding) return;
        const place = self.place orelse return;
        const panel = owner.surface.?.rect.?;
        const at = owner.pointer.at;
        owner.emit(.{ .popup = .{ .pointer = .{
            .x = at.x + @as(f64, @floatFromInt(panel.x - self.ground.x - place.x)),
            .y = at.y + @as(f64, @floatFromInt(panel.y - self.ground.y - place.y)),
        } } });
    }

    /// Whether the press or release is the popup's. One on the panel closes it and does
    /// nothing else.
    pub fn button(self: *Popup, owner: *Overlay, code: u32, pressed: bool) bool {
        const opening = code == right_button and !pressed and self.sliding;
        if (opening) self.sliding = false;
        if (self.inside or opening) {
            owner.emit(.{ .popup = .{ .button = .{ .code = code, .pressed = pressed } } });
            return true;
        }
        if (pressed) owner.dismissPopup();
        return pressed;
    }
};

const ground_listener: c.struct_zwlr_layer_surface_v1_listener = .{ .configure = onGroundConfigure, .closed = onGroundClosed };
const surface_listener: c.struct_xdg_surface_listener = .{ .configure = onConfigure };
const popup_listener: c.struct_xdg_popup_listener = .{ .configure = onPlaced, .popup_done = onDone };
const fractional_listener: c.struct_wp_fractional_scale_v1_listener = .{ .preferred_scale = onScale };
const keyboard_listener: c.struct_wl_keyboard_listener = .{
    .keymap = onKeymap,
    .enter = onKeyboardEnter,
    .leave = onKeyboardLeave,
    .key = onKey,
    .modifiers = onModifiers,
    .repeat_info = onRepeatInfo,
};

// As with the panel's surface, no event comes for an object that is destroyed, so there is
// a popup in every one below.

fn onGroundConfigure(data: ?*anyopaque, layer: ?*c.zwlr_layer_surface_v1, serial: u32, _: u32, _: u32) callconv(.c) void {
    const owner: *Overlay = .from(data);
    const popup = &owner.popup.?;
    c.zwlr_layer_surface_v1_ack_configure(layer, serial);
    if (popup.window != null) return c.wl_surface_commit(popup.ground.proxy);
    popup.raise(owner) catch |err| {
        std.log.warn("menu not opened: {t}", .{err});
        owner.dismissPopup();
    };
}

fn onGroundClosed(data: ?*anyopaque, _: ?*c.zwlr_layer_surface_v1) callconv(.c) void {
    Overlay.from(data).dismissPopup();
}

fn onPlaced(data: ?*anyopaque, _: ?*c.xdg_popup, x: i32, y: i32, _: i32, _: i32) callconv(.c) void {
    const owner: *Overlay = .from(data);
    const popup = &owner.popup.?;
    popup.place = .{ .x = x, .y = y };
    const press = popup.from.at;
    owner.emit(.{ .popup = .{ .placed = .{ .x = press.x - @floor(press.x) - @as(f64, @floatFromInt(x)), .y = press.y - @floor(press.y) - @as(f64, @floatFromInt(y)) } } });
    // What the pointer did meanwhile.
    popup.slide(owner);
}

fn onConfigure(data: ?*anyopaque, surface: ?*c.xdg_surface, serial: u32) callconv(.c) void {
    const popup = &Overlay.from(data).popup.?;
    c.xdg_surface_ack_configure(surface, serial);
    popup.configured = true;
    // It takes effect with a commit, and no picture may be on the way.
    if (popup.drawn) c.wl_surface_commit(popup.window.?.proxy);
}

fn onDone(data: ?*anyopaque, _: ?*c.xdg_popup) callconv(.c) void {
    Overlay.from(data).dismissPopup();
}

fn onScale(data: ?*anyopaque, _: ?*c.wp_fractional_scale_v1, scale: u32) callconv(.c) void {
    Overlay.from(data).popup.?.scale = scale;
}

/// By the place on the keyboard, from linux/input-event-codes.h: these keys are where they
/// are in every layout, so none has to be loaded.
fn keyOf(code: u32) ?Key {
    return switch (code) {
        1 => .escape,
        28, 96 => .enter,
        102 => .home,
        103 => .up,
        107 => .end,
        108 => .down,
        else => null,
    };
}

fn onKey(data: ?*anyopaque, _: ?*c.wl_keyboard, serial: u32, _: u32, code: u32, state: u32) callconv(.c) void {
    const owner: *Overlay = .from(data);
    if (state != c.WL_KEYBOARD_KEY_STATE_PRESSED) return;
    const key = keyOf(code) orelse return;
    // A window opened by it may take the focus.
    owner.pointer.serial = serial;
    // A popup that the key opens is opened on its strength.
    owner.pointer.press_serial = serial;
    owner.emit(.{ .popup = .{ .key = key } });
}

fn onKeymap(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, fd: i32, _: u32) callconv(.c) void {
    _ = std.c.close(fd);
}

fn onKeyboardEnter(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: ?*c.wl_surface, _: ?*c.wl_array) callconv(.c) void {}

fn onKeyboardLeave(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: ?*c.wl_surface) callconv(.c) void {}

fn onModifiers(_: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: u32, _: u32, _: u32, _: u32) callconv(.c) void {}

fn onRepeatInfo(_: ?*anyopaque, _: ?*c.wl_keyboard, _: i32, _: i32) callconv(.c) void {}
