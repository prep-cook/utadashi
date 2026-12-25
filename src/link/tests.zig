//! Both ends over real sockets in a private directory. A write to a Unix socket is
//! readable as soon as it returns, so `turn` polls without waiting.

const std = @import("std");
const linux = std.os.linux;
const preferences = @import("preferences");
const link = @import("link.zig");
const Server = link.Server;
const Client = link.Client;
const ToProgram = link.ToProgram;
const ToWindow = link.ToWindow;

const testing = std.testing;
const gpa = testing.allocator;

const hello: ToProgram = .{ .hello = .{ .window = .settings, .token = "" } };
const hello_line = "{\"hello\":{\"window\":\"settings\",\"token\":\"\"}}\n";

pub const Fixture = struct {
    tmp: testing.TmpDir,
    directory: [64]u8 = undefined,
    length: usize = 0,
    server: Server = undefined,

    pub fn start(self: *Fixture) !void {
        self.* = .{ .tmp = testing.tmpDir(.{}) };
        self.length = (try std.fmt.bufPrint(&self.directory, ".zig-cache/tmp/{s}", .{self.tmp.sub_path})).len;
        self.server = try .init(gpa, self.dir());
    }

    pub fn stop(self: *Fixture) void {
        self.server.deinit();
        self.tmp.cleanup();
    }

    fn dir(self: *const Fixture) []const u8 {
        return self.directory[0..self.length];
    }

    /// Handles everything that is ready.
    pub fn turn(self: *Fixture) !void {
        // A connection, its first line and what follows from it take one round each.
        for (0..4) |_| {
            var fds = self.server.pollfds();
            _ = try std.posix.poll(&fds, 0);
            try self.server.handle(&fds);
        }
    }

    fn connect(self: *Fixture) !Client {
        const client: Client = try .connect(gpa, self.dir());
        try self.turn();
        return client;
    }

    /// A connected client that the program has heard.
    pub fn greeted(self: *Fixture) !Client {
        var client = try self.connect();
        errdefer client.deinit();
        try client.send(hello);
        try self.turn();
        try expectMessage(&self.server, hello);
        return client;
    }

    /// Writes bytes as they are, while the program reads them.
    pub fn write(self: *Fixture, client: *Client, bytes: []const u8) !void {
        var rest = bytes;
        // Bounded, so that a program that stops reading fails the test.
        for (0..1000) |_| {
            if (rest.len == 0) return;
            const fd = client.stream.?.fd;
            const rc = linux.sendto(fd, rest.ptr, rest.len, linux.MSG.DONTWAIT | linux.MSG.NOSIGNAL, null, 0);
            switch (linux.errno(rc)) {
                .SUCCESS => rest = rest[rc..],
                .AGAIN => {},
                .PIPE, .CONNRESET => return,
                else => return error.WriteFailed,
            }
            try self.turn();
        }
        return error.NotRead;
    }
};

/// Polls and handles until the client has something to hand over.
pub fn receive(f: *Fixture, client: *Client) !link.Event(ToWindow) {
    for (0..1000) |_| {
        if (client.next()) |event| return event;
        var fds = [_]std.posix.pollfd{client.pollfd()};
        _ = try std.posix.poll(&fds, 0);
        try client.handle(fds[0].revents);
        try f.turn();
    }
    return error.NothingArrived;
}

pub fn expectMessage(server: *Server, expected: ToProgram) !void {
    const event = server.next() orelse return error.NothingArrived;
    try testing.expect(event == .message);
    defer event.message.deinit();
    try testing.expectEqualDeep(expected, event.message.value);
}

pub fn expectFromProgram(f: *Fixture, client: *Client, expected: ToWindow) !void {
    const event = try receive(f, client);
    try testing.expect(event == .message);
    defer event.message.deinit();
    try testing.expectEqualDeep(expected, event.message.value);
}

/// Polls and handles until a line that did not go out at once has been written.
pub fn finish(f: *Fixture, client: *Client) !void {
    for (0..1000) |_| {
        var fds = [_]std.posix.pollfd{client.pollfd()};
        _ = try std.posix.poll(&fds, 0);
        try client.handle(fds[0].revents);
        try f.turn();
    }
}

