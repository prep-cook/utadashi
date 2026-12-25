//! The D-Bus interface, the tray and the command line.

const std = @import("std");
const bus = @import("bus");
const text = @import("text");

const menu = @import("menu.zig");
const tray = @import("tray.zig");
pub const Appearance = @import("appearance.zig").Appearance;
pub const KWin = @import("kwin.zig").KWin;
pub const Tray = tray.Tray;
pub const iconThemePath = tray.iconThemePath;

/// The well-known name, which is also the interface. Holding it is what makes one instance.
pub const bus_name = "io.github.prep_cook.utadashi";
const object_path = "/io/github/prep_cook/utadashi";

const notifications = "org.freedesktop.Notifications";
const notify_wait_ms = 1000;

pub const Command = enum {
    lock,
    unlock,
    show,
    hide,
    next_output,
    reset_position,

    /// The D-Bus method.
    fn member(self: Command) [:0]const u8 {
        return switch (self) {
            .lock => "Lock",
            .unlock => "Unlock",
            .show => "Show",
            .hide => "Hide",
            .next_output => "NextOutput",
            .reset_position => "ResetPosition",
        };
    }

    /// The word on the command line.
    fn word(self: Command) []const u8 {
        return switch (self) {
            .next_output => "next-output",
            .reset_position => "reset-position",
            else => @tagName(self),
        };
    }
};

/// What the command line asks for.
pub const Action = union(enum) { run, send: Command, probe, version, help };

/// Reads what follows the program name. Null when it means nothing.
pub fn parse(args: []const [:0]const u8) ?Action {
    if (args.len == 0) return .run;
    if (args.len > 1) return null;
    const arg = args[0];
    for (std.enums.values(Command)) |command| {
        if (std.mem.eql(u8, arg, command.word())) return .{ .send = command };
    }
    if (std.mem.eql(u8, arg, "probe")) return .probe;
    if (std.mem.eql(u8, arg, "--version")) return .version;
    if (std.mem.eql(u8, arg, "--help")) return .help;
    return null;
}

/// The running instance's side: holds the name and queues the commands it receives.
pub const Service = struct {
    gpa: std.mem.Allocator,
    commands: std.ArrayList(Command) = .empty,
    /// Null until the daemon has answered the request for the name.
    owned: ?bool = null,

    /// Takes the name and serves its methods from then on. False when another
    /// instance holds it. Blocks, so only at start-up; `self` must not move until `deinit`.
    pub fn start(self: *Service, connection: *bus.Bus) !bool {
        // Before the name, so that no call to it can arrive unserved.
        connection.onMethod(self, onMethod);
        try connection.requestName(bus_name, self, onName);
        try wait(connection, &self.owned);
        return self.owned.?;
    }

    pub fn deinit(self: *Service, connection: *bus.Bus) void {
        connection.cancel(self);
        self.commands.deinit(self.gpa);
    }

    /// The oldest command not yet taken.
    pub fn next(self: *Service) ?Command {
        return if (self.commands.items.len > 0) self.commands.orderedRemove(0) else null;
    }

    fn onName(context: *anyopaque, owned: bool) void {
        const self: *Service = @ptrCast(@alignCast(context));
        self.owned = owned;
    }

    fn onMethod(context: *anyopaque, call: bus.Message) bool {
        const self: *Service = @ptrCast(@alignCast(context));
        for (std.enums.values(Command)) |command| {
            if (!call.isMethodCall(bus_name, command.member())) continue;
            // Unqueued, the call is refused, so the caller does not hear that it was done.
            self.commands.append(self.gpa, command) catch |err| {
                std.log.warn("command dropped: {t}", .{err});
                return false;
            };
            return true;
        }
        return false;
    }
};

pub const Delivery = enum { done, not_running, no_answer };

/// Prints the reason for giving up and returns the exit status.
pub fn refuse(language: text.Language, reason: text.Key) u8 {
    std.debug.print("{s}\n", .{text.get(language, reason)});
    return 1;
}

/// `refuse` for a program started from a menu, which shows no terminal: the reason is
/// sent as a notification too.
pub fn cannotStart(connection: *bus.Bus, language: text.Language, reason: text.Key) u8 {
    const status = refuse(language, reason);
    tell(connection, language, reason);
    return status;
}

/// `notify` with one of the program's own texts. It is no error when that fails.
pub fn tell(connection: *bus.Bus, language: text.Language, what: text.Key) void {
    notify(connection, text.get(language, what)) catch |err| std.log.warn("notification not sent: {t}", .{err});
}

