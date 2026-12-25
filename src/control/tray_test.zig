//! The tray item and its menu over a private bus, with a watcher and a host that stand
//! for Plasma's.

const std = @import("std");
const bus = @import("bus");
const Daemon = @import("test_daemon.zig").Daemon;
const tray = @import("tray.zig");

const Tray = tray.Tray;
const Choice = tray.Choice;
const testing = std.testing;

const sni = "org.kde.StatusNotifierItem";
const dbusmenu = "com.canonical.dbusmenu";
const properties = "org.freedesktop.DBus.Properties";
const watcher = "org.kde.StatusNotifierWatcher";

/// Plasma's side of one connection: the watcher, when it asks for that name, and the
/// host that calls the item and hears its signals.
const Host = struct {
    connection: *bus.Bus,
    owned: bool = false,
    registrations: usize = 0,
    /// Answer no registration, as a watcher that does not serve its object yet.
    refusing: bool = false,
    refused: usize = 0,
    /// The last reply: its arguments dumped, or the name of the error.
    reply: [4096]u8 = undefined,
    reply_len: ?usize = null,
    /// The signals heard, a line each.
    heard: [2048]u8 = undefined,
    heard_len: usize = 0,

    /// Listens to the item's signals.
    fn listen(self: *Host) !void {
        try self.connection.onSignal(self, onSignal);
        self.connection.addMatch("type='signal',interface='" ++ sni ++ "'");
        self.connection.addMatch("type='signal',interface='" ++ dbusmenu ++ "'");
    }

    fn watch(self: *Host) !void {
        self.connection.onMethod(self, onMethod);
        try self.connection.requestName(watcher, self, onName);
    }

    fn onName(context: *anyopaque, owned: bool) void {
        const self: *Host = @ptrCast(@alignCast(context));
        self.owned = owned;
    }

    fn onMethod(context: *anyopaque, call: bus.Message) bool {
        const self: *Host = @ptrCast(@alignCast(context));
        if (!call.isMethodCall(watcher, "RegisterStatusNotifierItem") or !call.hasSignature("s")) return false;
        if (self.refusing) {
            self.refused += 1;
            return false;
        }
        var args = call.reader();
        std.testing.expectEqualStrings("io.github.prep_cook.utadashi", args.string().?) catch return false;
        self.registrations += 1;
        return true;
    }

    fn onReply(context: *anyopaque, _: []const u8, reply: bus.Message) void {
        const self: *Host = @ptrCast(@alignCast(context));
        var out: std.Io.Writer = .fixed(&self.reply);
        var args = reply.reader();
        if (reply.errorName()) |name| {
            out.writeAll(name) catch @panic("reply too long");
        } else args.dump(&out) catch @panic("reply too long");
        self.reply_len = out.end;
    }

    fn onSignal(context: *anyopaque, signal: bus.Message) void {
        const self: *Host = @ptrCast(@alignCast(context));
        const signals = [_]struct { [:0]const u8, [:0]const u8 }{
            .{ sni, "NewTitle" },                    .{ sni, "NewToolTip" },
            .{ dbusmenu, "ItemsPropertiesUpdated" }, .{ dbusmenu, "LayoutUpdated" },
        };
        for (signals) |known| {
            if (!signal.isSignal(known[0], known[1])) continue;
            var out: std.Io.Writer = .fixed(self.heard[self.heard_len..]);
            var args = signal.reader();
            out.print("{s} ", .{known[1]}) catch @panic("too many signals");
            args.dump(&out) catch @panic("too many signals");
            out.writeAll("\n") catch @panic("too many signals");
            self.heard_len += out.end;
        }
    }

    /// The signals heard since this was last asked.
    fn take(self: *Host) []const u8 {
        defer self.heard_len = 0;
        return self.heard[0..self.heard_len];
    }
};