/// The peer that was waiting is heard, and is the window.
fn expectWindow(f: *Fixture, client: *Client, asked: ToProgram) !void {
    try f.turn();
    try expectMessage(&f.server, asked);
    try f.server.send(.busy);
    try expectFromProgram(f, client, .busy);
}

pub fn expectGone(server: *Server) !void {
    const event = server.next() orelse return error.NothingArrived;
    if (event == .message) event.message.deinit();
    try testing.expect(event == .gone);
    try testing.expectEqual(null, server.next());
}

test "a message cut into single bytes arrives whole, and two in one read arrive apart" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.connect();
    defer client.deinit();
    for (hello_line) |byte| {
        try testing.expectEqual(null, f.server.next());
        try f.write(&client, &.{byte});
    }
    try expectMessage(&f.server, hello);
    try f.write(&client, "{\"lock\":true}\n{\"lock\":false}\n");
    try expectMessage(&f.server, .{ .lock = true });
    try expectMessage(&f.server, .{ .lock = false });
}

test "a hello and what follows it in one read are both heard" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.connect();
    defer client.deinit();
    try f.write(&client, hello_line ++ "{\"lock\":true}\n");
    try expectMessage(&f.server, hello);
    try expectMessage(&f.server, .{ .lock = true });
}

test "a message larger than the socket takes at once is finished later" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.greeted();
    defer client.deinit();
    const token = try gpa.alloc(u8, 900_000);
    defer gpa.free(token);
    @memset(token, 'x');
    const message: ToWindow = .{ .show = .{ .window = .settings, .token = token } };
    try f.server.send(message);
    try testing.expect(f.server.window.?.out.items.len > 0);
    try expectFromProgram(&f, &client, message);

    const long: ToProgram = .{ .output = token };
    try client.send(long);
    try testing.expect(client.stream.?.out.items.len > 0);
    try finish(&f, &client);
    try expectMessage(&f.server, long);
}

test "a window that stops reading is dropped at the limit, and sending never blocks" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.greeted();
    defer client.deinit();
    const token: []const u8 = &@as([100_000]u8, @splat('x'));
    // Polled before the window is dropped and handled after, as a main loop may do.
    try client.send(.{ .lock = true });
    var fds = f.server.pollfds();
    _ = try std.posix.poll(&fds, 0);
    var sent: usize = 0;
    while (f.server.window != null and sent < 100) : (sent += 1) {
        try f.server.send(.{ .show = .{ .window = .settings, .token = token } });
    }
    // Four MiB wait at most, besides what the kernel holds.
    try testing.expect(sent > 40 and sent < 60);
    try f.server.handle(&fds);
    try expectMessage(&f.server, .{ .lock = true });
    try expectGone(&f.server);
}

test "a line over the limit ends the connection, with its newline or without" {
    // With room for the newline, so that it arrives with the end of the line.
    const long = try gpa.alloc(u8, link.line_max + 2);
    defer gpa.free(long);
    for ([_]usize{ link.line_max, link.line_max + 1 }) |length| {
        var f: Fixture = undefined;
        try f.start();
        defer f.stop();
        var client = try f.greeted();
        defer client.deinit();
        const open = "{\"output\":\"";
        const close = "\"}";
        @memset(long, 'x');
        @memcpy(long[0..open.len], open);
        @memcpy(long[length - close.len .. length], close);
        long[length] = '\n';
        try f.write(&client, long[0 .. length + 1]);
        if (length == link.line_max) {
            try expectMessage(&f.server, .{ .output = long[open.len .. length - close.len] });
        } else try expectGone(&f.server);
    }
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.greeted();
    defer client.deinit();
    @memset(long, 'x');
    try f.write(&client, long);
    try expectGone(&f.server);
}

