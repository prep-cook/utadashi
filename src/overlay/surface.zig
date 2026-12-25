//! One layer surface from creation to destruction. A layer surface cannot change
//! its monitor, and only a new one is told the size of the output again, so moving to
//! another monitor and a change of this one replace it.

const std = @import("std");
const types = @import("types");
const c = @import("c");
const geometry = @import("geometry.zig");
const Output = @import("outputs.zig").Output;
const Overlay = @import("overlay.zig").Overlay;
const Rect = geometry.Rect;

const anchor_place = c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT;
const anchor_all = anchor_place | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM | c.ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT;

/// What a surface needs for a scale that is no whole number.
pub const Fractional = struct {
    scale: *c.wp_fractional_scale_v1,
    viewport: *c.wp_viewport,

    /// For `surface`, whose scale `listener` is told. Null where the compositor cannot do it.
    pub fn create(owner: *Overlay, surface: *c.wl_surface, listener: *const c.wp_fractional_scale_v1_listener) !?Fractional {
        const manager = owner.globals.fractional_scale orelse return null;
        const viewporter = owner.globals.viewporter orelse return null;
        const scale = c.wp_fractional_scale_manager_v1_get_fractional_scale(manager, surface) orelse return error.OutOfMemory;
        errdefer c.wp_fractional_scale_v1_destroy(scale);
        const viewport = c.wp_viewporter_get_viewport(viewporter, surface) orelse return error.OutOfMemory;
        _ = c.wp_fractional_scale_v1_add_listener(scale, listener, owner);
        return .{ .scale = scale, .viewport = viewport };
    }

    /// Before the surface.
    pub fn destroy(self: Fractional) void {
        c.wp_fractional_scale_v1_destroy(self.scale);
        c.wp_viewport_destroy(self.viewport);
    }
};

/// Gives `surface`, of the logical `size`, a buffer drawn at `scale` in 120ths. Takes effect
/// with the next commit.
pub fn attachScaled(surface: *c.wl_surface, buffer: *c.wl_buffer, size: types.Size, scale: u32, viewport: ?*c.wp_viewport) void {
    if (viewport) |found| {
        c.wp_viewport_set_destination(found, @intCast(size.width), @intCast(size.height));
    } else c.wl_surface_set_buffer_scale(surface, @intCast(scale / 120));
    c.wl_surface_attach(surface, buffer, 0, 0);
    c.wl_surface_damage_buffer(surface, 0, 0, std.math.maxInt(i32), std.math.maxInt(i32));
}

