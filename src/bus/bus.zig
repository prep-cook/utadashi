//! One D-Bus connection driven by the caller's poll loop.
//!
//! Poll the descriptors from `pollFds` for at most `timeoutMs`, then call `dispatch`.
//! Nothing after `open` blocks: method calls answer through a callback.

const std = @import("std");
const c = @import("c");

pub const Message = @import("message.zig").Message;
pub const Reader = @import("message.zig").Reader;
pub const Draft = @import("message.zig").Draft;
pub const Writer = @import("message.zig").Writer;
pub const Value = @import("message.zig").Value;

pub const daemon = "org.freedesktop.DBus";
pub const daemon_path = "/org/freedesktop/DBus";

const call_timeout_ms = 5000;
const do_not_queue: u32 = 4;
const primary_owner: i64 = 1;
const already_owner: i64 = 4;

/// Milliseconds on the monotonic clock.
pub fn monotonicMs() i64 {
    return @divFloor(monotonicUs(), 1000);
}

/// Microseconds on the monotonic clock.
pub fn monotonicUs() i64 {
    var now: std.c.timespec = undefined;
    // Cannot fail: the clock exists and the pointer is valid.
    std.debug.assert(std.c.clock_gettime(.MONOTONIC, &now) == 0);
    return @as(i64, now.sec) * 1_000_000 + @divFloor(@as(i64, now.nsec), 1000);
}

/// A method call argument. `empty_array` is named by the signature of its elements.
pub const Arg = union(enum) { string: [:0]const u8, uint32: u32, int32: i32, empty_array: [:0]const u8 };

pub const Method = struct {
    destination: [:0]const u8,
    path: [:0]const u8,
    interface: [:0]const u8,
    member: [:0]const u8,
    args: []const Arg = &.{},
};

/// `tag` is the copy of the tag given to `call`. `reply` may be an error reply.
pub const ReplyFn = *const fn (context: *anyopaque, tag: []const u8, reply: Message) void;
pub const NameFn = *const fn (context: *anyopaque, owned: bool) void;
pub const SignalFn = *const fn (context: *anyopaque, signal: Message) void;
/// Returns whether the call was one it serves.
pub const MethodFn = *const fn (context: *anyopaque, call: Message) bool;
/// Returns whether the call was one it serves, in which case it has posted the reply.
pub const ObjectFn = *const fn (context: *anyopaque, call: Message) bool;
pub const TimerFn = *const fn (context: *anyopaque) void;

const Call = struct {
    bus: *Bus,
    pending: *c.DBusPendingCall,
    context: *anyopaque,
    tag: []u8,
    handler: union(enum) { reply: ReplyFn, name: NameFn },
};

const Timeout = struct { handle: *c.DBusTimeout, deadline: i64 };
const Timer = struct { context: *anyopaque, deadline: i64, function: TimerFn };
const Handler = struct { context: *anyopaque, function: SignalFn };
const Server = struct { context: *anyopaque, function: MethodFn };
const Object = struct { path: [:0]const u8, context: *anyopaque, function: ObjectFn };