test "a second program is told it is busy, and the first to show the window" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var first = try f.greeted();
    defer first.deinit();
    var second = try f.connect();
    defer second.deinit();
    const asked: link.Show = .{ .window = .search, .token = "t" };
    try second.send(.{ .hello = asked });
    // Sent before the answer was read, which must not lose the answer.
    try second.send(.{ .lock = true });
    try f.turn();
    // The program hears what was asked for, and nothing else from the second.
    try expectMessage(&f.server, .{ .hello = asked });
    try testing.expectEqual(null, f.server.next());
    try expectFromProgram(&f, &first, .{ .show = asked });
    try second.send(.{ .lock = true });
    try expectFromProgram(&f, &second, .busy);
    const end = try receive(&f, &second);
    try testing.expect(end == .gone);
    try testing.expectEqual(-1, second.pollfd().fd);
}

test "a peer that says nothing gives way to a newer one, and must say hello first" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var silent = try f.connect();
    defer silent.deinit();
    var rude = try f.connect();
    defer rude.deinit();
    const replaced = try receive(&f, &silent);
    try testing.expect(replaced == .gone);
    try rude.send(.{ .lock = true });
    try f.turn();
    const refused = try receive(&f, &rude);
    try testing.expect(refused == .gone);
    try testing.expectEqual(null, f.server.next());
    var client = try f.greeted();
    defer client.deinit();
}

test "a closed window is reported after what it sent, and the next one is heard" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.greeted();
    try client.send(.{ .lock = true });
    client.deinit();
    try f.turn();
    try expectMessage(&f.server, .{ .lock = true });
    try expectGone(&f.server);
    var after = try f.greeted();
    defer after.deinit();
}

test "a write to a closed window neither raises SIGPIPE nor loses what it sent" {
    // Zig's start-up code ignores the signal, which would hide it.
    var previous: linux.Sigaction = undefined;
    const default: linux.Sigaction = .{ .handler = .{ .handler = linux.SIG.DFL }, .mask = linux.sigemptyset(), .flags = 0 };
    _ = linux.sigaction(.PIPE, &default, &previous);
    defer _ = linux.sigaction(.PIPE, &previous, null);

    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.greeted();
    try client.send(.{ .lock = true });
    client.deinit();
    try f.server.send(.busy);
    try f.turn();
    try expectMessage(&f.server, .{ .lock = true });
    try expectGone(&f.server);
}

test "the end of the program reaches the window, and the socket goes with it" {
    var f: Fixture = undefined;
    try f.start();
    defer f.tmp.cleanup();
    var client = try f.greeted();
    defer client.deinit();
    try f.server.send(.busy);
    f.server.deinit();
    var events: [2]link.Event(ToWindow) = undefined;
    for (&events) |*event| {
        var fds = [_]std.posix.pollfd{client.pollfd()};
        _ = try std.posix.poll(&fds, 0);
        try client.handle(fds[0].revents);
        event.* = client.next() orelse return error.NothingArrived;
    }
    defer events[0].message.deinit();
    try testing.expectEqual(ToWindow.busy, events[0].message.value);
    try testing.expect(events[1] == .gone);
    try testing.expectError(error.FileNotFound, f.tmp.dir.statFile(testing.io, "utadashi.sock", .{}));
    try testing.expectError(error.ConnectFailed, Client.connect(gpa, f.dir()));
}

test "a socket file left over is replaced by one that only its owner can use" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    f.server.deinit();
    // As a killed program leaves it: a file where the socket goes, and nobody listening.
    try f.tmp.dir.writeFile(testing.io, .{ .sub_path = "utadashi.sock", .data = "" });
    f.server = try .init(gpa, f.dir());
    const stat = try f.tmp.dir.statFile(testing.io, "utadashi.sock", .{});
    try testing.expectEqual(0o600, stat.permissions.toMode() & 0o777);
    var client = try f.greeted();
    defer client.deinit();
}

/// Bytes as they are, left for the next `turn`.
fn put(client: *Client, bytes: []const u8) !void {
    try testing.expectEqual(bytes.len, linux.sendto(client.stream.?.fd, bytes.ptr, bytes.len, linux.MSG.NOSIGNAL, null, 0));
}

