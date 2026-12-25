//! How often the panel commits, and when it takes another surface, against a compositor made of the libwayland calls the
//! overlay makes. It answers when a test says so.

const std = @import("std");
const c = @import("c");
const types = @import("types");
const geometry = @import("geometry.zig");
const overlay = @import("overlay.zig");
const registry = @import("registry.zig");
const pointer = @import("pointer.zig");
const Output = @import("outputs.zig").Output;
const Overlay = overlay.Overlay;

const testing = std.testing;

/// Stands for the proxies of the objects a request can be about. The parent of a menu is
/// the `ground`, and the menu the `top`.
pub const Proxy = enum(usize) { none, display, registry, compositor, shm, layer_shell, output, seat, surface, layer, fractional, buffer, blur, pointer, frame, sync, ground, ground_layer, top, top_fractional, xdg_surface, xdg_popup, keyboard, positioner, subsurface, other };

/// A request about a menu, in the order they came.
pub const Asked = struct { on: Proxy, what: enum { made, destroyed, committed, grabbed, parented }, serial: c_int = 0 };
pub var menu_log: std.ArrayList(Asked) = .empty;
var live: std.EnumSet(Proxy) = .empty;

pub var commits: usize = 0;
/// How many objects of a kind have been made.
pub var made: std.EnumArray(Proxy, usize) = .initFill(0);
/// The same of a menu's parent.
pub var ground: [2]c_int = @splat(0);
/// What the last popup was told about its place.
pub var positioner: struct { rect: [4]c_int = @splat(0), anchor: c_uint = 0, gravity: c_uint = 0, adjustment: c_uint = 0 } = .{};
/// What a label was told: its surface is the `ground` where there is no menu.
pub var label: struct { place: [2]c_int = @splat(0), moves: usize = 0, attached: ?bool = null, commits: usize = 0 } = .{};
/// From `set_margin`, by the last commit: where the panel is.
var told: [2]c_int = @splat(0);
pub var place: [2]c_int = @splat(0);
pub var listeners: std.EnumArray(Proxy, ?[*]const ?*const anyopaque) = .initFill(null);
pub var owners: std.EnumArray(Proxy, ?*anyopaque) = .initFill(null);

