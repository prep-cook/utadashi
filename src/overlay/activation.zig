//! Tokens of `xdg_activation_v1`, with which a window of another program may take the
//! focus because of a click here.

const std = @import("std");
const c = @import("c");
const Overlay = @import("overlay.zig").Overlay;

const token_listener: c.xdg_activation_token_v1_listener = .{ .done = onDone };

pub const Activation = struct {
    /// Asked for and not told yet.
    pending: ?*c.xdg_activation_token_v1 = null,
    /// The newest one, owned.
    token: []const u8 = "",

    pub fn deinit(self: *Activation, gpa: std.mem.Allocator) void {
        self.forget();
        gpa.free(self.token);
    }

    /// Asks `manager` for a token on the strength of the click `serial` on `surface`.
    /// One asked for before is not told any more.
    pub fn ask(self: *Activation, owner: *Overlay, manager: *c.xdg_activation_v1, seat: *c.wl_seat, surface: *c.wl_surface, serial: u32) error{OutOfMemory}!void {
        self.forget();
        const pending = c.xdg_activation_v1_get_activation_token(manager) orelse return error.OutOfMemory;
        self.pending = pending;
        _ = c.xdg_activation_token_v1_add_listener(pending, &token_listener, owner);
        c.xdg_activation_token_v1_set_serial(pending, serial, seat);
        c.xdg_activation_token_v1_set_surface(pending, surface);
        c.xdg_activation_token_v1_commit(pending);
    }

    fn forget(self: *Activation) void {
        c.xdg_activation_token_v1_destroy(self.pending orelse return);
        self.pending = null;
    }
};

fn onDone(data: ?*anyopaque, _: ?*c.xdg_activation_token_v1, token: [*c]const u8) callconv(.c) void {
    const owner: *Overlay = .from(data);
    owner.activation.forget();
    // It goes into a message that takes only UTF-8, and the compositor promises none.
    const told = std.mem.span(token);
    const copy = owner.gpa.dupe(u8, if (std.unicode.utf8ValidateSlice(told)) told else "") catch |err| return owner.fail(err);
    owner.gpa.free(owner.activation.token);
    owner.activation.token = copy;
    owner.emit(.{ .token = copy });
}