/// The program's tray on one connection of a private bus, and a host on another.
const Rig = struct {
    daemon: Daemon,
    program: *bus.Bus,
    host: Host,
    item: Tray,
    /// The program's unique name, which the host calls.
    name: [:0]u8 = undefined,

    fn init(self: *Rig, watched: bool) !void {
        const daemon = try Daemon.start();
        self.* = .{ .daemon = daemon, .program = undefined, .host = undefined, .item = .init(.zh_tw, "/opt/share/icons") };
        self.program = try self.daemon.connect();
        self.host = .{ .connection = try self.daemon.connect() };
        try self.host.listen();
        if (watched) {
            try self.host.watch();
            try self.turnUntil(Rig.owned);
        }
        // The daemon tells a connection its own name when asked who owns it.
        try self.program.requestName("org.utadashi.Test", self, onName);
        try self.host.connection.call(.{
            .destination = bus.daemon,
            .path = bus.daemon_path,
            .interface = bus.daemon,
            .member = "GetNameOwner",
            .args = &.{.{ .string = "org.utadashi.Test" }},
        }, &self.host, "", Host.onReply);
        const quoted = try self.answer();
        self.name = try testing.allocator.dupeSentinel(u8, quoted[1 .. quoted.len - 1], 0);
        try self.item.start(self.program);
    }

    fn onName(_: *anyopaque, _: bool) void {}

    fn deinit(self: *Rig) void {
        self.item.stop();
        self.program.close();
        self.host.connection.close();
        testing.allocator.free(self.name);
        self.daemon.stop();
    }

    fn turn(self: *Rig) !void {
        for ([_]*bus.Bus{ self.program, self.host.connection }) |connection| try turnOne(connection);
    }

    fn turnOne(connection: *bus.Bus) !void {
        var buffer: [4]std.posix.pollfd = undefined;
        const fds = connection.pollFds(&buffer);
        _ = try std.posix.poll(fds, @min(connection.timeoutMs() orelse 5, 5));
        try connection.dispatch(fds);
    }

    /// Puts a watcher that has said nothing yet in the place of the one there was.
    fn replaceHost(self: *Rig, refusing: bool) !void {
        self.host.connection.close();
        self.host = .{ .connection = try self.daemon.connect(), .refusing = refusing };
    }

    fn refusedOnce(self: *Rig) bool {
        return self.host.refused == 1;
    }

    fn refusedThrice(self: *Rig) bool {
        return self.host.refused == 3;
    }

    /// The program waits longer than any call of it may stay unanswered.
    fn waitingLong(self: *Rig) bool {
        return (self.program.timeoutMs() orelse 0) > 10_000;
    }

    fn idle(self: *Rig) bool {
        return self.program.timeoutMs() == null;
    }

    fn turnUntil(self: *Rig, done: *const fn (*Rig) bool) !void {
        const deadline = bus.monotonicMs() + 3000;
        while (!done(self)) {
            if (bus.monotonicMs() > deadline) return error.NothingHappened;
            try self.turn();
        }
    }

    fn owned(self: *Rig) bool {
        return self.host.owned;
    }

    fn registered(self: *Rig) bool {
        return self.host.registrations > 0;
    }

    fn answered(self: *Rig) bool {
        return self.host.reply_len != null;
    }

    fn answer(self: *Rig) ![]const u8 {
        try self.turnUntil(Rig.answered);
        defer self.host.reply_len = null;
        return self.host.reply[0..self.host.reply_len.?];
    }

    fn request(self: *Rig, object: [:0]const u8, interface: [:0]const u8, member: [:0]const u8, args: []const bus.Arg) bus.Draft {
        return self.host.connection.newCall(.{ .destination = self.name, .path = object, .interface = interface, .member = member, .args = args });
    }

    fn send(self: *Rig, draft: *bus.Draft) ![]const u8 {
        try self.host.connection.callDraft(draft, &self.host, "", Host.onReply);
        return self.answer();
    }

    fn ask(self: *Rig, object: [:0]const u8, interface: [:0]const u8, member: [:0]const u8, args: []const bus.Arg) ![]const u8 {
        var draft = self.request(object, interface, member, args);
        return self.send(&draft);
    }

    fn menu(self: *Rig, member: [:0]const u8, args: []const bus.Arg) ![]const u8 {
        return self.ask("/MenuBar", dbusmenu, member, args);
    }

    /// An `Event` as the host sends it.
    fn event(self: *Rig, id: i32, kind: [:0]const u8) ![]const u8 {
        var draft = self.request("/MenuBar", dbusmenu, "Event", &.{ .{ .int32 = id }, .{ .string = kind } });
        var out = draft.writer();
        out.variant(.{ .int32 = 0 });
        out.uint32(0);
        return self.send(&draft);
    }

    /// Lets every signal sent so far arrive: the reply to a later call comes after them.
    fn heard(self: *Rig) ![]const u8 {
        _ = try self.menu("AboutToShow", &.{.{ .int32 = 0 }});
        return self.host.take();
    }
};

