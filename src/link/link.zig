//! The Unix socket between the resident program, which listens, and the settings
//! program. Both ends are polled by their caller and hand over what arrived by `next`.

const std = @import("std");
const linux = std.os.linux;
const messages = @import("messages.zig");
const Stream = @import("stream.zig").Stream;

pub const Window = messages.Window;
pub const Show = messages.Show;
pub const State = messages.State;
pub const Result = messages.Result;
pub const ToProgram = messages.ToProgram;
pub const ToWindow = messages.ToWindow;
pub const line_max = @import("stream.zig").line_max;

const socket_name = "utadashi.sock";

/// What `next` hands over.
pub fn Event(comptime Message: type) type {
    return union(enum) {
        /// The receiver calls `deinit` on it.
        message: std.json.Parsed(Message),
        /// The other end closed, or was dropped for what it did.
        gone,
    };
}

/// The messages of one connection in the order they came, and then its end. The end
/// is a flag, so that it cannot be lost for want of memory.
fn Queue(comptime Message: type) type {
    return struct {
        messages: std.Deque(std.json.Parsed(Message)) = .empty,
        /// The connection has ended, and `next` has not said so yet.
        ended: bool = false,

        /// Queues the complete lines of `stream`. False for one that is not a message.
        fn take(self: *@This(), gpa: std.mem.Allocator, stream: *Stream) error{OutOfMemory}!bool {
            while (stream.line() catch return false) |line| {
                const parsed = messages.decode(Message, gpa, line) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.InvalidMessage => return false,
                };
                errdefer parsed.deinit();
                try self.messages.pushBack(gpa, parsed);
            }
            return true;
        }

        /// Reads once and takes the lines. False when the connection is to end.
        fn read(self: *@This(), gpa: std.mem.Allocator, stream: *Stream) error{OutOfMemory}!bool {
            const more = try stream.fill(gpa);
            return try self.take(gpa, stream) and more;
        }

        /// Takes all that a connection about to end has sent. Once reading is shut
        /// down nothing more can arrive, so this stops.
        fn drain(self: *@This(), gpa: std.mem.Allocator, stream: *Stream) error{OutOfMemory}!void {
            _ = linux.shutdown(stream.fd, linux.SHUT.RD);
            while (try self.read(gpa, stream)) {}
        }

        fn next(self: *@This()) ?Event(Message) {
            if (self.messages.popFront()) |parsed| return .{ .message = parsed };
            if (!self.ended) return null;
            self.ended = false;
            return .gone;
        }

        fn deinit(self: *@This(), gpa: std.mem.Allocator) void {
            while (self.messages.popFront()) |parsed| parsed.deinit();
            self.messages.deinit(gpa);
        }
    };
}

/// Queues `message` on `stream`. False when the connection is to end.
fn post(gpa: std.mem.Allocator, stream: *Stream, message: anytype) messages.Error!bool {
    const line = try messages.encode(gpa, message);
    defer gpa.free(line);
    return stream.send(gpa, line);
}

pub const AddressError = error{
    /// XDG_RUNTIME_DIR is not set.
    NoRuntimeDir,
    PathTooLong,
};

fn address(runtime_dir: ?[]const u8) AddressError!linux.sockaddr.un {
    const directory = runtime_dir orelse return error.NoRuntimeDir;
    if (directory.len == 0) return error.NoRuntimeDir;
    var result: linux.sockaddr.un = .{ .path = @splat(0) };
    // The last byte stays zero.
    _ = std.fmt.bufPrint(result.path[0 .. result.path.len - 1], "{s}/" ++ socket_name, .{directory}) catch
        return error.PathTooLong;
    return result;
}

fn open(flags: u32) error{SocketFailed}!linux.fd_t {
    const rc = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | flags, 0);
    if (linux.errno(rc) != .SUCCESS) return error.SocketFailed;
    return @intCast(rc);
}