// `wl_proxy_marshal_flags` is variadic; the arguments a test looks at come after `flags`.
export fn wl_proxy_marshal_flags(proxy: usize, opcode: u32, interface: ?*const c.wl_interface, _: u32, flags: u32, first: c_int, second: c_int, third: c_int, last: c_int) callconv(.c) usize {
    const on = std.enums.fromInt(Proxy, proxy) orelse .other;
    if (on == .surface and opcode == c.WL_SURFACE_COMMIT) {
        commits += 1;
        place = told;
    }
    if (on == .layer and opcode == c.ZWLR_LAYER_SURFACE_V1_SET_MARGIN) told = .{ last, first };
    if (on == .ground_layer and opcode == c.ZWLR_LAYER_SURFACE_V1_SET_MARGIN) ground = .{ last, first };
    if ((on == .ground or on == .top) and opcode == c.WL_SURFACE_COMMIT) note(.{ .on = on, .what = .committed });
    if (on == .positioner) switch (opcode) {
        c.XDG_POSITIONER_SET_ANCHOR_RECT => positioner.rect = .{ first, second, third, last },
        c.XDG_POSITIONER_SET_ANCHOR => positioner.anchor = @bitCast(first),
        c.XDG_POSITIONER_SET_GRAVITY => positioner.gravity = @bitCast(first),
        c.XDG_POSITIONER_SET_CONSTRAINT_ADJUSTMENT => positioner.adjustment = @bitCast(first),
        else => {},
    };
    if (on == .subsurface and opcode == c.WL_SUBSURFACE_SET_POSITION) {
        label.place = .{ first, second };
        label.moves += 1;
    }
    if (on == .ground and opcode == c.WL_SURFACE_ATTACH) label.attached = first != 0;
    if (on == .ground and opcode == c.WL_SURFACE_COMMIT) label.commits += 1;
    if (on == .xdg_popup and opcode == c.XDG_POPUP_GRAB) note(.{ .on = on, .what = .grabbed, .serial = second });
    if (on == .ground_layer and opcode == c.ZWLR_LAYER_SURFACE_V1_GET_POPUP) note(.{ .on = on, .what = .parented });
    if (flags & c.WL_MARSHAL_FLAG_DESTROY != 0) wl_proxy_destroy(proxy);
    if (interface == null) return 0;
    const name = std.mem.span(interface.?.name);
    const new: Proxy = if (std.mem.eql(u8, name, "wl_callback")) (if (on == .surface) .frame else .sync) else kindOf(name);
    made.getPtr(new).* += 1;
    live.insert(new);
    if (ofMenu(new)) note(.{ .on = new, .what = .made });
    return @backingInt(new);
}
/// The panel's come first.
fn kindOf(name: []const u8) Proxy {
    const kind = kinds.get(name) orelse return .other;
    if (!live.contains(kind)) return kind;
    return switch (kind) {
        .surface => if (live.contains(.ground)) .top else .ground,
        .layer => .ground_layer,
        .fractional => .top_fractional,
        else => kind,
    };
}
fn ofMenu(proxy: Proxy) bool {
    return @backingInt(proxy) >= @backingInt(Proxy.ground) and @backingInt(proxy) <= @backingInt(Proxy.keyboard);
}
fn note(asked: Asked) void {
    menu_log.append(testing.allocator, asked) catch @panic("out of memory");
}
const kinds: std.StaticStringMap(Proxy) = .initComptime(.{
    .{ "wl_surface", .surface },
    .{ "zwlr_layer_surface_v1", .layer },
    .{ "wp_fractional_scale_v1", .fractional },
    .{ "wl_buffer", .buffer },
    .{ "org_kde_kwin_blur", .blur },
    .{ "wl_pointer", .pointer },
    .{ "xdg_surface", .xdg_surface },
    .{ "xdg_popup", .xdg_popup },
    .{ "wl_keyboard", .keyboard },
    .{ "xdg_positioner", .positioner },
    .{ "wl_subsurface", .subsurface },
});
export fn wl_proxy_add_listener(proxy: usize, listener: [*]const ?*const anyopaque, data: ?*anyopaque) callconv(.c) c_int {
    const on: Proxy = @fromBackingInt(proxy);
    listeners.set(on, listener);
    owners.set(on, data);
    return 0;
}
export fn wl_proxy_destroy(proxy: usize) callconv(.c) void {
    if (proxy == @backingInt(Proxy.frame)) listeners.set(.frame, null);
    if (proxy == @backingInt(Proxy.sync)) listeners.set(.sync, null);
    const on = std.enums.fromInt(Proxy, proxy) orelse return;
    live.remove(on);
    if (ofMenu(on)) {
        listeners.set(on, null);
        note(.{ .on = on, .what = .destroyed });
    }
}
export fn wl_proxy_get_version(_: usize) callconv(.c) u32 {
    return 8;
}
export fn wl_display_dispatch_pending(_: usize) callconv(.c) c_int {
    return 0;
}
export fn wl_display_prepare_read(_: usize) callconv(.c) c_int {
    return 0;
}
export fn wl_display_flush(_: usize) callconv(.c) c_int {
    return 0;
}

pub fn listenerOf(comptime Listener: type, proxy: Proxy) *const Listener {
    return @ptrCast(@alignCast(listeners.get(proxy).?));
}

/// Tells that what was asked for has happened. False when nothing was asked for.
pub fn answer(callback: Proxy) bool {
    if (listeners.get(callback) == null) return false;
    listenerOf(c.struct_wl_callback_listener, callback).done.?(owners.get(callback), @ptrFromInt(@backingInt(callback)), 0);
    return true;
}

pub const monitor: types.Size = .{ .width = 1920, .height = 1080 };
/// In the middle of the monitor, three quarters of the way down.
pub const layout: overlay.Layout = .{ .surface = .{ .x = 720, .y = 688, .width = 480, .height = 226 }, .card = .{ .x = 40, .y = 72, .width = 400, .height = 100 } };