/// `send` for the command line: the exit status, a failure being printed.
pub fn order(connection: *bus.Bus, language: text.Language, command: Command) !u8 {
    return switch (try send(connection, command)) {
        .done => 0,
        .not_running => refuse(language, .not_running),
        .no_answer => refuse(language, .no_answer),
    };
}

/// Sends `command` to the running instance. Blocks until it answers or libdbus gives up.
pub fn send(connection: *bus.Bus, command: Command) !Delivery {
    return callMethod(connection, command.member());
}

fn callMethod(connection: *bus.Bus, member: [:0]const u8) !Delivery {
    var answer: Answer = .{};
    defer connection.cancel(&answer);
    try connection.call(.{
        .destination = bus_name,
        .path = object_path,
        .interface = bus_name,
        .member = member,
    }, &answer, "", Answer.onReply);
    try wait(connection, &answer.delivery);
    return answer.delivery.?;
}

/// Shows `body` as a desktop notification, for a person who sees no terminal. Waits
/// a second at most for the reply, and it is no error when no service takes it.
fn notify(connection: *bus.Bus, body: [:0]const u8) !void {
    var answered = false;
    defer connection.cancel(&answered);
    try connection.call(.{
        .destination = notifications,
        .path = "/org/freedesktop/Notifications",
        .interface = notifications,
        .member = "Notify",
        // App, the id it replaces, icon, summary, body, actions, hints, the default timeout.
        .args = &.{
            .{ .string = "utadashi" },
            .{ .uint32 = 0 },
            .{ .string = "utadashi" },
            .{ .string = "utadashi" },
            .{ .string = body },
            .{ .empty_array = "s" },
            .{ .empty_array = "{sv}" },
            .{ .int32 = -1 },
        },
    }, &answered, "", onNotified);
    const deadline = bus.monotonicMs() + notify_wait_ms;
    while (!answered) {
        const left = deadline - bus.monotonicMs();
        if (left <= 0) return;
        var buffer: [4]std.posix.pollfd = undefined;
        const fds = connection.pollFds(&buffer);
        _ = try std.posix.poll(fds, @intCast(@min(connection.timeoutMs() orelse left, left)));
        try connection.dispatch(fds);
    }
}

fn onNotified(context: *anyopaque, _: []const u8, _: bus.Message) void {
    const answered: *bool = @ptrCast(@alignCast(context));
    answered.* = true;
}

const Answer = struct {
    delivery: ?Delivery = null,

    fn onReply(context: *anyopaque, _: []const u8, reply: bus.Message) void {
        const self: *Answer = @ptrCast(@alignCast(context));
        self.delivery = if (!reply.isError())
            .done
        else if (reply.isNamedError("org.freedesktop.DBus.Error.ServiceUnknown"))
            .not_running
        else
            .no_answer;
    }
};

/// Turns the poll loop until a callback has set `answer`. Every call ends: libdbus
/// answers one that gets no reply with an error.
fn wait(connection: *bus.Bus, answer: anytype) !void {
    while (answer.* == null) try turn(connection, -1);
}

/// One turn of a poll loop that serves only `connection`, at most `limit` ms.
fn turn(connection: *bus.Bus, limit: i32) !void {
    var buffer: [4]std.posix.pollfd = undefined;
    const fds = connection.pollFds(&buffer);
    const timeout = connection.timeoutMs() orelse limit;
    _ = try std.posix.poll(fds, if (limit < 0) timeout else @min(timeout, limit));
    try connection.dispatch(fds);
}

const testing = std.testing;
const Daemon = @import("test_daemon.zig").Daemon;

/// Serves a connection on its own thread, as the running instance's poll loop would.
const Pump = struct {
    connection: *bus.Bus,
    done: std.atomic.Value(bool) = .init(false),
    thread: std.Thread = undefined,

    fn start(self: *Pump) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    fn stop(self: *Pump) void {
        self.done.store(true, .release);
        self.thread.join();
    }

    fn run(self: *Pump) void {
        while (!self.done.load(.acquire)) {
            turn(self.connection, 10) catch |err| return std.log.err("test bus: {t}", .{err});
        }
    }
};

test {
    _ = Appearance;
    _ = KWin;
    _ = menu;
    _ = @import("tray_test.zig");
}

