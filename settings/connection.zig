//! The connection to the resident program, for the settings and the search window alike.

const std = @import("std");
const link = @import("link");
const theme = @import("theme.zig");

const POLL = std.posix.POLL;

pub const Message = std.json.Parsed(link.ToWindow);

pub const Connection = struct {
    client: link.Client,
    /// A `show` that came before the state. `next` hands it over.
    early: ?Message = null,

    /// Connects and says which window is wanted.
    pub fn open(gpa: std.mem.Allocator, runtime_dir: ?[]const u8, wanted: link.Show) !Connection {
        var self: Connection = .{ .client = try .connect(gpa, runtime_dir) };
        errdefer self.close();
        try self.client.send(.{ .hello = wanted });
        return self;
    }

    pub fn close(self: *Connection) void {
        if (self.early) |message| message.deinit();
        self.client.deinit();
    }

    /// Closes it after what waits to be sent, for which a program that does not read gets no
    /// more than `theme.farewell` tries.
    pub fn finish(self: *Connection) void {
        // No descriptor, only the time. An empty slice has no valid address, which some kernels refuse.
        var none = [_]std.posix.pollfd{.{ .fd = -1, .events = 0, .revents = 0 }};
        for (0..theme.farewell) |_| {
            if (!self.flush()) break;
            _ = std.posix.poll(&none, theme.resend) catch break;
        }
        self.close();
    }

    /// Waits for the first `state`, without which a window would show wrong values, and which
    /// the receiver frees. Null when there is to be no window: the program has ended the
    /// connection, or another settings program shows the window. `Silent` when nothing comes
    /// for `patience` milliseconds.
    pub fn answer(self: *Connection, patience: i32) !?Message {
        while (true) {
            while (self.client.next()) |event| switch (event) {
                .gone => return null,
                .message => |message| switch (message.value) {
                    .state => return message,
                    .show => {
                        if (self.early) |older| older.deinit();
                        self.early = message;
                    },
                    // Also `busy`, after which the program ends the connection.
                    else => message.deinit(),
                },
            };
            var fds = [_]std.posix.pollfd{self.client.pollfd()};
            if (try std.posix.poll(&fds, patience) == 0) return error.Silent;
            try self.client.handle(fds[0].revents);
        }
    }

    /// The oldest event not yet taken.
    pub fn next(self: *Connection) ?link.Event(link.ToWindow) {
        const message = self.early orelse return self.client.next();
        self.early = null;
        return .{ .message = message };
    }

    pub fn send(self: *Connection, message: link.ToProgram) void {
        self.client.send(message) catch |err| std.log.warn("a change was not sent: {t}", .{err});
    }

    /// Sends what the socket did not take before. Whether some is still left, to be tried
    /// again in `theme.resend`.
    pub fn flush(self: *Connection) bool {
        if (!self.waits()) return false;
        self.client.handle(POLL.OUT) catch |err| std.log.warn("a change was not sent: {t}", .{err});
        return self.waits();
    }

    fn waits(self: *const Connection) bool {
        return self.client.pollfd().events & POLL.OUT != 0;
    }
};