/// The resident program's end. It hears one settings program at a time.
pub const Server = struct {
    gpa: std.mem.Allocator,
    path: linux.sockaddr.un,
    listener: linux.fd_t,
    /// The peer that said hello.
    window: ?Stream = null,
    /// A peer that has not yet. A newer one replaces it.
    pending: ?Stream = null,
    queue: Queue(ToProgram) = .{},

    /// Listens in `runtime_dir`, which is XDG_RUNTIME_DIR.
    pub fn init(gpa: std.mem.Allocator, runtime_dir: ?[]const u8) (AddressError || error{ SocketFailed, ListenFailed })!Server {
        const path = try address(runtime_dir);
        const name: [*:0]const u8 = @ptrCast(&path.path);
        const listener = try open(linux.SOCK.NONBLOCK);
        errdefer _ = linux.close(listener);
        // Left over by a run that did not end cleanly: the D-Bus name already makes
        // sure that no other instance is listening.
        _ = linux.unlink(name);
        if (linux.errno(linux.bind(listener, @ptrCast(&path), @sizeOf(linux.sockaddr.un))) != .SUCCESS)
            return error.ListenFailed;
        errdefer _ = linux.unlink(name);
        // Nothing can connect before `listen`, so there is no moment with a wider mode.
        if (linux.errno(linux.chmod(name, 0o600)) != .SUCCESS) return error.ListenFailed;
        if (linux.errno(linux.listen(listener, 4)) != .SUCCESS) return error.ListenFailed;
        return .{ .gpa = gpa, .path = path, .listener = listener };
    }

    pub fn deinit(self: *Server) void {
        if (self.window) |*stream| stream.close(self.gpa);
        if (self.pending) |*stream| stream.close(self.gpa);
        _ = linux.close(self.listener);
        _ = linux.unlink(@ptrCast(&self.path.path));
        self.queue.deinit(self.gpa);
        self.* = undefined;
    }

    /// What to poll. An absent peer has the descriptor -1, which `poll` passes over.
    pub fn pollfds(self: *const Server) [3]std.posix.pollfd {
        const none: std.posix.pollfd = .{ .fd = -1, .events = 0, .revents = 0 };
        return .{
            .{ .fd = self.listener, .events = std.posix.POLL.IN, .revents = 0 },
            if (self.window) |stream| stream.pollfd() else none,
            if (self.pending) |stream| stream.pollfd() else none,
        };
    }

    /// Does what `fds`, from `pollfds` and then polled, are ready for.
    pub fn handle(self: *Server, fds: *const [3]std.posix.pollfd) error{ OutOfMemory, AcceptFailed }!void {
        // The window first, so that one that has closed makes way for the next, and the
        // listener last, so that no new peer is taken for the one that was polled.
        // `send` may have dropped the window since it was polled.
        if (fds[1].revents != 0 and self.window != null) try self.serve(fds[1].revents);
        // Until the caller has taken `gone`, what it sends is meant for the old window,
        // so no other takes its place, and the peer that waits is not replaced.
        if (fds[2].revents != 0 and !self.queue.ended) try self.greet();
        if (fds[0].revents != 0 and !self.queue.ended) try self.accept();
    }

    /// The oldest event not yet taken.
    pub fn next(self: *Server) ?Event(ToProgram) {
        return self.queue.next();
    }

    /// For `poll`: 0 while `next` has something, which no descriptor tells of.
    pub fn timeoutMs(self: *const Server) ?i32 {
        return if (self.queue.messages.len > 0 or self.queue.ended) 0 else null;
    }

    /// Sends to the window, if there is one. One that does not take it is dropped.
    pub fn send(self: *Server, message: ToWindow) messages.Error!void {
        const stream = if (self.window) |*stream| stream else return;
        if (!try post(self.gpa, stream, message)) try self.hangUp();
    }

    fn drop(self: *Server) void {
        self.window.?.close(self.gpa);
        self.window = null;
        self.queue.ended = true;
    }

    /// Drops a window that has closed or no longer reads, after hearing what it sent.
    fn hangUp(self: *Server) error{OutOfMemory}!void {
        defer self.drop();
        try self.queue.drain(self.gpa, &self.window.?);
    }

    /// A peer that had not said hello was never a window, so nothing is told.
    fn dropPending(self: *Server) void {
        if (self.pending) |*stream| stream.close(self.gpa);
        self.pending = null;
    }

    fn accept(self: *Server) error{AcceptFailed}!void {
        const rc = linux.accept4(self.listener, null, null, linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK);
        switch (linux.errno(rc)) {
            .SUCCESS => {},
            .AGAIN, .INTR, .CONNABORTED => return,
            else => return error.AcceptFailed,
        }
        self.dropPending();
        self.pending = .{ .fd = @intCast(rc) };
    }

    fn serve(self: *Server, ready: i16) error{OutOfMemory}!void {
        const stream = &self.window.?;
        if (ready & std.posix.POLL.OUT != 0) stream.flush() catch return self.hangUp();
        if (ready & ~@as(i16, std.posix.POLL.OUT) == 0) return;
        errdefer self.drop();
        if (!try self.queue.read(self.gpa, stream)) self.drop();
    }

    /// Reads the peer that has not said hello. With a window already there, the window
    /// is told to show what was asked for and the peer that the program is busy.
    fn greet(self: *Server) error{OutOfMemory}!void {
        errdefer self.dropPending();
        const stream = &self.pending.?;
        const more = try stream.fill(self.gpa);
        const line = (stream.line() catch return self.dropPending()) orelse {
            if (!more) self.dropPending();
            return;
        };
        const parsed = messages.decode(ToProgram, self.gpa, line) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidMessage => return self.dropPending(),
        };
        var queued = false;
        defer if (!queued) parsed.deinit();
        if (parsed.value != .hello) return self.dropPending();
        if (self.window != null) {
            // The token was read from a valid line, so it is one that can be sent.
            self.send(.{ .show = parsed.value.hello }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidMessage => unreachable,
            };
            // Showing it ended the window. The hello goes back to be the next line, to
            // be heard once the caller has taken `gone`.
            if (self.window == null) {
                stream.start -= line.len + 1;
                return;
            }
        }
        try self.queue.messages.pushBack(self.gpa, parsed);
        queued = true;
        if (self.window == null) {
            self.window = stream.*;
            self.pending = null;
            errdefer self.drop();
            if (!try self.queue.take(self.gpa, &self.window.?) or !more) self.drop();
            return;
        }
        // A few bytes into an empty socket: they are written at once, or the peer is gone.
        _ = post(self.gpa, stream, @as(ToWindow, .busy)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidMessage => unreachable,
        };
        self.dropPending();
    }
};