/// An overlay with its panel on screen, at rest, and the mouse.
pub const Desk = struct {
    panel: *Overlay,
    output: Output,

    pub fn init(self: *Desk) !void {
        commits = 0;
        listeners = .initFill(null);
        live = .empty;
        self.output = .{ .proxy = @ptrFromInt(@backingInt(Proxy.output)), .global = 0, .name = "A", .ready = true };
        self.panel = try testing.allocator.create(Overlay);
        self.panel.* = .{
            .gpa = testing.allocator,
            .display = @ptrFromInt(@backingInt(Proxy.display)),
            .registry = @ptrFromInt(@backingInt(Proxy.registry)),
            .placement = .{ .output = try testing.allocator.dupe(u8, "A"), .x = 0.5, .y = 0.75 },
        };
        self.panel.globals.compositor = @ptrFromInt(@backingInt(Proxy.compositor));
        self.panel.globals.shm = @ptrFromInt(@backingInt(Proxy.shm));
        self.panel.globals.layer_shell = @ptrFromInt(@backingInt(Proxy.layer_shell));
        self.panel.globals.fractional_scale = @ptrFromInt(@backingInt(Proxy.other));
        self.panel.globals.viewporter = @ptrFromInt(@backingInt(Proxy.other));
        self.panel.blur.kde = @ptrFromInt(@backingInt(Proxy.other));
        try self.panel.setBlur(&.{.{ .rect = layout.card, .radius = 20 }});
        try self.panel.outputs.append(testing.allocator, &self.output);
        pointer.seat_listener.capabilities.?(self.panel, @ptrFromInt(@backingInt(Proxy.seat)), c.WL_SEAT_CAPABILITY_POINTER);
        self.panel.show();
        try self.settle();
        self.configure(monitor);
        try testing.expect(try self.draw());
        self.configure(layout.surface.size());
        while (answer(.frame)) try self.settle();
        commits = 0;
        made = .initFill(0);
    }

    pub fn deinit(self: *Desk) void {
        const panel = self.panel;
        panel.retire();
        panel.blur.deinit(testing.allocator);
        panel.outputs.deinit(testing.allocator);
        panel.events.deinit(testing.allocator);
        testing.allocator.free(panel.placement.output);
        testing.allocator.destroy(panel);
        menu_log.clearAndFree(testing.allocator);
    }

    pub fn configure(_: *Desk, size: types.Size) void {
        const listener = listenerOf(c.struct_zwlr_layer_surface_v1_listener, .layer);
        listener.configure.?(owners.get(.layer), @ptrFromInt(@backingInt(Proxy.layer)), 0, size.width, size.height);
    }

    /// The scale for the surface, in 120ths.
    pub fn tell(_: *Desk, scale: u32) void {
        listenerOf(c.struct_wp_fractional_scale_v1_listener, .fractional).preferred_scale.?(owners.get(.fractional), @ptrFromInt(@backingInt(Proxy.fractional)), scale);
    }

    /// The output has another mode.
    fn changeMode(self: *Desk) void {
        registry.output_listener.mode.?(self.panel, self.output.proxy, 0, 0, 0, 0);
        registry.output_listener.done.?(self.panel, self.output.proxy);
    }

    /// The mouse at `x`, `y` on the output, told after the answer to a move made before.
    pub fn move(self: *Desk, x: f64, y: f64) void {
        _ = answer(.sync);
        const listener = listenerOf(c.struct_wl_pointer_listener, .pointer);
        const at = [2]c.wl_fixed_t{ c.wl_fixed_from_double(x - @as(f64, @floatFromInt(place[0]))), c.wl_fixed_from_double(y - @as(f64, @floatFromInt(place[1]))) };
        if (!self.panel.pointer.inside) {
            listener.enter.?(self.panel, @ptrFromInt(@backingInt(Proxy.pointer)), 0, @ptrFromInt(@backingInt(Proxy.surface)), at[0], at[1]);
        } else listener.motion.?(self.panel, @ptrFromInt(@backingInt(Proxy.pointer)), 0, at[0], at[1]);
    }

    pub fn press(self: *Desk, down: bool) void {
        self.button(overlay.left_button, down, 0);
    }

    pub fn button(self: *Desk, code: u32, down: bool, serial: u32) void {
        const listener = listenerOf(c.struct_wl_pointer_listener, .pointer);
        listener.button.?(self.panel, @ptrFromInt(@backingInt(Proxy.pointer)), serial, 0, code, @intFromBool(down));
    }

    pub fn draw(self: *Desk) !bool {
        if (!self.panel.hasRoom()) return false;
        try self.panel.present(layout, self, paint);
        return true;
    }

    pub fn paint(_: *Desk, _: types.Canvas) void {}

    /// What `main` does each turn, with nothing new to draw.
    pub fn settle(self: *Desk) !void {
        while (try self.panel.prepare() == null) {
            while (self.panel.nextEvent()) |_| {}
        }
    }
};

