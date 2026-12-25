//! `utadashi probe`: shows what the players announce and what is made of it.

const std = @import("std");
const bus = @import("bus");
const Player = @import("player.zig").Player;

/// Writes one JSON line per event to `out` for `duration` milliseconds.
pub fn probe(gpa: std.mem.Allocator, connection: *bus.Bus, out: *std.Io.Writer, duration: i64) !void {
    var player: Player = .init(gpa, connection);
    defer player.deinit();
    player.log = out;
    try player.start();

    const end = bus.monotonicMs() + duration;
    while (true) {
        const now = bus.monotonicMs();
        if (now >= end) break;
        try player.update(now);
        try out.flush();

        var buffer: [4]std.posix.pollfd = undefined;
        const fds = connection.pollFds(&buffer);
        var wait: i64 = end - now;
        if (connection.timeoutMs()) |limit| wait = @min(wait, limit);
        if (player.timeoutMs(now)) |limit| wait = @min(wait, limit);
        _ = try std.posix.poll(fds, @intCast(std.math.clamp(wait, 0, std.math.maxInt(i32))));
        try connection.dispatch(fds);
    }
    try out.flush();
}
