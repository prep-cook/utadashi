//! What the windows and the desktop tell each other through GTK on Linux: where the window buttons
//! stand, and which program the windows are of. nanoui loads GTK at run time and links none of it,
//! so what is called here is looked up once nanoui has started GTK.

const std = @import("std");
const button_layout = @import("button_layout.zig");

const property = "gtk-decoration-layout";
const changed_signal = "notify::" ++ property;

const GetDefault = *const fn () callconv(.c) ?*anyopaque;
const Get = *const fn (*anyopaque, [*:0]const u8, ...) callconv(.c) void;
const Notify = *const fn (*anyopaque, *anyopaque, ?*anyopaque) callconv(.c) void;
const Connect = *const fn (*anyopaque, [*:0]const u8, Notify, ?*anyopaque, ?*anyopaque, c_uint) callconv(.c) c_ulong;
const Disconnect = *const fn (*anyopaque, c_ulong) callconv(.c) void;
const SetName = *const fn ([*:0]const u8) callconv(.c) void;
const Free = *const fn (?*anyopaque) callconv(.c) void;

/// The layout of the buttons, kept up to date between `start` and `stop`. It must not move then.
pub const DesktopButtons = struct {
    layout: button_layout.Layout = button_layout.default,
    /// GTK's settings object, null when there is none to watch.
    settings: ?*anyopaque = null,
    signal: c_ulong = 0,
    context: ?*anyopaque = null,
    /// Told after a change.
    redraw: ?*const fn (?*anyopaque) callconv(.c) void = null,

    pub fn start(self: *DesktopButtons, context: ?*anyopaque, redraw: *const fn (?*anyopaque) callconv(.c) void) void {
        const settings = find(GetDefault, "gtk_settings_get_default")() orelse return;
        self.settings = settings;
        self.context = context;
        self.redraw = redraw;
        self.signal = find(Connect, "g_signal_connect_data")(settings, changed_signal, changed, self, null, 0);
        self.read();
    }

    pub fn stop(self: *DesktopButtons) void {
        const settings = self.settings orelse return;
        find(Disconnect, "g_signal_handler_disconnect")(settings, self.signal);
        self.settings = null;
    }

    fn read(self: *DesktopButtons) void {
        var text: ?[*:0]u8 = null;
        find(Get, "g_object_get")(self.settings.?, property, &text, @as(?*anyopaque, null));
        defer find(Free, "g_free")(text);
        self.layout = button_layout.parse(if (text) |found| std.mem.span(found) else "");
    }

    fn changed(_: *anyopaque, _: *anyopaque, data: ?*anyopaque) callconv(.c) void {
        const self: *DesktopButtons = @ptrCast(@alignCast(data.?));
        self.read();
        self.redraw.?(self.context);
    }
};

/// Gives the windows the name of the program's desktop file, by which a desktop finds their icon.
/// Only windows opened later have it.
pub fn nameWindows(id: [*:0]const u8) void {
    find(SetName, "g_set_prgname")(id);
}

/// A function of the GTK that is loaded, which has all of those asked for here.
fn find(comptime Function: type, name: [*:0]const u8) Function {
    return @ptrCast(@alignCast(std.c.dlsym(null, name).?));
}
