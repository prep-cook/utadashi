//! One end of a connected socket: the bytes read and not yet taken as lines, and the
//! bytes waiting to be written. No call here blocks.

const std = @import("std");
const linux = std.os.linux;

/// The longest line, without its newline.
pub const line_max = 1 << 20;
/// The most that waits to be sent.
pub const waiting_max = 4 << 20;
const read_size = 64 << 10;

pub const Stream = struct {
    fd: linux.fd_t,
    in: std.ArrayList(u8) = .empty,
    /// Where the next line starts in `in`.
    start: usize = 0,
    out: std.ArrayList(u8) = .empty,

    pub fn close(self: *Stream, gpa: std.mem.Allocator) void {
        _ = linux.close(self.fd);
        self.in.deinit(gpa);
        self.out.deinit(gpa);
        self.* = undefined;
    }

    pub fn pollfd(self: Stream) std.posix.pollfd {
        // A line already read and not taken shows nowhere else, so ask for writability,
        // which is there at once.
        const waiting = self.out.items.len > 0 or std.mem.findScalarPos(u8, self.in.items, self.start, '\n') != null;
        const out: i16 = if (waiting) std.posix.POLL.OUT else 0;
        return .{ .fd = self.fd, .events = std.posix.POLL.IN | out, .revents = 0 };
    }

    /// Reads once. False at the end of the connection.
    pub fn fill(self: *Stream, gpa: std.mem.Allocator) error{OutOfMemory}!bool {
        try self.in.ensureUnusedCapacity(gpa, read_size);
        const free = self.in.unusedCapacitySlice();
        const rc = linux.recvfrom(self.fd, free.ptr, free.len, linux.MSG.DONTWAIT, null, null);
        switch (linux.errno(rc)) {
            .SUCCESS => self.in.items.len += rc,
            .AGAIN, .INTR => return true,
            else => return false,
        }
        return rc > 0;
    }

    /// The next complete line, which is borrowed until the next call of `fill`.
    pub fn line(self: *Stream) error{LineTooLong}!?[]const u8 {
        if (std.mem.findScalarPos(u8, self.in.items, self.start, '\n')) |end| {
            const found = self.in.items[self.start..end];
            if (found.len > line_max) return error.LineTooLong;
            self.start = end + 1;
            return found;
        }
        self.in.replaceRangeAssumeCapacity(0, self.start, &.{});
        self.start = 0;
        if (self.in.items.len > line_max) return error.LineTooLong;
        return null;
    }

    /// Queues `text` as a line and writes what the socket takes. False when the
    /// connection is to end: too much would wait, or it cannot be written to.
    pub fn send(self: *Stream, gpa: std.mem.Allocator, text: []const u8) error{OutOfMemory}!bool {
        if (self.out.items.len + text.len + 1 > waiting_max) return false;
        try self.out.ensureUnusedCapacity(gpa, text.len + 1);
        self.out.appendSliceAssumeCapacity(text);
        self.out.appendAssumeCapacity('\n');
        self.flush() catch return false;
        return true;
    }

    pub fn flush(self: *Stream) error{WriteFailed}!void {
        while (self.out.items.len > 0) {
            // A closed peer must be an error here, not SIGPIPE.
            const flags = linux.MSG.DONTWAIT | linux.MSG.NOSIGNAL;
            const rc = linux.sendto(self.fd, self.out.items.ptr, self.out.items.len, flags, null, 0);
            switch (linux.errno(rc)) {
                .SUCCESS => self.out.replaceRangeAssumeCapacity(0, rc, &.{}),
                .AGAIN, .INTR => return,
                else => return error.WriteFailed,
            }
        }
    }
};
