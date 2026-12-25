//! What the compositor offers: the globals the panel needs and the monitors as they
//! come, change and go.

const std = @import("std");
const c = @import("c");
const blur = @import("blur.zig");
const pointer = @import("pointer.zig");
const Output = @import("outputs.zig").Output;
const overlay = @import("overlay.zig");
const Overlay = overlay.Overlay;
const Error = overlay.Error;

/// `open` fails without the first three.
pub const Globals = struct {
    compositor: ?*c.struct_wl_compositor = null,
    shm: ?*c.struct_wl_shm = null,
    layer_shell: ?*c.struct_zwlr_layer_shell_v1 = null,
    viewporter: ?*c.struct_wp_viewporter = null,
    fractional_scale: ?*c.struct_wp_fractional_scale_manager_v1 = null,
    output_manager: ?*c.struct_zxdg_output_manager_v1 = null,
    cursor_shape: ?*c.struct_wp_cursor_shape_manager_v1 = null,
    activation: ?*c.struct_xdg_activation_v1 = null,
    shell: ?*c.struct_xdg_wm_base = null,
    subcompositor: ?*c.struct_wl_subcompositor = null,
};

pub const listener: c.struct_wl_registry_listener = .{ .global = onGlobal, .global_remove = onGlobalRemove };
pub const output_listener: c.struct_wl_output_listener = .{
    .geometry = onOutputGeometry,
    .mode = onOutputMode,
    .done = onOutputDone,
    .scale = onOutputScale,
    .name = onOutputName,
    .description = onOutputDescription,
};

pub const logical_listener: c.struct_zxdg_output_v1_listener = .{
    .logical_position = onLogicalPosition,
    .logical_size = onLogicalSize,
    .done = onLogicalDone,
    .name = onLogicalName,
    .description = onLogicalName,
};

const shell_listener: c.struct_xdg_wm_base_listener = .{ .ping = onPing };

const Global = struct { name: u32, interface: []const u8, version: u32 };

/// The versions are the lowest with what we use: `damage_buffer`, `wl_output.name`
/// and the release requests. Newer ones would add events we do not listen to, the
/// seat's apart.
fn onGlobal(data: ?*anyopaque, _: ?*c.wl_registry, name: u32, interface: [*c]const u8, version: u32) callconv(.c) void {
    const self: *Overlay = .from(data);
    const global: Global = .{ .name = name, .interface = std.mem.span(interface), .version = version };
    if (bind(self, global, &c.wl_compositor_interface, 4)) |proxy| {
        self.globals.compositor = @ptrCast(proxy);
    } else if (bind(self, global, &c.wl_subcompositor_interface, 1)) |proxy| {
        self.globals.subcompositor = @ptrCast(proxy);
    } else if (bind(self, global, &c.wl_shm_interface, 1)) |proxy| {
        self.globals.shm = @ptrCast(proxy);
    } else if (bind(self, global, &c.zwlr_layer_shell_v1_interface, 1)) |proxy| {
        self.globals.layer_shell = @ptrCast(proxy);
    } else if (bind(self, global, &c.wp_viewporter_interface, 1)) |proxy| {
        self.globals.viewporter = @ptrCast(proxy);
    } else if (bind(self, global, &c.wp_fractional_scale_manager_v1_interface, 1)) |proxy| {
        self.globals.fractional_scale = @ptrCast(proxy);
    } else if (bind(self, global, &c.zxdg_output_manager_v1_interface, 1)) |proxy| {
        self.globals.output_manager = @ptrCast(proxy);
        // The outputs announced before it.
        for (self.outputs.items) |output| measure(self, output) catch |err| self.fail(err);
    } else if (bind(self, global, &c.wp_cursor_shape_manager_v1_interface, 1)) |proxy| {
        self.globals.cursor_shape = @ptrCast(proxy);
    } else if (bind(self, global, &c.xdg_activation_v1_interface, 1)) |proxy| {
        self.globals.activation = @ptrCast(proxy);
    } else if (bind(self, global, &c.xdg_wm_base_interface, 1)) |proxy| {
        self.globals.shell = @ptrCast(proxy);
        _ = c.xdg_wm_base_add_listener(self.globals.shell, &shell_listener, null);
    } else if (bind(self, global, &c.ext_background_effect_manager_v1_interface, 1)) |proxy| {
        blur.bindEffects(self, @ptrCast(proxy));
    } else if (bind(self, global, &c.org_kde_kwin_blur_manager_interface, 1)) |proxy| {
        blur.bindKde(self, @ptrCast(proxy), name);
    } else if (bind(self, global, &c.wl_output_interface, 4)) |proxy| {
        addOutput(self, @ptrCast(proxy), name) catch |err| self.fail(err);
    } else if (self.seat == null) {
        // 8 brings `axis_value120`; 3 is the least with the release requests.
        self.seat = @ptrCast(bind(self, global, &c.wl_seat_interface, std.math.clamp(version, 3, 8)) orelse return);
        _ = c.wl_seat_add_listener(self.seat, &pointer.seat_listener, self);
    }
}