test "the item registers with the watcher and tells its properties" {
    var rig: Rig = undefined;
    try rig.init(true);
    defer rig.deinit();
    try rig.turnUntil(Rig.registered);
    rig.item.update(.{ .language = .zh_tw }, "青い風", "テスト");
    try testing.expectEqualStrings(
        "[{\"Category\" <\"ApplicationStatus\">} {\"Id\" <\"utadashi\">} {\"Title\" <\"utadashi · 青い風 · テスト\">} " ++
            "{\"Status\" <\"Active\">} {\"WindowId\" <0>} {\"IconName\" <\"utadashi-symbolic\">} " ++
            "{\"IconThemePath\" <\"/opt/share/icons\">} {\"ToolTip\" <(\"utadashi-symbolic\" [] \"utadashi\" \"青い風 · テスト\")>} " ++
            "{\"ItemIsMenu\" <false>} {\"Menu\" <\"/MenuBar\">}]",
        try rig.ask("/StatusNotifierItem", properties, "GetAll", &.{.{ .string = sni }}),
    );
    try testing.expectEqualStrings("<\"Active\">", try rig.ask("/StatusNotifierItem", properties, "Get", &.{ .{ .string = sni }, .{ .string = "Status" } }));
    try testing.expectEqualStrings("<3>", try rig.ask("/MenuBar", properties, "Get", &.{ .{ .string = dbusmenu }, .{ .string = "Version" } }));
    try testing.expectEqualStrings(
        "[{\"Version\" <3>} {\"TextDirection\" <\"ltr\">} {\"Status\" <\"normal\">} {\"IconThemePath\" <[]>}]",
        try rig.ask("/MenuBar", properties, "GetAll", &.{.{ .string = dbusmenu }}),
    );
    const unknown = "org.freedesktop.DBus.Error.UnknownProperty";
    try testing.expectEqualStrings(unknown, try rig.ask("/StatusNotifierItem", properties, "Get", &.{ .{ .string = sni }, .{ .string = "Colour" } }));
    try testing.expectEqualStrings(unknown, try rig.ask("/StatusNotifierItem", properties, "Get", &.{ .{ .string = dbusmenu }, .{ .string = "Status" } }));
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.UnknownInterface", try rig.ask("/StatusNotifierItem", properties, "GetAll", &.{.{ .string = "x.y" }}));
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.PropertyReadOnly", try rig.ask("/StatusNotifierItem", properties, "Set", &.{ .{ .string = sni }, .{ .string = "Status" } }));
}

test "a watcher that appears later, or restarts, is registered with" {
    var rig: Rig = undefined;
    try rig.init(false);
    defer rig.deinit();
    // The registration without a watcher has been refused by now.
    for (0..10) |_| try rig.turn();
    try rig.host.watch();
    try rig.turnUntil(Rig.registered);

    rig.host.connection.close();
    rig.host = .{ .connection = try rig.daemon.connect() };
    try rig.host.listen();
    try rig.host.watch();
    try rig.turnUntil(Rig.registered);
}

