//! The connection of the settings window to a stand-in for the resident program, over a real
//! socket.

const std = @import("std");
const testing = std.testing;
const link = @import("link");
const theme = @import("theme.zig");
const Connection = @import("connection.zig").Connection;
const gpa = testing.allocator;

/// What the program and the window say to each other, without the window.
pub const Line = struct {
    tmp: testing.TmpDir,
    server: link.Server,
    connection: Connection,

    pub fn init(self: *Line) !void {
        self.tmp = testing.tmpDir(.{});
        errdefer self.tmp.cleanup();
        var buffer: [64]u8 = undefined;
        const directory = try std.fmt.bufPrint(&buffer, ".zig-cache/tmp/{s}", .{self.tmp.sub_path});
        self.server = try .init(gpa, directory);
        errdefer self.server.deinit();
        self.connection = try .open(gpa, directory, .{ .window = .settings, .token = "token" });
        errdefer self.connection.close();
        try self.expect(&.{.{ .hello = .{ .window = .settings, .token = "token" } }});
    }

    pub fn deinit(self: *Line) void {
        self.connection.close();
        self.server.deinit();
        self.tmp.cleanup();
    }

    /// Reads what the window has sent.
    pub fn turn(self: *Line) !void {
        for (0..4) |_| {
            var fds = self.server.pollfds();
            _ = try std.posix.poll(&fds, 0);
            try self.server.handle(&fds);
        }
    }

    /// Reads until `done`, on a thread of its own.
    pub fn serve(self: *Line, done: *std.atomic.Value(bool)) void {
        while (!done.load(.acquire)) self.turn() catch return;
    }

    /// The window has sent `wanted`, and nothing else.
    pub fn expect(self: *Line, wanted: []const link.ToProgram) !void {
        for (wanted) |one| try self.expectNext(one);
        try self.turn();
        try testing.expectEqual(null, self.server.next());
    }

    pub fn expectNext(self: *Line, wanted: link.ToProgram) !void {
        try self.turn();
        const event = self.server.next() orelse return error.NothingSent;
        defer event.message.deinit();
        try testing.expectEqualDeep(wanted, event.message.value);
    }
};

pub const outputs = [_][]const u8{ "DP-1", "DP-2" };
pub const usual: link.State = .{ .settings = .{}, .outputs = &outputs, .output = "DP-1", .output_width = 1920, .locked = false, .autostart = false, .blur_strength = 8, .blurs = true };

test "there is no window for a busy program and one that goes away, and one that says nothing is told apart" {
    var line: Line = undefined;
    try line.init();
    defer line.deinit();
    try testing.expectError(error.Silent, line.connection.answer(1));
    // A second program hears that the first one is there.
    var buffer: [64]u8 = undefined;
    const directory = try std.fmt.bufPrint(&buffer, ".zig-cache/tmp/{s}", .{line.tmp.sub_path});
    var second: Connection = try .open(gpa, directory, .{ .window = .settings, .token = "again" });
    defer second.close();
    try line.turn();
    try testing.expectEqual(null, try second.answer(theme.patience));
    // The first one is told to show its window before it has a state, and to do so with the
    // last token.
    try line.server.send(.{ .show = .{ .window = .settings, .token = "last" } });
    try line.server.send(.{ .state = usual });
    const told = (try line.connection.answer(theme.patience)).?;
    told.deinit();
    const shown = line.connection.next().?.message;
    defer shown.deinit();
    try testing.expectEqualStrings("last", shown.value.show.token);
    try testing.expectEqual(null, line.connection.next());
    line.server.window.?.close(gpa);
    line.server.window = null;
    try testing.expectEqual(null, try line.connection.answer(-1));
}

/// Sends previews until many more wait than the socket takes at once, and then a commit. How
/// many there are.
fn fill(connection: *Connection) usize {
    var sent: u24 = 0;
    while (!connection.flush()) : (sent += 1) connection.send(.{ .change = .{ .change = .{ .accent = sent }, .commit = false } });
    for (0..4 * sent) |_| connection.send(.{ .change = .{ .change = .{ .accent = sent }, .commit = false } });
    connection.send(.{ .change = .{ .change = .{ .accent = sent }, .commit = true } });
    return 5 * @as(usize, sent) + 1;
}

test "what waits is still sent when the window is closed, and then the connection ends" {
    var line: Line = undefined;
    try line.init();
    defer line.deinit();
    const sent = fill(&line.connection);
    const closing = try std.Thread.spawn(.{}, Connection.finish, .{&line.connection});
    defer line.connection = .{ .client = .{ .gpa = gpa, .stream = null } };
    defer closing.join();
    var heard: usize = 0;
    var fds = line.server.pollfds();
    while (try std.posix.poll(&fds, 5000) > 0) : (fds = line.server.pollfds()) {
        try line.server.handle(&fds);
        while (line.server.next()) |event| switch (event) {
            .gone => return testing.expectEqual(sent, heard),
            .message => |message| {
                defer message.deinit();
                heard += 1;
                try testing.expectEqual(heard == sent, message.value.change.commit);
            },
        };
    }
    return error.StillConnected;
}

test "a program that does not read holds up the end only for a moment" {
    var line: Line = undefined;
    try line.init();
    defer line.deinit();
    _ = fill(&line.connection);
    const before = std.Io.Clock.awake.now(testing.io);
    line.connection.finish();
    defer line.connection = .{ .client = .{ .gpa = gpa, .stream = null } };
    const taken = before.durationTo(std.Io.Clock.awake.now(testing.io)).toMilliseconds();
    try testing.expect(taken < 4 * theme.farewell * theme.resend);
}

test "what the socket does not take is sent later, in order" {
    var line: Line = undefined;
    try line.init();
    defer line.deinit();
    var sent: u32 = 0;
    while (!line.connection.flush()) : (sent += 1) line.connection.send(.{ .change = .{ .change = .{ .accent = @intCast(sent) }, .commit = false } });
    var heard: u32 = 0;
    while (heard < sent) {
        try line.turn();
        _ = line.connection.flush();
        while (line.server.next()) |event| : (heard += 1) {
            defer event.message.deinit();
            try testing.expectEqual(heard, event.message.value.change.change.accent);
        }
    }
    try testing.expect(!line.connection.flush());
}
