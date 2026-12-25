//! The answers a thread has for the main one, which polls `fd` to learn of them.

const std = @import("std");
const linux = std.os.linux;

/// `Answer` has `deinit(gpa)`. The thread's mutex guards every call but `init` and `deinit`.
pub fn Outbox(comptime Answer: type) type {
    return struct {
        const Self = @This();

        /// An eventfd that is readable while answers wait.
        fd: std.posix.fd_t,
        answers: std.ArrayList(Answer) = .empty,

        pub fn init() error{EventFdFailed}!Self {
            const rc = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
            if (linux.errno(rc) != .SUCCESS) return error.EventFdFailed;
            return .{ .fd = @intCast(rc) };
        }

        pub fn deinit(self: *Self, gpa: std.mem.Allocator) void {
            for (self.answers.items) |*answer| answer.deinit(gpa);
            self.answers.deinit(gpa);
            _ = linux.close(self.fd);
        }

        /// Takes `answer` over, also when it is lost for want of memory.
        pub fn push(self: *Self, gpa: std.mem.Allocator, answer: Answer) void {
            self.answers.append(gpa, answer) catch |err| {
                std.log.err("answer lost: {t}", .{err});
                var lost = answer;
                lost.deinit(gpa);
                return;
            };
            const one: u64 = 1;
            const rc = linux.write(self.fd, std.mem.asBytes(&one), @sizeOf(u64));
            std.debug.assert(linux.errno(rc) == .SUCCESS);
        }

        /// The oldest answer, which the caller now owns.
        pub fn next(self: *Self) ?Answer {
            const answer: ?Answer = if (self.answers.items.len > 0) self.answers.orderedRemove(0) else null;
            self.settle();
            return answer;
        }

        /// Drops the answers of `kind`, as `Answer.kind` tells it.
        pub fn drop(self: *Self, gpa: std.mem.Allocator, kind: anytype) void {
            var index = self.answers.items.len;
            while (index > 0) {
                index -= 1;
                if (self.answers.items[index].kind() != kind) continue;
                var dropped = self.answers.orderedRemove(index);
                dropped.deinit(gpa);
            }
            self.settle();
        }

        fn settle(self: *Self) void {
            if (self.answers.items.len > 0) return;
            var count: u64 = 0;
            // EAGAIN means it is already clear.
            _ = linux.read(self.fd, std.mem.asBytes(&count), @sizeOf(u64));
        }
    };
}