test "a watcher that has its name before it answers is asked again" {
    var rig: Rig = undefined;
    try rig.init(true);
    defer rig.deinit();
    try rig.turnUntil(Rig.registered);

    try rig.replaceHost(true);
    try rig.host.watch();
    try rig.turnUntil(Rig.refusedOnce);
    rig.host.refusing = false;
    try rig.turnUntil(Rig.registered);
    // Nothing is left to wake for.
    for (0..10) |_| try rig.turn();
    try testing.expectEqual(null, rig.program.timeoutMs());
}

test "a watcher that never answers is asked a few times, then left alone" {
    var rig: Rig = undefined;
    try rig.init(false);
    defer rig.deinit();
    rig.item.retry_ms = &.{ 10, 20 };
    rig.host.refusing = true;
    try rig.host.watch();
    try rig.turnUntil(Rig.refusedThrice);
    try rig.turnUntil(Rig.idle);
    for (0..20) |_| try rig.turn();
    try testing.expectEqual(3, rig.host.refused);
}

test "the retries end with their watcher, and the next one is counted from the start" {
    var rig: Rig = undefined;
    try rig.init(false);
    defer rig.deinit();
    rig.item.retry_ms = &.{ 10, 60_000 };
    for (0..2) |_| {
        try rig.replaceHost(true);
        try rig.host.watch();
        // Asked again after the short wait, and now waiting out the long one.
        try rig.turnUntil(Rig.waitingLong);
        try testing.expectEqual(2, rig.host.refused);
        try rig.replaceHost(false);
        try rig.turnUntil(Rig.idle);
    }
}

test "a registration that its watcher left unanswered is not tried again" {
    var rig: Rig = undefined;
    try rig.init(false);
    defer rig.deinit();
    for (0..10) |_| try rig.turn();
    try rig.host.watch();
    // Only the watcher, then only the program: the call is sent and never read.
    while (!rig.host.owned) try Rig.turnOne(rig.host.connection);
    while (rig.program.calls.items.len == 0) try Rig.turnOne(rig.program);
    try Rig.turnOne(rig.program);
    try rig.replaceHost(false);
    for (0..20) |_| try rig.turn();
    try testing.expectEqual(null, rig.program.timeoutMs());
}

test "a forged word of a new watcher is ignored" {
    var rig: Rig = undefined;
    try rig.init(true);
    defer rig.deinit();
    try rig.turnUntil(Rig.registered);
    // As a rule of another part of the program would let it in.
    rig.program.addMatch("type='signal',member='NameOwnerChanged'");
    // The daemon has the rule once it answers what was asked after it.
    try rig.program.call(.{ .destination = bus.daemon, .path = bus.daemon_path, .interface = bus.daemon, .member = "GetId" }, &rig.host, "", Host.onReply);
    _ = try rig.answer();
    var forged = rig.host.connection.newSignal(bus.daemon_path, bus.daemon, "NameOwnerChanged");
    var out = forged.writer();
    out.string(watcher);
    out.string("");
    out.string(":1.99");
    rig.host.connection.post(&forged);
    for (0..20) |_| try rig.turn();
    try testing.expectEqual(1, rig.host.registrations);
}