test "a second picture for the same refresh waits for the next one" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    try testing.expect(try desk.draw());
    // The pointer came to a button, and now it is pressed.
    try testing.expect(!try desk.draw());
    try desk.settle();
    try testing.expectEqual(1, commits);
    try testing.expect(answer(.frame));
    try testing.expect(try desk.draw());
    try testing.expectEqual(2, commits);
}

test "a drag moves the panel once a refresh, to where the pointer is by then" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    const start = place;
    desk.move(900, 800);
    desk.press(true);
    desk.panel.beginDrag();
    for (1..6) |refresh| {
        const before = commits;
        for (1..5) |i| {
            // The answer to the move before says nothing about a refresh.
            desk.move(900 + @as(f64, @floatFromInt(refresh * 10 + i)), 800);
            try desk.settle();
        }
        try testing.expect(commits - before <= 1);
        _ = answer(.frame);
        try desk.settle();
        try testing.expectEqual(start[0] + @as(c_int, @intCast(refresh * 10 + 4)), place[0]);
        _ = answer(.sync);
        _ = answer(.frame);
        try desk.settle();
    }
    // Let go between two refreshes, it still ends where the pointer was.
    desk.move(1000, 700);
    try desk.settle();
    desk.move(1010, 690);
    desk.press(false);
    try desk.settle();
    _ = answer(.frame);
    try desk.settle();
    try testing.expectEqual([2]c_int{ start[0] + 110, start[1] - 110 }, place);
    try testing.expectApproxEqAbs((960.0 + 110.0) / 1920.0, desk.panel.placement.x, 0.0001);
}

test "an acknowledged configure goes out with the next refresh, and then the panel rests" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    try testing.expect(try desk.draw());
    desk.configure(layout.surface.size());
    try desk.settle();
    try testing.expectEqual(1, commits);
    _ = answer(.frame);
    try desk.settle();
    try testing.expectEqual(2, commits);
    for (0..5) |_| {
        _ = answer(.frame);
        try desk.settle();
    }
    try testing.expectEqual(2, commits);
    try testing.expect(!answer(.frame));
}

test "a picture that brings another place takes the panel there for good" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    var moved = layout;
    moved.surface.x = -40;
    moved.place = .{ .x = 200, .y = 810 };
    try desk.panel.present(moved, &desk, Desk.paint);
    try testing.expectApproxEqAbs(200.0 / 1920.0, desk.panel.placement.x, 0.0001);
    try testing.expectEqual(0.75, desk.panel.placement.y);
    _ = answer(.frame);
    try desk.settle();
    try testing.expectEqual(1, commits);
    try testing.expectEqual(-40, place[0]);
}

test "with every buffer held there is no room for a picture until one is released" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    while (desk.panel.buffers.available()) {
        try testing.expect(try desk.draw());
        try testing.expect(answer(.frame));
        try desk.settle();
    }
    try testing.expect(!desk.panel.hasRoom());
    try testing.expectEqual(0, (try desk.panel.prepare()).? & std.posix.POLL.OUT);
    listenerOf(c.struct_wl_buffer_listener, .buffer).release.?(owners.get(.buffer), @ptrFromInt(@backingInt(Proxy.buffer)));
    try testing.expectEqual(null, try desk.panel.prepare());
    try testing.expectEqual(.frame, desk.panel.nextEvent().?);
    try testing.expect(try desk.draw());
}

/// Half as large in each direction, as with scale 2.
const half: types.Size = .{ .width = 960, .height = 540 };

test "an output that changes gets one new surface, which has the place and the blur of the old one" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    // Its frame callback never comes, as for a surface that is not seen.
    try testing.expect(try desk.draw());
    desk.tell(240);
    desk.changeMode();
    // The answer to the picture, on its way since before the change.
    desk.configure(layout.surface.size());
    try desk.settle();
    try testing.expectEqual(1, made.get(.surface));
    try testing.expectEqual(null, desk.panel.where());
    try testing.expect(!try desk.draw());

    desk.tell(240);
    desk.configure(half);
    try testing.expectEqual(overlay.Place{ .anchor = .{ .x = 480, .y = 405 }, .area = half }, desk.panel.where().?);
    try testing.expect(try desk.draw());
    try testing.expectEqual(1, made.get(.blur));
    try desk.settle();
    try testing.expectEqual(1, made.get(.surface));
}