test "each command word reaches the running instance as that command" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    const running = try daemon.connect();
    defer running.close();
    const terminal = try daemon.connect();
    defer terminal.close();
    var service: Service = .{ .gpa = testing.allocator };
    defer service.deinit(running);
    try testing.expect(try service.start(running));

    const words = [_]struct { [:0]const u8, Command }{
        .{ "lock", .lock },
        .{ "unlock", .unlock },
        .{ "show", .show },
        .{ "hide", .hide },
        .{ "next-output", .next_output },
        .{ "reset-position", .reset_position },
    };
    for (words) |case| {
        var pump: Pump = .{ .connection = running };
        try pump.start();
        const delivery = send(terminal, parse(&.{case[0]}).?.send);
        pump.stop();
        try testing.expectEqual(.done, try delivery);
        try testing.expectEqual(case[1], service.next().?);
        try testing.expectEqual(null, service.next());
    }

    var pump: Pump = .{ .connection = running };
    try pump.start();
    const refused = callMethod(terminal, "Quit");
    pump.stop();
    try testing.expectEqual(.no_answer, try refused);
    try testing.expectEqual(null, service.next());
}

test "without a running instance a command says so" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    const terminal = try daemon.connect();
    defer terminal.close();
    try testing.expectEqual(.not_running, try send(terminal, .lock));
}

test "a second instance does not get the name and shows the first" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    const running = try daemon.connect();
    defer running.close();
    const again = try daemon.connect();
    defer again.close();
    var first: Service = .{ .gpa = testing.allocator };
    defer first.deinit(running);
    try testing.expect(try first.start(running));
    var second: Service = .{ .gpa = testing.allocator };
    defer second.deinit(again);
    try testing.expect(!try second.start(again));

    var pump: Pump = .{ .connection = running };
    try pump.start();
    const delivery = send(again, .show);
    pump.stop();
    try testing.expectEqual(.done, try delivery);
    try testing.expectEqual(.show, first.next().?);
    try testing.expectEqual(null, second.next());
}

/// A notification service that keeps the last notification it was sent.
const FakeNotifications = struct {
    owned: bool = false,
    calls: usize = 0,
    text: [512]u8 = undefined,
    used: usize = 0,

    fn start(self: *FakeNotifications, connection: *bus.Bus) !void {
        connection.onMethod(self, onMethod);
        try connection.requestName(notifications, self, onName);
        while (!self.owned) try turn(connection, 10);
    }

    fn onName(context: *anyopaque, owned: bool) void {
        const self: *FakeNotifications = @ptrCast(@alignCast(context));
        self.owned = owned;
    }

    /// Writes the arguments as `app|id|icon|summary|body|timeout`.
    fn onMethod(context: *anyopaque, call: bus.Message) bool {
        const self: *FakeNotifications = @ptrCast(@alignCast(context));
        if (!call.isMethodCall(notifications, "Notify")) return false;
        var args = call.reader();
        const app = args.string() orelse return false;
        const id = args.int() orelse return false;
        const icon = args.string() orelse return false;
        const summary = args.string() orelse return false;
        const body = args.string() orelse return false;
        args.skip();
        args.skip();
        const timeout = args.int() orelse return false;
        const written = std.fmt.bufPrint(&self.text, "{s}|{d}|{s}|{s}|{s}|{d}", .{ app, id, icon, summary, body, timeout }) catch return false;
        self.used = written.len;
        self.calls += 1;
        return true;
    }
};

test "a notification reaches the service with the text, the name and the icon" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    const service = try daemon.connect();
    defer service.close();
    const program = try daemon.connect();
    defer program.close();
    var fake: FakeNotifications = .{};
    try fake.start(service);

    var pump: Pump = .{ .connection = service };
    try pump.start();
    const sent = notify(program, "無法連線");
    pump.stop();
    try sent;
    try testing.expectEqual(1, fake.calls);
    try testing.expectEqualStrings("utadashi|0|utadashi|utadashi|無法連線|-1", fake.text[0..fake.used]);
}

test "a notification is not waited for without a service, or for more than a second" {
    var daemon = try Daemon.start();
    defer daemon.stop();
    const program = try daemon.connect();
    defer program.close();
    var started = bus.monotonicMs();
    try notify(program, "text");
    try testing.expect(bus.monotonicMs() - started < 900);

    // A service that does not answer.
    const service = try daemon.connect();
    defer service.close();
    var fake: FakeNotifications = .{};
    try fake.start(service);
    started = bus.monotonicMs();
    try notify(program, "text");
    const waited = bus.monotonicMs() - started;
    try testing.expect(waited >= 1000 and waited < 3000);
}

test "the command line" {
    try testing.expectEqual(Action.run, parse(&.{}).?);
    try testing.expectEqual(Action.probe, parse(&.{"probe"}).?);
    try testing.expectEqual(Action.version, parse(&.{"--version"}).?);
    try testing.expectEqual(Action.help, parse(&.{"--help"}).?);
    try testing.expectEqual(null, parse(&.{"next_output"}));
    try testing.expectEqual(null, parse(&.{"run"}));
    try testing.expectEqual(null, parse(&.{ "lock", "now" }));
}