test "the menu's layout and properties" {
    var rig: Rig = undefined;
    try rig.init(true);
    defer rig.deinit();
    rig.item.update(.{ .language = .zh_tw, .locked = true }, "", "");

    const depth_all: []const bus.Arg = &.{ .{ .int32 = 0 }, .{ .int32 = -1 }, .{ .empty_array = "s" } };
    const separator = "{\"type\" <\"separator\">}";
    const item = struct {
        inline fn of(comptime id: []const u8, comptime props: []const u8) []const u8 {
            return "<(" ++ id ++ " [" ++ props ++ "] [])>";
        }
        inline fn entry(comptime label: []const u8, comptime enabled: []const u8) []const u8 {
            return "{\"label\" <\"" ++ label ++ "\">} {\"enabled\" <" ++ enabled ++ ">}";
        }
    };
    try testing.expectEqualStrings("1 (0 [{\"children-display\" <\"submenu\">}] [" ++
        item.of("1", item.entry("隱藏歌詞", "true")) ++ " " ++
        item.of("2", item.entry("解除鎖定", "true")) ++ " " ++
        item.of("3", separator) ++ " " ++
        item.of("4", item.entry("選擇歌詞…", "false")) ++ " " ++
        item.of("5", item.entry("更換歌詞", "false")) ++ " " ++
        item.of("6", item.entry("從這句開始…", "false")) ++ " " ++
        item.of("7", item.entry("提前 0.1 秒", "false")) ++ " " ++
        item.of("8", item.entry("延後 0.1 秒", "false")) ++ " " ++
        item.of("9", item.entry("重設歌詞時間", "false")) ++ " " ++
        item.of("10", separator) ++ " " ++
        item.of("11", item.entry("移至下一個螢幕", "false")) ++ " " ++
        item.of("12", item.entry("重設位置", "true")) ++ " " ++
        item.of("13", item.entry("設定…", "true")) ++ " " ++
        item.of("14", separator) ++ " " ++
        item.of("15", item.entry("結束", "true")) ++ "])", try rig.menu("GetLayout", depth_all));
    // No children at depth 0, nor under an item.
    try testing.expectEqualStrings("1 (0 [{\"children-display\" <\"submenu\">}] [])", try rig.menu("GetLayout", &.{ .{ .int32 = 0 }, .{ .int32 = 0 }, .{ .empty_array = "s" } }));
    try testing.expectEqualStrings("1 (2 [" ++ item.entry("解除鎖定", "true") ++ "] [])", try rig.menu("GetLayout", &.{ .{ .int32 = 2 }, .{ .int32 = 1 }, .{ .empty_array = "s" } }));

    var named = rig.request("/MenuBar", dbusmenu, "GetGroupProperties", &.{});
    var out = named.writer();
    var ids = out.open(.array, "i");
    // Repeated and unknown ids add nothing to the reply.
    for ([_]i32{ 2, 2, 99, 3 }) |id| ids.int32(id);
    out.close(&ids);
    var names = out.open(.array, "s");
    names.string("label");
    out.close(&names);
    try testing.expectEqualStrings("[(2 [{\"label\" <\"解除鎖定\">}]) (3 [])]", try rig.send(&named));

    try testing.expectEqualStrings("<\"解除鎖定\">", try rig.menu("GetProperty", &.{ .{ .int32 = 2 }, .{ .string = "label" } }));
    const invalid = "org.freedesktop.DBus.Error.InvalidArgs";
    try testing.expectEqualStrings(invalid, try rig.menu("GetProperty", &.{ .{ .int32 = 2 }, .{ .string = "icon-name" } }));
    try testing.expectEqualStrings(invalid, try rig.menu("GetProperty", &.{ .{ .int32 = 16 }, .{ .string = "label" } }));
    try testing.expectEqualStrings(invalid, try rig.menu("GetLayout", &.{ .{ .int32 = -1 }, .{ .int32 = -1 }, .{ .empty_array = "s" } }));
    var strangers = rig.request("/MenuBar", dbusmenu, "GetGroupProperties", &.{});
    var list = strangers.writer();
    var none = list.open(.array, "i");
    none.int32(99);
    list.close(&none);
    var all = list.open(.array, "s");
    list.close(&all);
    try testing.expectEqualStrings(invalid, try rig.send(&strangers));
}