fn onGlobalRemove(data: ?*anyopaque, _: ?*c.wl_registry, name: u32) callconv(.c) void {
    const self: *Overlay = .from(data);
    blur.globalRemoved(self, name);
    for (self.outputs.items, 0..) |output, i| {
        if (output.global == name) return removeOutput(self, i);
    }
}

fn bind(self: *Overlay, global: Global, interface: *const c.struct_wl_interface, version: u32) ?*anyopaque {
    if (!std.mem.eql(u8, global.interface, std.mem.span(interface.name)) or global.version < version) return null;
    return c.wl_registry_bind(self.registry, global.name, interface, version);
}

fn addOutput(self: *Overlay, proxy: *c.wl_output, global: u32) Error!void {
    errdefer c.wl_output_release(proxy);
    const output = try self.gpa.create(Output);
    errdefer self.gpa.destroy(output);
    output.* = .{ .proxy = proxy, .global = global };
    try self.outputs.append(self.gpa, output);
    _ = c.wl_output_add_listener(proxy, &output_listener, self);
    try measure(self, output);
}

/// Asks for the logical size of `output`, once both it and the manager are there.
fn measure(self: *Overlay, output: *Output) Error!void {
    const manager = self.globals.output_manager orelse return;
    output.logical = c.zxdg_output_manager_v1_get_xdg_output(manager, output.proxy) orelse return error.OutOfMemory;
    _ = c.zxdg_output_v1_add_listener(output.logical, &logical_listener, output);
}

fn removeOutput(self: *Overlay, index: usize) void {
    const output = self.outputs.orderedRemove(index);
    if (self.surface) |surface| {
        if (surface.output == output) self.retire();
    }
    if (self.shown_on == output) self.shown_on = null;
    destroyOutput(self, output);
    self.unsettled = true;
}

pub fn destroyOutput(self: *Overlay, output: *Output) void {
    if (output.logical) |logical| c.zxdg_output_v1_destroy(logical);
    c.wl_output_release(output.proxy);
    self.gpa.free(output.name);
    self.gpa.destroy(output);
}

fn findOutput(self: *Overlay, proxy: ?*c.wl_output) *Output {
    for (self.outputs.items) |output| {
        if (output.proxy == proxy) return output;
    }
    unreachable; // an output leaves the list together with its proxy
}

/// A client that does not answer is taken for hung.
fn onPing(_: ?*anyopaque, shell: ?*c.struct_xdg_wm_base, serial: u32) callconv(.c) void {
    c.xdg_wm_base_pong(shell, serial);
}

fn onOutputGeometry(data: ?*anyopaque, proxy: ?*c.wl_output, _: i32, _: i32, _: i32, _: i32, _: i32, _: [*c]const u8, _: [*c]const u8, _: i32) callconv(.c) void {
    // Carries the rotation.
    findOutput(.from(data), proxy).changed = true;
}

fn onOutputMode(data: ?*anyopaque, proxy: ?*c.wl_output, _: u32, _: i32, _: i32, _: i32) callconv(.c) void {
    findOutput(.from(data), proxy).changed = true;
}

fn onOutputScale(data: ?*anyopaque, proxy: ?*c.wl_output, factor: i32) callconv(.c) void {
    const output = findOutput(.from(data), proxy);
    output.scale = @intCast(factor);
    output.changed = true;
}

fn onOutputName(data: ?*anyopaque, proxy: ?*c.wl_output, name: [*c]const u8) callconv(.c) void {
    const self: *Overlay = .from(data);
    // Sent once per output.
    findOutput(self, proxy).name = self.gpa.dupe(u8, std.mem.span(name)) catch |err| return self.fail(err);
}

fn onLogicalSize(data: ?*anyopaque, _: ?*c.zxdg_output_v1, width: i32, _: i32) callconv(.c) void {
    const output: *Output = @ptrCast(@alignCast(data));
    if (width > 0) output.width = @intCast(width);
}

fn onLogicalPosition(_: ?*anyopaque, _: ?*c.zxdg_output_v1, _: i32, _: i32) callconv(.c) void {}

fn onLogicalDone(_: ?*anyopaque, _: ?*c.zxdg_output_v1) callconv(.c) void {}

fn onLogicalName(_: ?*anyopaque, _: ?*c.zxdg_output_v1, _: [*c]const u8) callconv(.c) void {}

fn onOutputDescription(_: ?*anyopaque, _: ?*c.wl_output, _: [*c]const u8) callconv(.c) void {}

fn onOutputDone(data: ?*anyopaque, proxy: ?*c.wl_output) callconv(.c) void {
    const self: *Overlay = .from(data);
    const output = findOutput(self, proxy);
    defer output.changed = false;
    if (!output.ready) {
        output.ready = true;
        self.unsettled = true;
    } else if (output.changed) {
        const surface = self.surface orelse return;
        // Until the compositor says where it put the surface, it may be on this one.
        if (surface.output != output and surface.output != null) return;
        if (surface.fractional == null and surface.output == output) self.setScale(output.scale * 120);
        self.outputChanged();
    }
}