/// The settings program's end.
pub const Client = struct {
    gpa: std.mem.Allocator,
    /// Null once the connection has ended.
    stream: ?Stream,
    queue: Queue(ToWindow) = .{},

    /// Connects, which may block. `runtime_dir` is XDG_RUNTIME_DIR.
    pub fn connect(gpa: std.mem.Allocator, runtime_dir: ?[]const u8) (AddressError || error{ SocketFailed, ConnectFailed })!Client {
        const path = try address(runtime_dir);
        const fd = try open(0);
        errdefer _ = linux.close(fd);
        if (linux.errno(linux.connect(fd, @ptrCast(&path), @sizeOf(linux.sockaddr.un))) != .SUCCESS)
            return error.ConnectFailed;
        return .{ .gpa = gpa, .stream = .{ .fd = fd } };
    }

    pub fn deinit(self: *Client) void {
        if (self.stream) |*stream| stream.close(self.gpa);
        self.queue.deinit(self.gpa);
        self.* = undefined;
    }

    /// What to poll: the descriptor is -1 once the connection has ended.
    pub fn pollfd(self: *const Client) std.posix.pollfd {
        return if (self.stream) |stream| stream.pollfd() else .{ .fd = -1, .events = 0, .revents = 0 };
    }

    /// Does what `ready`, the polled `revents`, allows.
    pub fn handle(self: *Client, ready: i16) error{OutOfMemory}!void {
        const stream = if (self.stream) |*stream| stream else return;
        if (ready & std.posix.POLL.OUT != 0) stream.flush() catch return self.hangUp();
        if (ready & ~@as(i16, std.posix.POLL.OUT) == 0) return;
        errdefer self.end();
        if (!try self.queue.read(self.gpa, stream)) self.end();
    }

    /// The oldest event not yet taken.
    pub fn next(self: *Client) ?Event(ToWindow) {
        return self.queue.next();
    }

    /// Sends what the socket takes now and keeps the rest for `handle`. Nothing is sent
    /// once the connection has ended.
    pub fn send(self: *Client, message: ToProgram) messages.Error!void {
        const stream = if (self.stream) |*stream| stream else return;
        if (!try post(self.gpa, stream, message)) try self.hangUp();
    }

    fn end(self: *Client) void {
        self.stream.?.close(self.gpa);
        self.stream = null;
        self.queue.ended = true;
    }

    /// Ends the connection to a program that no longer reads, after hearing what it sent.
    fn hangUp(self: *Client) error{OutOfMemory}!void {
        defer self.end();
        try self.queue.drain(self.gpa, &self.stream.?);
    }
};

test {
    _ = .{ @import("tests.zig"), @import("messages_tests.zig") };
}