test "clicks become choices, and only clicks on items that are on" {
    var rig: Rig = undefined;
    try rig.init(true);
    defer rig.deinit();
    rig.item.update(.{ .language = .zh_tw, .locked = true }, "", "");

    try testing.expectEqualStrings("", try rig.event(2, "clicked"));
    try testing.expectEqual(Choice.unlock, rig.item.next().?);
    // Not a click, a separator, the menu itself and an item that is off.
    _ = try rig.event(2, "hovered");
    _ = try rig.event(3, "clicked");
    _ = try rig.event(0, "clicked");
    _ = try rig.event(4, "clicked");
    try testing.expectEqual(null, rig.item.next());
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.InvalidArgs", try rig.event(99, "clicked"));
    try testing.expectEqualStrings("false", try rig.menu("AboutToShow", &.{.{ .int32 = 0 }}));
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.InvalidArgs", try rig.menu("AboutToShow", &.{.{ .int32 = 99 }}));

    var group = rig.request("/MenuBar", dbusmenu, "AboutToShowGroup", &.{});
    var out = group.writer();
    var ids = out.open(.array, "i");
    for ([_]i32{ 0, 99 }) |id| ids.int32(id);
    out.close(&ids);
    try testing.expectEqualStrings("[] [99]", try rig.send(&group));
}

/// An `EventGroup` of clicks on `ids`.
fn clickGroup(rig: *Rig, ids: []const i32) ![]const u8 {
    var draft = rig.request("/MenuBar", dbusmenu, "EventGroup", &.{});
    var out = draft.writer();
    var events = out.open(.array, "(isvu)");
    for (ids) |id| {
        var one = events.open(.struct_, null);
        one.int32(id);
        one.string("clicked");
        one.variant(.{ .int32 = 0 });
        one.uint32(0);
        events.close(&one);
    }
    out.close(&events);
    return rig.send(&draft);
}

test "a group of events is taken in order, and unknown ids are named" {
    var rig: Rig = undefined;
    try rig.init(true);
    defer rig.deinit();
    rig.item.update(.{ .language = .zh_tw, .song = true }, "", "");
    try testing.expectEqualStrings("[99]", try clickGroup(&rig, &.{ 7, 99, 15 }));
    try testing.expectEqual(Choice.earlier, rig.item.next().?);
    try testing.expectEqual(Choice.quit, rig.item.next().?);
    try testing.expectEqual(null, rig.item.next());
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.InvalidArgs", try clickGroup(&rig, &.{ 98, 99 }));
    try testing.expectEqualStrings("[]", try clickGroup(&rig, &.{}));
}

test "only what changed is signalled" {
    var rig: Rig = undefined;
    try rig.init(true);
    defer rig.deinit();
    rig.item.update(.{ .language = .zh_tw }, "", "");
    try testing.expectEqualStrings("", try rig.heard());
    rig.item.update(.{ .language = .zh_tw, .locked = true }, "", "");
    try testing.expectEqualStrings("ItemsPropertiesUpdated [(2 [{\"label\" <\"解除鎖定\">} {\"enabled\" <true>}])] []\n", try rig.heard());
    rig.item.update(.{ .language = .zh_tw, .locked = true }, "", "");
    try testing.expectEqualStrings("", try rig.heard());
    rig.item.update(.{ .language = .zh_tw, .locked = true }, "Song", "Artist");
    try testing.expectEqualStrings("NewTitle \nNewToolTip \n", try rig.heard());
    rig.item.update(.{ .language = .zh_tw, .locked = true }, "Song", "Artist");
    try testing.expectEqualStrings("", try rig.heard());
}

test "another language relabels the items without a restart" {
    var rig: Rig = undefined;
    try rig.init(true);
    defer rig.deinit();
    rig.item.update(.{ .language = .en }, "", "");
    const relabelled = try rig.heard();
    for ([_][]const u8{ "Hide lyrics", "Lock", "Try other lyrics", "Quit" }) |label| {
        try testing.expect(std.mem.find(u8, relabelled, label) != null);
    }
    rig.item.update(.{ .language = .en }, "", "");
    try testing.expectEqualStrings("", try rig.heard());
}

