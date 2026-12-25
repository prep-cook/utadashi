//! Runs the connection against a `dbus-daemon` of its own, never the desktop's.

const std = @import("std");
const bus = @import("bus.zig");

/// libdbus fails this call only out of memory, which a test cannot bring about, so
/// the test binary puts its own in front of the library's.
var refuse_filter = false;

export fn dbus_connection_add_filter(connection: ?*anyopaque, function: ?*const anyopaque, data: ?*anyopaque, release: ?*const anyopaque) c_uint {
    if (refuse_filter) return 0;
    const rtld_next: *anyopaque = @ptrFromInt(std.math.maxInt(usize));
    const next: *const @TypeOf(dbus_connection_add_filter) = @ptrCast(std.c.dlsym(rtld_next, "dbus_connection_add_filter").?);
    return next(connection, function, data, release);
}

const Daemon = struct {
    child: std.process.Child,
    address: [:0]u8,

    fn start() !Daemon {
        const io = std.testing.io;
        var child = try std.process.spawn(io, .{
            // The shell ends the daemon when its stdin closes, so that a test which
            // crashes, and runs no `defer`, leaves none behind.
            .argv = &.{ "sh", "-c", "XDG_RUNTIME_DIR=/nonexistent dbus-daemon --session --nofork --print-address=1 --address=unix:tmpdir=/tmp & read _; kill $!; wait" },
            .stdin = .pipe,
            .stdout = .pipe,
        });
        errdefer child.kill(io);
        var buffer: [512]u8 = undefined;
        var reader = child.stdout.?.reader(io, &buffer);
        const line = try reader.interface.takeDelimiterExclusive('\n');
        return .{ .child = child, .address = try std.testing.allocator.dupeSentinel(u8, line, 0) };
    }

    /// Ends the daemon. Killing the child would end the shell and leave the daemon.
    fn end(self: *Daemon) void {
        const io = std.testing.io;
        const stdin = self.child.stdin orelse return;
        stdin.close(io);
        self.child.stdin = null;
        _ = self.child.wait(io) catch |err| std.log.warn("stopping dbus-daemon: {t}", .{err});
    }

    fn stop(self: *Daemon) void {
        self.end();
        std.testing.allocator.free(self.address);
    }
};

const Seen = struct {
    owned: ?bool = null,
    owner: ?[64]u8 = null,
    replies: usize = 0,
    name_lost: bool = false,

    fn onName(context: *anyopaque, owned: bool) void {
        const self: *Seen = @ptrCast(@alignCast(context));
        self.owned = owned;
    }

    fn onOwner(context: *anyopaque, tag: []const u8, reply: bus.Message) void {
        const self: *Seen = @ptrCast(@alignCast(context));
        std.testing.expectEqualStrings("who", tag) catch return;
        self.replies += 1;
        var reader = reply.reader();
        if (reply.isError()) return;
        const owner = reader.string() orelse return;
        var copy: [64]u8 = @splat(0);
        @memcpy(copy[0..owner.len], owner);
        self.owner = copy;
    }

    fn onSignal(context: *anyopaque, signal: bus.Message) void {
        const self: *Seen = @ptrCast(@alignCast(context));
        if (!signal.isSignal(bus.daemon, "NameOwnerChanged")) return;
        var args = signal.reader();
        const name = args.string() orelse return;
        args.skip();
        const new_owner = args.string() orelse return;
        if (std.mem.eql(u8, name, test_name) and new_owner.len == 0) self.name_lost = true;
    }
};

const test_name = "org.utadashi.Test";

const who: bus.Method = .{
    .destination = bus.daemon,
    .path = bus.daemon_path,
    .interface = bus.daemon,
    .member = "GetNameOwner",
    .args = &.{.{ .string = test_name }},
};

/// Runs one poll-loop turn for `connection`.
fn turn(connection: *bus.Bus) !void {
    var buffer: [4]std.posix.pollfd = undefined;
    const fds = connection.pollFds(&buffer);
    _ = try std.posix.poll(fds, @min(connection.timeoutMs() orelse 20, 20));
    try connection.dispatch(fds);
}

test "names, calls, signals and cancellation over a private bus" {
    const gpa = std.testing.allocator;
    var daemon = try Daemon.start();
    defer daemon.stop();

    const watcher = try bus.Bus.open(gpa, daemon.address);
    defer watcher.close();
    var seen: Seen = .{};
    try watcher.onSignal(&seen, Seen.onSignal);
    watcher.addMatch("type='signal',member='NameOwnerChanged'");

    var first: Seen = .{};
    var second: Seen = .{};
    const owner = try bus.Bus.open(gpa, daemon.address);
    {
        errdefer owner.close();
        try owner.requestName(test_name, &first, Seen.onName);
        for (0..100) |_| {
            if (first.owned != null) break;
            try turn(owner);
        }
        try std.testing.expectEqual(true, first.owned);

        try watcher.requestName(test_name, &second, Seen.onName);
        try watcher.call(who, &seen, "who", Seen.onOwner);
        var cancelled: Seen = .{};
        try watcher.call(who, &cancelled, "who", Seen.onOwner);
        watcher.cancel(&cancelled);
        for (0..100) |_| {
            if (second.owned != null and seen.replies == 1) break;
            try turn(watcher);
        }
        try std.testing.expectEqual(false, second.owned);
        try std.testing.expect(seen.owner.?[0] == ':');
        try std.testing.expectEqual(0, cancelled.replies);
    }
    owner.close();

    for (0..100) |_| {
        if (seen.name_lost) break;
        try turn(watcher);
    }
    try std.testing.expect(seen.name_lost);
}

test "a lost bus is an error and leaves no call behind" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    const connection = try bus.Bus.open(std.testing.allocator, daemon.address);
    defer connection.close();
    var seen: Seen = .{};
    try connection.call(who, &seen, "who", Seen.onOwner);
    daemon.end();

    var lost: ?anyerror = null;
    for (0..100) |_| {
        turn(connection) catch |err| {
            lost = err;
            break;
        };
    }
    try std.testing.expectEqual(error.Disconnected, lost.?);
}

test "an open that fails closes the connection before what its callbacks use is freed" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    refuse_filter = true;
    defer refuse_filter = false;
    try std.testing.expectError(error.OutOfMemory, bus.Bus.open(std.testing.allocator, daemon.address));
}