test "a peer that stops reading is ended by the next write, after what it had sent" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.greeted();
    defer client.deinit();
    try client.send(.{ .lock = true });
    _ = linux.shutdown(client.stream.?.fd, linux.SHUT.RD);
    try f.server.send(.busy);
    try f.turn();
    try expectMessage(&f.server, .{ .lock = true });
    try expectGone(&f.server);

    var other = try f.greeted();
    defer other.deinit();
    try f.server.send(.busy);
    _ = linux.shutdown(f.server.window.?.fd, linux.SHUT.RD);
    try other.send(.{ .lock = true });
    try expectFromProgram(&f, &other, .busy);
    try testing.expect(other.next().? == .gone);
}

test "a window that closes as another says hello makes way for it" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var first = try f.greeted();
    var second = try f.connect();
    defer second.deinit();
    try first.send(.{ .lock = true });
    first.deinit();
    try second.send(hello);
    try f.turn();
    try expectMessage(&f.server, .{ .lock = true });
    try expectGone(&f.server);
    try expectWindow(&f, &second, hello);
}

test "a window that has no room for the request to show makes way for the one asking" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var first = try f.greeted();
    defer first.deinit();
    var second = try f.connect();
    defer second.deinit();
    const token: []const u8 = &@as([100_000]u8, @splat('x'));
    while (f.server.window.?.out.items.len < (4 << 20) - token.len) {
        try f.server.send(.{ .show = .{ .window = .settings, .token = token } });
    }
    const asked: ToProgram = .{ .hello = .{ .window = .search, .token = token } };
    try second.send(asked);
    try f.turn();
    try expectGone(&f.server);
    // The hello was read before the window was found to be full, and is still heard.
    try expectWindow(&f, &second, asked);
}

test "the next window is heard only once the end of the last has been taken" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var first = try f.greeted();
    defer first.deinit();
    var second = try f.connect();
    defer second.deinit();
    try put(&first, "{\n");
    try second.send(hello);
    // A newer peer in the same turn must not replace the one that is waiting.
    var third: Client = try .connect(gpa, f.dir());
    defer third.deinit();
    try f.turn();
    // An answer to what the first window said goes nowhere.
    try f.server.send(.{ .searched = .{ .song = 1, .search = 1, .incomplete = false } });
    try expectGone(&f.server);
    try expectWindow(&f, &second, hello);
}

test "running out of memory while reading ends the connection" {
    var failures: usize = 0;
    while (true) : (failures += 1) {
        var f: Fixture = undefined;
        try f.start();
        defer f.stop();
        var client = try f.greeted();
        defer client.deinit();
        try put(&client, "{\"lock\":true}\n{\"lock\":false}\n");
        var failing: testing.FailingAllocator = .init(gpa, .{ .fail_index = failures });
        f.server.gpa = failing.allocator();
        const result = f.turn();
        f.server.gpa = gpa;
        if (result) |_| break else |err| try testing.expectEqual(error.OutOfMemory, err);
        try testing.expectEqual(null, f.server.window);
        while (f.server.next()) |event| switch (event) {
            .message => |parsed| parsed.deinit(),
            .gone => break,
        } else return error.NoEnd;
    }
    try testing.expect(failures > 0);
}

test "without a runtime directory the error says so" {
    try testing.expectError(error.NoRuntimeDir, Server.init(gpa, null));
    try testing.expectError(error.NoRuntimeDir, Client.connect(gpa, ""));
    try testing.expectError(error.PathTooLong, Server.init(gpa, &@as([108]u8, @splat('a'))));
}

test "the end of a window that a write found is not waited for" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.greeted();
    try testing.expectEqual(null, f.server.timeoutMs());
    client.deinit();
    try f.server.send(.busy);
    try testing.expectEqual(0, f.server.timeoutMs().?);
    try expectGone(&f.server);
    try testing.expectEqual(null, f.server.timeoutMs());
}

test "a message that has come is not waited for" {
    var f: Fixture = undefined;
    try f.start();
    defer f.stop();
    var client = try f.greeted();
    defer client.deinit();
    try client.send(.{ .lock = true });
    try f.turn();
    try testing.expectEqual(0, f.server.timeoutMs().?);
    try expectMessage(&f.server, .{ .lock = true });
}