pub const Bus = struct {
    gpa: std.mem.Allocator,
    connection: *c.DBusConnection,
    watches: std.ArrayList(*c.DBusWatch) = .empty,
    timeouts: std.ArrayList(Timeout) = .empty,
    /// The waits asked for with `after`; `timeouts` are libdbus's own.
    timers: std.ArrayList(Timer) = .empty,
    calls: std.ArrayList(*Call) = .empty,
    handlers: std.ArrayList(Handler) = .empty,
    server: ?Server = null,
    objects: std.ArrayList(Object) = .empty,

    /// Connects to `address`, or to the session bus when null. Blocks, so only at start-up.
    pub fn open(gpa: std.mem.Allocator, address: ?[:0]const u8) !*Bus {
        // DBusError has bit fields that Zig cannot lay out, so none is passed.
        const connection = if (address) |a|
            c.dbus_connection_open_private(a.ptr, null)
        else
            c.dbus_bus_get_private(c.DBUS_BUS_SESSION, null);
        const opened = connection orelse return error.ConnectFailed;
        const bus = gpa.create(Bus) catch |err| {
            c.dbus_connection_close(opened);
            c.dbus_connection_unref(opened);
            return err;
        };
        errdefer gpa.destroy(bus);
        bus.* = .{ .gpa = gpa, .connection = opened };
        errdefer bus.releaseLists();
        // Declared last to run first: closing calls `removeWatch` and `removeTimeout`,
        // which use `bus` and its lists.
        errdefer {
            c.dbus_connection_close(opened);
            c.dbus_connection_unref(opened);
        }
        // Losing the bus is reported by `dispatch`, not by exiting the process.
        c.dbus_connection_set_exit_on_disconnect(opened, 0);
        if (address != null and c.dbus_bus_register(opened, null) == 0) return error.ConnectFailed;
        if (c.dbus_connection_set_watch_functions(opened, addWatch, removeWatch, null, bus, null) == 0)
            return error.OutOfMemory;
        if (c.dbus_connection_set_timeout_functions(opened, addTimeout, removeTimeout, toggleTimeout, bus, null) == 0)
            return error.OutOfMemory;
        if (c.dbus_connection_add_filter(opened, filter, bus, null) == 0) return error.OutOfMemory;
        return bus;
    }

    pub fn close(self: *Bus) void {
        while (self.calls.pop()) |pending| self.drop(pending);
        c.dbus_connection_close(self.connection);
        c.dbus_connection_unref(self.connection);
        self.releaseLists();
        self.gpa.destroy(self);
    }

    fn releaseLists(self: *Bus) void {
        self.watches.deinit(self.gpa);
        self.timeouts.deinit(self.gpa);
        self.timers.deinit(self.gpa);
        self.calls.deinit(self.gpa);
        self.handlers.deinit(self.gpa);
        self.objects.deinit(self.gpa);
    }

    /// Fills `buffer` with what to poll now and returns the used part.
    pub fn pollFds(self: *Bus, buffer: []std.posix.pollfd) []std.posix.pollfd {
        var used: usize = 0;
        for (self.watches.items) |watch| {
            if (c.dbus_watch_get_enabled(watch) == 0) continue;
            const flags = c.dbus_watch_get_flags(watch);
            var events: i16 = 0;
            if (flags & c.DBUS_WATCH_READABLE != 0) events |= std.posix.POLL.IN;
            if (flags & c.DBUS_WATCH_WRITABLE != 0) events |= std.posix.POLL.OUT;
            // A connection has one read and one write watch.
            std.debug.assert(used < buffer.len);
            buffer[used] = .{ .fd = c.dbus_watch_get_unix_fd(watch), .events = events, .revents = 0 };
            used += 1;
        }
        return buffer[0..used];
    }

    /// Longest time to sleep in `poll`; null when only a descriptor can bring work.
    pub fn timeoutMs(self: *Bus) ?i32 {
        if (c.dbus_connection_get_dispatch_status(self.connection) == c.DBUS_DISPATCH_DATA_REMAINS) return 0;
        const now = monotonicMs();
        var shortest: ?i32 = null;
        for (self.timeouts.items) |timeout| {
            if (c.dbus_timeout_get_enabled(timeout.handle) == 0) continue;
            shortest = sooner(shortest, timeout.deadline - now);
        }
        for (self.timers.items) |timer| shortest = sooner(shortest, timer.deadline - now);
        return shortest;
    }

    fn sooner(shortest: ?i32, left: i64) i32 {
        const wait: i32 = @intCast(std.math.clamp(left, 0, std.math.maxInt(i32)));
        return if (shortest) |other| @min(other, wait) else wait;
    }

    /// Handles what `poll` reported and runs callbacks until nothing is buffered.
    pub fn dispatch(self: *Bus, ready: []const std.posix.pollfd) error{Disconnected}!void {
        for (ready) |entry| {
            if (entry.revents != 0) self.handleWatches(entry.fd, entry.revents);
        }
        self.handleTimeouts();
        while (c.dbus_connection_dispatch(self.connection) == c.DBUS_DISPATCH_DATA_REMAINS) {}
        // After the messages, which may call a timer off.
        self.runTimers();
        if (c.dbus_connection_get_is_connected(self.connection) == 0) return error.Disconnected;
    }

    fn handleWatches(self: *Bus, fd: std.posix.fd_t, revents: i16) void {
        var i: usize = 0;
        // Handling a watch may remove watches, so the length is read again each time.
        while (i < self.watches.items.len) : (i += 1) {
            const watch = self.watches.items[i];
            if (c.dbus_watch_get_unix_fd(watch) != fd or c.dbus_watch_get_enabled(watch) == 0) continue;
            const wanted = c.dbus_watch_get_flags(watch);
            var flags: c_uint = 0;
            if (revents & std.posix.POLL.IN != 0) flags |= wanted & c.DBUS_WATCH_READABLE;
            if (revents & std.posix.POLL.OUT != 0) flags |= wanted & c.DBUS_WATCH_WRITABLE;
            if (revents & std.posix.POLL.ERR != 0) flags |= c.DBUS_WATCH_ERROR;
            if (revents & std.posix.POLL.HUP != 0) flags |= c.DBUS_WATCH_HANGUP;
            // False means out of memory; the descriptor stays ready and is handled again.
            if (flags != 0) _ = c.dbus_watch_handle(watch, flags);
        }
    }

    fn handleTimeouts(self: *Bus) void {
        const now = monotonicMs();
        var i: usize = 0;
        while (i < self.timeouts.items.len) : (i += 1) {
            const timeout = &self.timeouts.items[i];
            if (c.dbus_timeout_get_enabled(timeout.handle) == 0 or timeout.deadline > now) continue;
            timeout.deadline = now + c.dbus_timeout_get_interval(timeout.handle);
            // False means out of memory; the timeout fires again after its interval.
            _ = c.dbus_timeout_handle(timeout.handle);
        }
    }

    fn runTimers(self: *Bus) void {
        const now = monotonicMs();
        var i: usize = 0;
        // A callback may add a timer, so the length is read again each time.
        while (i < self.timers.items.len) {
            if (self.timers.items[i].deadline > now) {
                i += 1;
                continue;
            }
            const timer = self.timers.orderedRemove(i);
            timer.function(timer.context);
        }
    }

    /// `callback` runs once, from the first `dispatch` `delay_ms` or more from now,
    /// unless `forget` comes first. `timeoutMs` counts the wait in.
    pub fn after(self: *Bus, delay_ms: i64, context: *anyopaque, callback: TimerFn) !void {
        try self.timers.append(self.gpa, .{ .context = context, .deadline = monotonicMs() + delay_ms, .function = callback });
    }

    /// Sends a method call. `callback` runs from `dispatch` unless `cancel` comes first.
    pub fn call(self: *Bus, method: Method, context: *anyopaque, tag: []const u8, callback: ReplyFn) !void {
        try self.send(method, context, tag, .{ .reply = callback });
    }

    /// Asks for a well-known name without queueing for it.
    pub fn requestName(self: *Bus, name: [:0]const u8, context: *anyopaque, callback: NameFn) !void {
        try self.send(.{
            .destination = daemon,
            .path = daemon_path,
            .interface = daemon,
            .member = "RequestName",
            .args = &.{ .{ .string = name }, .{ .uint32 = do_not_queue } },
        }, context, name, .{ .name = callback });
    }

    /// A call of `method` with its arguments, to append more to and give to `callDraft`.
    pub fn newCall(_: *Bus, method: Method) Draft {
        var draft: Draft = .{ .raw = c.dbus_message_new_method_call(
            method.destination.ptr,
            method.path.ptr,
            method.interface.ptr,
            method.member.ptr,
        ) };
        var out = draft.writer();
        for (method.args) |arg| switch (arg) {
            .string => |s| out.string(s),
            .uint32 => |n| out.uint32(n),
            .int32 => |n| out.int32(n),
            .empty_array => |signature| {
                var array = out.open(.array, signature);
                out.close(&array);
            },
        };
        return draft;
    }

    /// `call` with a message from `newCall`, which is freed.
    pub fn callDraft(self: *Bus, draft: *Draft, context: *anyopaque, tag: []const u8, callback: ReplyFn) !void {
        try self.sendDraft(draft, context, tag, .{ .reply = callback });
    }

    fn send(self: *Bus, method: Method, context: *anyopaque, tag: []const u8, handler: @FieldType(Call, "handler")) !void {
        var draft = self.newCall(method);
        try self.sendDraft(&draft, context, tag, handler);
    }

    fn sendDraft(self: *Bus, draft: *Draft, context: *anyopaque, tag: []const u8, handler: @FieldType(Call, "handler")) !void {
        const message = draft.raw orelse return error.OutOfMemory;
        defer c.dbus_message_unref(message);
        draft.raw = null;
        if (draft.failed) return error.OutOfMemory;

        const record = try self.gpa.create(Call);
        errdefer self.gpa.destroy(record);
        const copy = try self.gpa.dupe(u8, tag);
        errdefer self.gpa.free(copy);
        try self.calls.ensureUnusedCapacity(self.gpa, 1);

        var pending: ?*c.DBusPendingCall = null;
        if (c.dbus_connection_send_with_reply(self.connection, message, &pending, call_timeout_ms) == 0)
            return error.OutOfMemory;
        // libdbus gives no pending call once the connection is gone.
        const sent = pending orelse return error.Disconnected;
        record.* = .{ .bus = self, .pending = sent, .context = context, .tag = copy, .handler = handler };
        if (c.dbus_pending_call_set_notify(sent, notify, record, null) == 0) {
            c.dbus_pending_call_cancel(sent);
            c.dbus_pending_call_unref(sent);
            return error.OutOfMemory;
        }
        self.calls.appendAssumeCapacity(record);
    }

    fn drop(self: *Bus, record: *Call) void {
        c.dbus_pending_call_cancel(record.pending);
        self.free(record);
    }

    fn free(self: *Bus, record: *Call) void {
        c.dbus_pending_call_unref(record.pending);
        self.gpa.free(record.tag);
        self.gpa.destroy(record);
    }

    /// Asks the daemon to route the signals that `rule` describes to this connection.
    pub fn addMatch(self: *Bus, rule: [:0]const u8) void {
        // Without an error argument libdbus sends the request and does not wait.
        c.dbus_bus_add_match(self.connection, rule.ptr, null);
    }

    /// `callback` receives every signal that arrives, until `cancel`.
    pub fn onSignal(self: *Bus, context: *anyopaque, callback: SignalFn) !void {
        try self.handlers.append(self.gpa, .{ .context = context, .function = callback });
    }

    /// `callback` receives the method calls made to this connection, until `cancel`.
    /// A call it serves is answered with an empty reply; libdbus refuses the others.
    pub fn onMethod(self: *Bus, context: *anyopaque, callback: MethodFn) void {
        self.server = .{ .context = context, .function = callback };
    }

    /// `callback` receives the method calls made to the object at `path`, which `onMethod`
    /// then does not, until `cancel`. `path` must outlive that.
    pub fn serve(self: *Bus, path: [:0]const u8, context: *anyopaque, callback: ObjectFn) !void {
        try self.objects.append(self.gpa, .{ .path = path, .context = context, .function = callback });
    }

    /// The reply to `call`, to be filled and given to `post`.
    pub fn replyTo(_: *Bus, call_message: Message) Draft {
        return .{ .raw = c.dbus_message_new_method_return(call_message.raw) };
    }

    /// A signal of an object of this connection, to be filled and given to `post`.
    pub fn newSignal(_: *Bus, path: [:0]const u8, interface: [:0]const u8, member: [:0]const u8) Draft {
        return .{ .raw = c.dbus_message_new_signal(path.ptr, interface.ptr, member.ptr) };
    }

    /// The arguments of `call`, or null after it was refused for having others than `signature`.
    pub fn arguments(self: *Bus, call_message: Message, signature: [:0]const u8) ?Reader {
        if (call_message.hasSignature(signature)) return call_message.reader();
        self.refuse(call_message, "org.freedesktop.DBus.Error.InvalidArgs", "wrong signature");
        return null;
    }

    /// Answers `call` with the error `name`.
    pub fn refuse(self: *Bus, call_message: Message, name: [:0]const u8, reason: [:0]const u8) void {
        var draft: Draft = .{ .raw = c.dbus_message_new_error(call_message.raw, name.ptr, reason.ptr) };
        self.post(&draft);
    }

    /// Queues `draft` to be sent and frees it. It leaves through the write watch.
    pub fn post(self: *Bus, draft: *Draft) void {
        const raw = draft.raw orelse return std.log.warn("no memory for a D-Bus message", .{});
        defer c.dbus_message_unref(raw);
        draft.raw = null;
        if (draft.failed or c.dbus_connection_send(self.connection, raw, null) == 0)
            std.log.warn("no memory for a D-Bus message", .{});
    }

    /// Forgets the calls and timers of `context`, whose handlers and servers stay.
    pub fn forget(self: *Bus, context: *anyopaque) void {
        var i: usize = 0;
        while (i < self.calls.items.len) {
            if (self.calls.items[i].context == context) self.drop(self.calls.swapRemove(i)) else i += 1;
        }
        i = 0;
        while (i < self.timers.items.len) {
            if (self.timers.items[i].context == context) _ = self.timers.orderedRemove(i) else i += 1;
        }
    }

    /// Forgets everything of `context`; call before it dies.
    pub fn cancel(self: *Bus, context: *anyopaque) void {
        self.forget(context);
        var i: usize = 0;
        while (i < self.handlers.items.len) {
            if (self.handlers.items[i].context == context) _ = self.handlers.orderedRemove(i) else i += 1;
        }
        if (self.server) |server| {
            if (server.context == context) self.server = null;
        }
        i = 0;
        while (i < self.objects.items.len) {
            if (self.objects.items[i].context == context) _ = self.objects.orderedRemove(i) else i += 1;
        }
    }

    fn notify(pending: ?*c.DBusPendingCall, data: ?*anyopaque) callconv(.c) void {
        const record: *Call = @ptrCast(@alignCast(data.?));
        const self = record.bus;
        const index = std.mem.findScalar(*Call, self.calls.items, record).?;
        _ = self.calls.swapRemove(index);
        defer self.free(record);
        const reply: Message = .{ .raw = c.dbus_pending_call_steal_reply(pending).? };
        defer c.dbus_message_unref(reply.raw);
        switch (record.handler) {
            .reply => |callback| callback(record.context, record.tag, reply),
            .name => |callback| {
                var reader = reply.reader();
                const code = if (reply.isError()) null else reader.int();
                callback(record.context, code == primary_owner or code == already_owner);
            },
        }
    }

    fn filter(_: ?*c.DBusConnection, raw: ?*c.DBusMessage, data: ?*anyopaque) callconv(.c) c.DBusHandlerResult {
        const self: *Bus = @ptrCast(@alignCast(data.?));
        const message: Message = .{ .raw = raw.? };
        switch (c.dbus_message_get_type(message.raw)) {
            c.DBUS_MESSAGE_TYPE_SIGNAL => for (self.handlers.items) |handler| handler.function(handler.context, message),
            c.DBUS_MESSAGE_TYPE_METHOD_CALL => return self.serveCall(message),
            else => {},
        }
        return c.DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
    }

    /// Hands a method call to the object at its path, else to the method server. A call
    /// neither serves is left to libdbus, which answers that it is unknown.
    fn serveCall(self: *Bus, call_message: Message) c.DBusHandlerResult {
        const path = call_message.path() orelse return c.DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
        for (self.objects.items) |object| {
            if (!std.mem.eql(u8, object.path, path)) continue;
            return if (object.function(object.context, call_message))
                c.DBUS_HANDLER_RESULT_HANDLED
            else
                c.DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
        }
        const server = self.server orelse return c.DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
        if (!server.function(server.context, call_message)) return c.DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
        var reply = self.replyTo(call_message);
        self.post(&reply);
        return c.DBUS_HANDLER_RESULT_HANDLED;
    }

    fn addWatch(watch: ?*c.DBusWatch, data: ?*anyopaque) callconv(.c) c.dbus_bool_t {
        const self: *Bus = @ptrCast(@alignCast(data.?));
        self.watches.append(self.gpa, watch.?) catch return 0;
        return 1;
    }

    fn removeWatch(watch: ?*c.DBusWatch, data: ?*anyopaque) callconv(.c) void {
        const self: *Bus = @ptrCast(@alignCast(data.?));
        if (std.mem.findScalar(*c.DBusWatch, self.watches.items, watch.?)) |i| _ = self.watches.orderedRemove(i);
    }

    fn addTimeout(handle: ?*c.DBusTimeout, data: ?*anyopaque) callconv(.c) c.dbus_bool_t {
        const self: *Bus = @ptrCast(@alignCast(data.?));
        const deadline = monotonicMs() + c.dbus_timeout_get_interval(handle);
        self.timeouts.append(self.gpa, .{ .handle = handle.?, .deadline = deadline }) catch return 0;
        return 1;
    }

    fn removeTimeout(handle: ?*c.DBusTimeout, data: ?*anyopaque) callconv(.c) void {
        const self: *Bus = @ptrCast(@alignCast(data.?));
        for (self.timeouts.items, 0..) |timeout, i| {
            if (timeout.handle != handle.?) continue;
            _ = self.timeouts.orderedRemove(i);
            return;
        }
    }

    /// Re-enabling a timeout restarts its interval.
    fn toggleTimeout(handle: ?*c.DBusTimeout, data: ?*anyopaque) callconv(.c) void {
        const self: *Bus = @ptrCast(@alignCast(data.?));
        for (self.timeouts.items) |*timeout| {
            if (timeout.handle == handle.?) timeout.deadline = monotonicMs() + c.dbus_timeout_get_interval(handle);
        }
    }
};

test {
    _ = @import("private_test.zig");
}