pub const Surface = struct {
    proxy: *c.wl_surface,
    layer: *c.zwlr_layer_surface_v1,
    /// Both or neither: a fractional buffer needs the viewport to be scaled back.
    fractional: ?Fractional = null,
    /// Null until the compositor has shown a surface that it placed itself.
    output: ?*Output,
    /// In 120ths. KWin tells a new surface its scale unless that is 1.
    scale: u32 = 120,
    /// The scale `area` holds for. Until the compositor tells one, that of the surface
    /// before on the same output, or 1.
    measured_scale: u32,
    /// The last scale told is another than `area` holds for.
    rescaled: bool = false,
    /// The output has changed, so another surface has to take over.
    outdated: bool = false,
    /// The output's logical size. Null until the first configure.
    area: ?types.Size = null,
    /// What the compositor was last told. Null until the first picture.
    rect: ?Rect = null,
    /// The place of the card that `rect` was worked out for.
    anchor: geometry.Point = .{ .x = 0, .y = 0 },
    /// Where on the surface the card is, as of the last commit of a picture.
    card: Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 },
    /// The input region the compositor was last told, with `rect`.
    input: geometry.Input = @splat(null),
    /// Until the compositor has shown the last commit. The next one waits for it: a second
    /// one for the same refresh would drop the first, and the panel would move unevenly.
    frame: ?*c.wl_callback = null,
    /// A configure has been acknowledged, which takes effect with the next commit.
    acknowledged: bool = false,

    /// `owner` receives the events and must stay where it is.
    pub fn create(owner: *Overlay, output: ?*Output, measured_scale: u32) !Surface {
        const globals = &owner.globals;
        const proxy = c.wl_compositor_create_surface(globals.compositor) orelse return error.OutOfMemory;
        errdefer c.wl_surface_destroy(proxy);
        const target = if (output) |o| o.proxy else null;
        const layer = c.zwlr_layer_shell_v1_get_layer_surface(globals.layer_shell, proxy, target, c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, "utadashi") orelse return error.OutOfMemory;
        errdefer c.zwlr_layer_surface_v1_destroy(layer);
        var self: Surface = .{ .proxy = proxy, .layer = layer, .output = output, .measured_scale = measured_scale };
        if (try Fractional.create(owner, proxy, &fractional_listener)) |fractional| {
            self.fractional = fractional;
        } else if (output) |o| {
            self.scale = o.scale * 120;
            self.measured_scale = self.scale;
        }
        _ = c.wl_surface_add_listener(proxy, &surface_listener, owner);
        _ = c.zwlr_layer_surface_v1_add_listener(layer, &layer_listener, owner);
        // -1: use the whole output instead of the part panels leave free, and reserve nothing.
        c.zwlr_layer_surface_v1_set_exclusive_zone(layer, -1);
        // Tied to all four edges with size 0, it is configured to fill the output. wl_output
        // only has the mode in physical pixels and the scale rounded up.
        c.zwlr_layer_surface_v1_set_anchor(layer, anchor_all);
        c.zwlr_layer_surface_v1_set_size(layer, 0, 0);
        c.wl_surface_commit(proxy);
        return self;
    }

    pub fn destroy(self: *Surface) void {
        if (self.frame) |frame| c.wl_callback_destroy(frame);
        if (self.fractional) |fractional| fractional.destroy();
        c.zwlr_layer_surface_v1_destroy(self.layer);
        c.wl_surface_destroy(self.proxy);
    }

    /// Takes effect with the next commit.
    pub fn setRect(self: *Surface, rect: Rect) void {
        c.zwlr_layer_surface_v1_set_anchor(self.layer, anchor_place);
        c.zwlr_layer_surface_v1_set_size(self.layer, rect.width, rect.height);
        c.zwlr_layer_surface_v1_set_margin(self.layer, rect.y, 0, 0, rect.x);
        self.rect = rect;
    }

    /// Takes effect with the next commit.
    pub fn setInput(self: *Surface, compositor: ?*c.struct_wl_compositor, input: geometry.Input) !void {
        const region = c.wl_compositor_create_region(compositor) orelse return error.OutOfMemory;
        defer c.wl_region_destroy(region);
        for (input) |part| {
            const rect = part orelse continue;
            c.wl_region_add(region, rect.x, rect.y, @intCast(rect.width), @intCast(rect.height));
        }
        c.wl_surface_set_input_region(self.proxy, region);
        self.input = input;
    }

    /// Takes effect with the next commit.
    pub fn attach(self: *Surface, buffer: *c.wl_buffer) void {
        attachScaled(self.proxy, buffer, self.rect.?.size(), self.scale, if (self.fractional) |found| found.viewport else null);
    }

    /// Commits what the surface was told since the last time. Not while `frame` is awaited.
    pub fn commit(self: *Surface, owner: *Overlay) !void {
        self.frame = c.wl_surface_frame(self.proxy) orelse return error.OutOfMemory;
        _ = c.wl_callback_add_listener(self.frame, &frame_listener, owner);
        c.wl_surface_commit(self.proxy);
        self.acknowledged = false;
    }
};

const surface_listener: c.struct_wl_surface_listener = .{ .enter = onEnter, .leave = onLeave };
const layer_listener: c.struct_zwlr_layer_surface_v1_listener = .{ .configure = onConfigure, .closed = onClosed };
const fractional_listener: c.struct_wp_fractional_scale_v1_listener = .{ .preferred_scale = onPreferredScale };
const frame_listener: c.struct_wl_callback_listener = .{ .done = onFrame };

// These objects are destroyed with the surface and libwayland drops events for
// destroyed objects, so every event below belongs to the current surface.

fn onEnter(data: ?*anyopaque, _: ?*c.wl_surface, proxy: ?*c.wl_output) callconv(.c) void {
    const owner: *Overlay = .from(data);
    for (owner.outputs.items) |output| {
        if (output.proxy == proxy) owner.surfaceEntered(output);
    }
}

fn onLeave(_: ?*anyopaque, _: ?*c.wl_surface, _: ?*c.wl_output) callconv(.c) void {}

fn onConfigure(data: ?*anyopaque, layer: ?*c.zwlr_layer_surface_v1, serial: u32, width: u32, height: u32) callconv(.c) void {
    const owner: *Overlay = .from(data);
    const surface = &owner.surface.?;
    c.zwlr_layer_surface_v1_ack_configure(layer, serial);
    // Placed, it only hears back what it asked for.
    if (surface.rect != null) {
        surface.acknowledged = true;
        return;
    }
    surface.area = .{ .width = width, .height = height };
    owner.frame_due = true;
}

fn onClosed(data: ?*anyopaque, _: ?*c.zwlr_layer_surface_v1) callconv(.c) void {
    Overlay.from(data).surfaceClosed();
}

fn onPreferredScale(data: ?*anyopaque, _: ?*c.wp_fractional_scale_v1, scale: u32) callconv(.c) void {
    Overlay.from(data).setScale(scale);
}

fn onFrame(data: ?*anyopaque, callback: ?*c.wl_callback, _: u32) callconv(.c) void {
    const owner: *Overlay = .from(data);
    c.wl_callback_destroy(callback);
    owner.surface.?.frame = null;
    owner.frame_due = true;
}
