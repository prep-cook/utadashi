//! The label of a button of the bar: a subsurface of the panel's surface.
//!
//! What it is told waits for the panel's next commit, so it changes together with the
//! highlight of its button, and it goes where the panel goes. It may reach out of the panel's
//! surface, which needs no room for it.

const std = @import("std");
const types = @import("types");
const c = @import("c");
const geometry = @import("geometry.zig");
const surface_file = @import("surface.zig");
const Buffers = @import("buffers.zig").Buffers;
const Overlay = @import("overlay.zig").Overlay;
const Surface = surface_file.Surface;

/// A label to show: its surface's size and place on the panel's surface, and a number that is
/// another one for another picture.
pub const Spot = struct { size: types.Size, x: i32, y: i32, look: u64 };

const Picture = struct { look: u64, size: types.Size, scale: u32 };

pub const Label = struct {
    proxy: *c.wl_surface,
    role: *c.wl_subsurface,
    /// Where the panel has one, whose scale is the label's too.
    viewport: ?*c.wp_viewport,
    buffers: Buffers = .{},
    place: [2]i32 = .{ 0, 0 },
    /// Null while it is hidden.
    shown: ?Picture = null,

    /// Null where the compositor has no subsurfaces.
    pub fn create(owner: *Overlay, panel: *const Surface) !?Label {
        const globals = &owner.globals;
        const subcompositor = globals.subcompositor orelse return null;
        const proxy = c.wl_compositor_create_surface(globals.compositor) orelse return error.OutOfMemory;
        errdefer c.wl_surface_destroy(proxy);
        const role = c.wl_subcompositor_get_subsurface(subcompositor, proxy, panel.proxy) orelse return error.OutOfMemory;
        errdefer c.wl_subsurface_destroy(role);
        const region = c.wl_compositor_create_region(globals.compositor) orelse return error.OutOfMemory;
        defer c.wl_region_destroy(region);
        // Empty: the pointer is for what is under it.
        c.wl_surface_set_input_region(proxy, region);
        const viewport = if (panel.fractional != null)
            c.wp_viewporter_get_viewport(globals.viewporter, proxy) orelse return error.OutOfMemory
        else
            null;
        return .{ .proxy = proxy, .role = role, .viewport = viewport };
    }

    /// Before the panel's surface.
    pub fn destroy(self: *Label) void {
        if (self.viewport) |viewport| c.wp_viewport_destroy(viewport);
        c.wl_subsurface_destroy(self.role);
        c.wl_surface_destroy(self.proxy);
        self.buffers.deinit();
    }

    /// Draws only what is another picture than the one shown. With every buffer held it
    /// hides instead and returns false.
    pub fn show(self: *Label, owner: *Overlay, spot: Spot, scale: u32, context: anytype, comptime draw: fn (@TypeOf(context), types.Canvas) void) !bool {
        const place = [2]i32{ spot.x, spot.y };
        if (!std.meta.eql(self.place, place)) c.wl_subsurface_set_position(self.role, spot.x, spot.y);
        self.place = place;
        const picture: Picture = .{ .look = spot.look, .size = spot.size, .scale = scale };
        if (std.meta.eql(self.shown, picture)) return true;
        if (!self.buffers.available()) {
            // The one shown names another button, or is of another size.
            self.hide();
            return false;
        }
        const buffer = try self.buffers.take(owner.globals.shm.?, geometry.bufferSize(spot.size, scale));
        draw(context, buffer.canvas(scale));
        surface_file.attachScaled(self.proxy, buffer.proxy, spot.size, scale, self.viewport);
        buffer.busy = true;
        c.wl_surface_commit(self.proxy);
        self.shown = picture;
        return true;
    }

    pub fn hide(self: *Label) void {
        if (self.shown == null) return;
        c.wl_surface_attach(self.proxy, null, 0, 0);
        c.wl_surface_commit(self.proxy);
        self.shown = null;
    }
};
