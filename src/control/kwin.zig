//! KWin's part in the blur strength: whether it is there to take one, and telling it
//! to read its configuration again. The names are KWin's own: `/Effects` of
//! `org.kde.KWin`, interface `org.kde.kwin.Effects` (KWin 6.8,
//! src/org.kde.kwin.Effects.xml; the blur effect's settings page calls
//! `reconfigureEffect("blur")` after saving).

const std = @import("std");
const bus = @import("bus");

const destination = "org.kde.KWin";
const path = "/Effects";
const interface = "org.kde.kwin.Effects";

pub const KWin = struct {
    /// KWin answered that it can blur. False until it has, and without KWin.
    blurs: bool = false,

    /// Asks again. `self` must not move until `stop`.
    pub fn ask(self: *KWin, connection: *bus.Bus) !void {
        self.blurs = false;
        connection.cancel(self);
        try connection.call(.{
            .destination = destination,
            .path = path,
            .interface = interface,
            .member = "isEffectSupported",
            .args = &.{.{ .string = "blur" }},
        }, self, "", onSupported);
    }

    pub fn stop(self: *KWin, connection: *bus.Bus) void {
        connection.cancel(self);
    }

    /// Has the blur effect read the strength again.
    pub fn reconfigure(self: *KWin, connection: *bus.Bus) !void {
        try connection.call(.{
            .destination = destination,
            .path = path,
            .interface = interface,
            .member = "reconfigureEffect",
            .args = &.{.{ .string = "blur" }},
        }, self, "", onReconfigured);
    }

    fn onSupported(context: *anyopaque, _: []const u8, reply: bus.Message) void {
        const self: *KWin = @ptrCast(@alignCast(context));
        if (reply.isError() or !reply.hasSignature("b")) return;
        var args = reply.reader();
        self.blurs = args.boolean().?;
    }

    fn onReconfigured(_: *anyopaque, _: []const u8, reply: bus.Message) void {
        if (reply.isError()) std.log.warn("KWin did not take the blur strength", .{});
    }
};

const testing = std.testing;
const Daemon = @import("test_daemon.zig").Daemon;

/// Stands for KWin on a private bus.
const Fake = struct {
    connection: *bus.Bus,
    owned: bool = false,
    reconfigured: usize = 0,

    fn onName(context: *anyopaque, owned: bool) void {
        const self: *Fake = @ptrCast(@alignCast(context));
        self.owned = owned;
    }

    fn onMethod(context: *anyopaque, call: bus.Message) bool {
        const self: *Fake = @ptrCast(@alignCast(context));
        const supported = call.isMethodCall(interface, "isEffectSupported");
        if (!supported and !call.isMethodCall(interface, "reconfigureEffect")) return false;
        var args = call.reader();
        testing.expectEqualStrings("blur", args.string().?) catch return false;
        var reply = self.connection.replyTo(call);
        if (supported) {
            var out = reply.writer();
            out.boolean(true);
        } else self.reconfigured += 1;
        self.connection.post(&reply);
        return true;
    }
};

/// Serves both connections until `done`, failing after two seconds.
fn turnUntil(connections: [2]*bus.Bus, context: anytype, done: fn (@TypeOf(context)) bool) !void {
    const end = bus.monotonicMs() + 2000;
    while (!done(context)) {
        if (bus.monotonicMs() > end) return error.NothingHappened;
        for (connections) |connection| {
            var buffer: [4]std.posix.pollfd = undefined;
            const fds = connection.pollFds(&buffer);
            _ = try std.posix.poll(fds, 5);
            try connection.dispatch(fds);
        }
    }
}

test "KWin is asked whether it can blur and is told to read the strength again" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    const ours = try daemon.connect();
    defer ours.close();
    const theirs = try daemon.connect();
    defer theirs.close();
    const both: [2]*bus.Bus = .{ ours, theirs };

    var kwin: KWin = .{};
    defer kwin.stop(ours);
    var fake: Fake = .{ .connection = theirs };
    theirs.onMethod(&fake, Fake.onMethod);
    try theirs.requestName(destination, &fake, Fake.onName);
    try turnUntil(both, &fake, struct {
        fn done(f: *Fake) bool {
            return f.owned;
        }
    }.done);

    try kwin.ask(ours);
    try turnUntil(both, &kwin, struct {
        fn done(k: *KWin) bool {
            return k.blurs;
        }
    }.done);
    try kwin.reconfigure(ours);
    try turnUntil(both, &fake, struct {
        fn done(f: *Fake) bool {
            return f.reconfigured == 1;
        }
    }.done);
}

test "without KWin nothing can blur" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    const ours = try daemon.connect();
    defer ours.close();
    var kwin: KWin = .{ .blurs = true };
    defer kwin.stop(ours);
    try kwin.ask(ours);
    // The daemon answers that nobody has the name.
    for (0..20) |_| {
        var buffer: [4]std.posix.pollfd = undefined;
        const fds = ours.pollFds(&buffer);
        _ = try std.posix.poll(fds, 5);
        try ours.dispatch(fds);
    }
    try testing.expect(!kwin.blurs);
}