test "a left click toggles the panel and a middle click does nothing" {
    var rig: Rig = undefined;
    try rig.init(true);
    defer rig.deinit();
    const where: []const bus.Arg = &.{ .{ .int32 = 1 }, .{ .int32 = 2 } };
    try testing.expectEqualStrings("", try rig.ask("/StatusNotifierItem", sni, "Activate", where));
    try testing.expectEqual(Choice.toggle, rig.item.next().?);
    try testing.expectEqualStrings("", try rig.ask("/StatusNotifierItem", sni, "SecondaryActivate", where));
    try testing.expectEqualStrings("", try rig.ask("/StatusNotifierItem", sni, "ContextMenu", where));
    try testing.expectEqualStrings("", try rig.ask("/StatusNotifierItem", sni, "Scroll", &.{ .{ .int32 = 1 }, .{ .string = "vertical" } }));
    try testing.expectEqual(null, rig.item.next());
}

test "the token of a click is kept for the window it opens, once" {
    var rig: Rig = undefined;
    try rig.init(true);
    defer rig.deinit();
    try testing.expectEqualStrings("", rig.item.takeToken());
    for ([_][:0]const u8{ "old", "new" }) |token| {
        try testing.expectEqualStrings("", try rig.ask("/StatusNotifierItem", sni, "ProvideXdgActivationToken", &.{.{ .string = token }}));
    }
    try testing.expectEqualStrings("new", rig.item.takeToken());
    try testing.expectEqualStrings("", rig.item.takeToken());
    // One too long to keep is as good as none, and is not mistaken for the one before.
    _ = try rig.ask("/StatusNotifierItem", sni, "ProvideXdgActivationToken", &.{.{ .string = "old" }});
    const long: [300:0]u8 = @splat('x');
    _ = try rig.ask("/StatusNotifierItem", sni, "ProvideXdgActivationToken", &.{.{ .string = &long }});
    try testing.expectEqualStrings("", rig.item.takeToken());
}

test "a wrong signature or an unknown method gets an error, and the tray goes on" {
    var rig: Rig = undefined;
    try rig.init(true);
    defer rig.deinit();
    const wrong: []const bus.Arg = &.{.{ .string = "x" }};
    const cases = [_]struct { [:0]const u8, [:0]const u8, [:0]const u8 }{
        .{ "/StatusNotifierItem", sni, "Activate" },
        .{ "/StatusNotifierItem", sni, "Scroll" },
        .{ "/MenuBar", dbusmenu, "GetLayout" },
        .{ "/MenuBar", dbusmenu, "GetGroupProperties" },
        .{ "/MenuBar", dbusmenu, "GetProperty" },
        .{ "/MenuBar", dbusmenu, "Event" },
        .{ "/MenuBar", dbusmenu, "EventGroup" },
        .{ "/MenuBar", dbusmenu, "AboutToShow" },
        .{ "/MenuBar", dbusmenu, "AboutToShowGroup" },
        .{ "/MenuBar", properties, "Get" },
    };
    for (cases) |case| try testing.expectEqualStrings("org.freedesktop.DBus.Error.InvalidArgs", try rig.ask(case[0], case[1], case[2], wrong));
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.InvalidArgs", try rig.ask("/StatusNotifierItem", properties, "GetAll", &.{.{ .int32 = 1 }}));
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.UnknownMethod", try rig.menu("Quit", &.{}));
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.UnknownMethod", try rig.ask("/StatusNotifierItem", sni, "Quit", &.{}));
    try testing.expectEqual(null, rig.item.next());
    try testing.expectEqualStrings("false", try rig.menu("AboutToShow", &.{.{ .int32 = 1 }}));
}