test "a new surface that hears its scale only after its first picture stays, and draws in it" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    for ([_]u32{ 240, 180, 240 }, 1..) |scale, count| {
        desk.tell(scale);
        try desk.settle();
        desk.configure(half);
        try testing.expect(try desk.draw());
        desk.tell(scale);
        try testing.expectEqual(null, try desk.panel.prepare());
        try testing.expectEqual(.scale_changed, desk.panel.nextEvent().?);
        desk.tell(scale);
        try desk.settle();
        try testing.expectEqual(count, made.get(.surface));
        try testing.expectEqual(scale, desk.panel.surface.?.scale);
    }
}

test "a scale under 1, which the output rounds to the 1 it had, gets a new surface too" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    desk.tell(90);
    registry.output_listener.done.?(desk.panel, desk.output.proxy);
    try desk.settle();
    try testing.expectEqual(1, made.get(.surface));
}

test "a scale told before the size is the one the size holds for" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    desk.changeMode();
    try desk.settle();
    desk.tell(90);
    desk.configure(.{ .width = 2560, .height = 1440 });
    try testing.expect(try desk.draw());
    try desk.settle();
    try testing.expectEqual(1, made.get(.surface));
    // Back to 1, which is what the surface before had.
    desk.tell(120);
    try desk.settle();
    try testing.expectEqual(2, made.get(.surface));
}

test "a provisional scale before the final one does not replace the surface" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    desk.tell(240);
    try desk.settle();
    desk.configure(half);
    desk.tell(180);
    desk.tell(240);
    try desk.settle();
    try testing.expectEqual(1, made.get(.surface));
    try testing.expect(try desk.draw());
}

test "an output that changes before the panel is known to be on it counts" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    desk.panel.surface.?.output = null;
    desk.changeMode();
    try testing.expect(desk.panel.surface.?.outdated);
}

test "a release right after the output changed saves no place" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    desk.move(900, 800);
    desk.press(true);
    desk.panel.beginDrag();
    desk.move(1000, 700);
    desk.changeMode();
    desk.press(false);
    try desk.settle();
    desk.configure(monitor);
    try testing.expectEqual(overlay.Point{ .x = 960, .y = 810 }, desk.panel.where().?.anchor);
}

test "an output that changes again between the size and the picture is measured again" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    desk.tell(180);
    try desk.settle();
    desk.tell(180);
    desk.configure(.{ .width = 1280, .height = 720 });
    desk.tell(240);
    try desk.settle();
    try testing.expectEqual(null, desk.panel.where());
    desk.tell(240);
    // Still without a size, it is told the new one as it is.
    desk.changeMode();
    try desk.settle();
    desk.configure(half);
    try testing.expectEqual(half, desk.panel.where().?.area);
    try testing.expect(try desk.draw());
    try testing.expectEqual(2, made.get(.surface));
}

test "an output that changes while the panel is hidden, or just before, is measured when it is shown" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    desk.tell(240);
    desk.panel.hide();
    try testing.expect(!answer(.frame) and !answer(.sync));
    desk.changeMode();
    try desk.settle();
    try testing.expectEqual(0, made.get(.surface));
    desk.panel.show();
    try desk.settle();
    desk.configure(half);
    try testing.expect(try desk.draw());
    // What changed while it was hidden is over.
    registry.output_listener.done.?(desk.panel, desk.output.proxy);
    try desk.settle();
    try testing.expectEqual(1, made.get(.surface));
}

test "an output that changes ends a drag, and the panel is where it was before" {
    var desk: Desk = undefined;
    try desk.init();
    defer desk.deinit();
    desk.move(900, 800);
    desk.press(true);
    desk.panel.beginDrag();
    desk.move(1000, 700);
    try desk.settle();
    desk.changeMode();
    try desk.settle();
    try testing.expect(!desk.panel.dragging());
    // The release goes to a surface that is gone.
    desk.press(false);
    desk.configure(monitor);
    try testing.expectEqual(overlay.Point{ .x = 960, .y = 810 }, desk.panel.where().?.anchor);
    try testing.expect(try desk.draw());
    _ = answer(.frame);
    try desk.settle();
    try testing.expectEqual([2]c_int{ 720, 688 }, place);
}
