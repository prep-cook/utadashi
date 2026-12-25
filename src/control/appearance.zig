//! Whether the desktop is light or dark, as the portal tells it: `color-scheme` of the
//! namespace `org.freedesktop.appearance`, where 1 prefers dark, 2 light and 0 neither
//! (xdg-desktop-portal, data/org.freedesktop.portal.Settings.xml).

const std = @import("std");
const bus = @import("bus");

const destination = "org.freedesktop.portal.Desktop";
const path = "/org/freedesktop/portal/desktop";
const interface = "org.freedesktop.portal.Settings";
const namespace = "org.freedesktop.appearance";
const key = "color-scheme";
const prefer_light = 2;
const rule = "type='signal',sender='" ++ destination ++ "',path='" ++ path ++ "',interface='" ++ interface ++
    "',member='SettingChanged',arg0='" ++ namespace ++ "'";

pub const Appearance = struct {
    /// Until the portal says light, and without a portal.
    dark: bool = true,
    /// It has been told, so an answer still to come is older.
    told: bool = false,

    /// Asks, and follows every change. `self` must not move until `stop`.
    pub fn start(self: *Appearance, connection: *bus.Bus) !void {
        try connection.onSignal(self, onSignal);
        // Before the question, so that no change can come unseen between them.
        connection.addMatch(rule);
        try connection.call(.{
            .destination = destination,
            .path = path,
            .interface = interface,
            .member = "ReadOne",
            .args = &.{ .{ .string = namespace }, .{ .string = key } },
        }, self, "", onAnswer);
    }

    pub fn stop(self: *Appearance, connection: *bus.Bus) void {
        connection.cancel(self);
    }

    fn onAnswer(context: *anyopaque, _: []const u8, reply: bus.Message) void {
        const self: *Appearance = @ptrCast(@alignCast(context));
        if (self.told or reply.isError() or !reply.hasSignature("v")) return;
        var args = reply.reader();
        self.take(args.enter().?);
    }

    fn onSignal(context: *anyopaque, signal: bus.Message) void {
        const self: *Appearance = @ptrCast(@alignCast(context));
        if (!signal.isSignal(interface, "SettingChanged") or !signal.hasSignature("ssv")) return;
        var args = signal.reader();
        if (!std.mem.eql(u8, args.string().?, namespace) or !std.mem.eql(u8, args.string().?, key)) return;
        self.take(args.enter().?);
    }

    fn take(self: *Appearance, value: bus.Reader) void {
        var variant = value;
        self.dark = (variant.int() orelse return) != prefer_light;
        self.told = true;
    }
};

const testing = std.testing;
const Daemon = @import("test_daemon.zig").Daemon;

/// Stands for the portal on a private bus.
const Portal = struct {
    connection: *bus.Bus,
    owned: bool = false,
    asked: usize = 0,
    /// Says first that light is preferred now, and then answers that dark was.
    overtaken: bool = false,

    fn onName(context: *anyopaque, owned: bool) void {
        const self: *Portal = @ptrCast(@alignCast(context));
        self.owned = owned;
    }

    /// Prefers light, whatever is asked for as it should be.
    fn onMethod(context: *anyopaque, call: bus.Message) bool {
        const self: *Portal = @ptrCast(@alignCast(context));
        if (!call.isMethodCall(interface, "ReadOne")) return false;
        var args = call.reader();
        testing.expectEqualStrings(namespace, args.string().?) catch return false;
        testing.expectEqualStrings(key, args.string().?) catch return false;
        var reply = self.connection.replyTo(call);
        var out = reply.writer();
        out.variant(.{ .uint32 = if (self.overtaken) 1 else prefer_light });
        if (self.overtaken) self.tell(namespace, key, .{ .uint32 = prefer_light });
        self.connection.post(&reply);
        self.asked += 1;
        return true;
    }

    fn tell(self: *Portal, space: [:0]const u8, name: [:0]const u8, value: bus.Value) void {
        var signal = self.connection.newSignal(path, interface, "SettingChanged");
        var out = signal.writer();
        out.string(space);
        out.string(name);
        out.variant(value);
        self.connection.post(&signal);
    }
};

/// Serves both connections for a while, or until the panel hears `dark`.
fn turn(ours: *bus.Bus, theirs: *bus.Bus, appearance: *const Appearance, dark: ?bool) !void {
    for (0..200) |_| {
        for ([_]*bus.Bus{ ours, theirs }) |connection| {
            var buffer: [4]std.posix.pollfd = undefined;
            const fds = connection.pollFds(&buffer);
            _ = try std.posix.poll(fds, 1);
            try connection.dispatch(fds);
        }
        if (dark) |wanted| if (appearance.dark == wanted) return;
    }
    if (dark != null) return error.NothingHappened;
}

test "the desktop's light or dark is asked for and followed, and only that setting" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    const ours = try daemon.connect();
    defer ours.close();
    const theirs = try daemon.connect();
    defer theirs.close();
    var portal: Portal = .{ .connection = theirs };
    theirs.onMethod(&portal, Portal.onMethod);
    try theirs.requestName(destination, &portal, Portal.onName);
    var appearance: Appearance = .{};
    defer appearance.stop(ours);
    try turn(ours, theirs, &appearance, null);
    try testing.expect(portal.owned);

    try appearance.start(ours);
    try turn(ours, theirs, &appearance, false);
    portal.tell(namespace, key, .{ .uint32 = 1 });
    try turn(ours, theirs, &appearance, true);
    portal.tell(namespace, "contrast", .{ .uint32 = prefer_light });
    portal.tell("org.kde.kdeglobals.General", key, .{ .uint32 = prefer_light });
    portal.tell(namespace, key, .{ .string = "light" });
    try turn(ours, theirs, &appearance, null);
    try testing.expect(appearance.dark);
    portal.tell(namespace, key, .{ .uint32 = prefer_light });
    try turn(ours, theirs, &appearance, false);
}

test "an answer that a change has overtaken is not taken" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    const ours = try daemon.connect();
    defer ours.close();
    const theirs = try daemon.connect();
    defer theirs.close();
    var portal: Portal = .{ .connection = theirs, .overtaken = true };
    theirs.onMethod(&portal, Portal.onMethod);
    try theirs.requestName(destination, &portal, Portal.onName);
    var appearance: Appearance = .{};
    defer appearance.stop(ours);
    try turn(ours, theirs, &appearance, null);
    try appearance.start(ours);
    try turn(ours, theirs, &appearance, null);
    try testing.expectEqual(1, portal.asked);
    try testing.expect(!appearance.dark);
}

test "without a portal it is dark" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    const ours = try daemon.connect();
    defer ours.close();
    var appearance: Appearance = .{};
    defer appearance.stop(ours);
    try appearance.start(ours);
    try turn(ours, ours, &appearance, null);
    try testing.expect(appearance.dark);
}
