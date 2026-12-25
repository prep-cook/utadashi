//! The daemon the tests of this module run against, never the desktop's.

const std = @import("std");
const bus = @import("bus");
const testing = std.testing;

/// A `dbus-daemon` of the test's own, with no services to activate and no
/// configuration of the desktop's.
pub const Daemon = struct {
    tmp: std.testing.TmpDir,
    child: std.process.Child,
    address: [:0]u8,

    const config =
        \\<busconfig>
        \\  <type>session</type>
        \\  <listen>unix:tmpdir=/tmp</listen>
        \\  <policy context="default">
        \\    <allow send_destination="*" eavesdrop="true"/>
        \\    <allow eavesdrop="true"/>
        \\    <allow own="*"/>
        \\  </policy>
        \\</busconfig>
    ;

    pub fn start() !Daemon {
        const io = testing.io;
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        try tmp.dir.writeFile(io, .{ .sub_path = "bus.conf", .data = config });
        var child = try std.process.spawn(io, .{
            // The shell ends the daemon when its stdin closes, so that a test which
            // crashes, and runs no `defer`, leaves none behind.
            .argv = &.{ "sh", "-c", "dbus-daemon --config-file=bus.conf --nofork --print-address=1 & read _; kill $!; wait" },
            .cwd = .{ .dir = tmp.dir },
            .stdin = .pipe,
            .stdout = .pipe,
        });
        errdefer child.kill(io);
        var buffer: [512]u8 = undefined;
        var reader = child.stdout.?.reader(io, &buffer);
        const line = try reader.interface.takeDelimiterExclusive('\n');
        return .{ .tmp = tmp, .child = child, .address = try testing.allocator.dupeSentinel(u8, line, 0) };
    }

    pub fn stop(self: *Daemon) void {
        const io = testing.io;
        self.child.stdin.?.close(io);
        self.child.stdin = null;
        _ = self.child.wait(io) catch |err| std.log.warn("stopping dbus-daemon: {t}", .{err});
        testing.allocator.free(self.address);
        self.tmp.cleanup();
    }

    pub fn connect(self: *const Daemon) !*bus.Bus {
        return bus.Bus.open(testing.allocator, self.address);
    }
};
