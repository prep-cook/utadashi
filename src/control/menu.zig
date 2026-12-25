//! The tray's menu, served as `com.canonical.dbusmenu`. The items are fixed; what
//! changes is a label or whether an item can be chosen.

const std = @import("std");
const bus = @import("bus");
const entries = @import("menu");
const properties = @import("properties.zig");
const Item = entries.Item;
const State = entries.State;
pub const Choice = entries.Choice;

pub const path = "/MenuBar";
const interface = "com.canonical.dbusmenu";
const invalid = "org.freedesktop.DBus.Error.InvalidArgs";
/// The id of the menu itself, above the items.
const root = 0;

/// Choices not yet taken. Bounded, since any program on the bus can send clicks.
pub const Queue = struct {
    items: [16]Choice = undefined,
    used: usize = 0,

    pub fn push(self: *Queue, choice: Choice) void {
        if (self.used == self.items.len) return std.log.warn("tray choice dropped", .{});
        self.items[self.used] = choice;
        self.used += 1;
    }

    /// The oldest choice not yet taken.
    pub fn pop(self: *Queue) ?Choice {
        if (self.used == 0) return null;
        const first = self.items[0];
        self.used -= 1;
        std.mem.copyForwards(Choice, self.items[0..self.used], self.items[1..][0..self.used]);
        return first;
    }
};

/// Whether `id` is the menu's or an item's.
fn known(id: i64) bool {
    return id == root or std.enums.fromInt(Item, id) != null;
}

/// Whether an `as` of property names asks for `name`. An empty one asks for all.
fn wants(names: bus.Reader, name: []const u8) bool {
    var scan = names;
    if (scan.done()) return true;
    while (scan.string()) |asked| {
        if (std.mem.eql(u8, asked, name)) return true;
    }
    return false;
}

/// Whether an `ai` of ids asks for `id`. An empty one asks for all.
fn asksFor(ids: bus.Reader, id: i32) bool {
    var scan = ids;
    if (scan.done()) return true;
    while (scan.int()) |asked| {
        if (asked == id) return true;
    }
    return false;
}

pub const Menu = struct {
    state: State,
    /// The properties of the menu as a whole.
    pub const Property = enum { Version, TextDirection, Status, IconThemePath };
    /// Of the layout, which never changes: items only change their properties.
    const revision = 1;

    pub fn value(_: *const Menu, property: Property, out: *bus.Writer) void {
        switch (property) {
            .Version => out.variant(.{ .uint32 = 3 }),
            .TextDirection => out.variant(.{ .string = "ltr" }),
            .Status => out.variant(.{ .string = "normal" }),
            .IconThemePath => {
                var variant = out.open(.variant, "as");
                var list = variant.open(.array, "s");
                variant.close(&list);
                out.close(&variant);
            },
        }
    }

    /// Mirrors `state`, telling the host which items changed.
    pub fn set(self: *Menu, connection: *bus.Bus, state: State) void {
        var changed: std.EnumSet(Item) = .empty;
        for (std.enums.values(Item)) |item| {
            const was = item.label(self.state) orelse continue;
            const now = item.label(state).?;
            if (!std.mem.eql(u8, was, now) or item.enabled(self.state) != item.enabled(state)) changed.insert(item);
        }
        self.state = state;
        if (changed.count() > 0) self.announce(connection, changed);
    }

    fn announce(self: *const Menu, connection: *bus.Bus, changed: std.EnumSet(Item)) void {
        var signal = connection.newSignal(path, interface, "ItemsPropertiesUpdated");
        var out = signal.writer();
        var updated = out.open(.array, "(ia{sv})");
        var items = changed.iterator();
        while (items.next()) |item| {
            var entry = updated.open(.struct_, null);
            entry.int32(@backingInt(item));
            var props = entry.open(.array, "{sv}");
            props.property("label", .{ .string = item.label(self.state).? });
            props.property("enabled", .{ .boolean = item.enabled(self.state) });
            entry.close(&props);
            updated.close(&entry);
        }
        out.close(&updated);
        var removed = out.open(.array, "(ias)");
        out.close(&removed);
        connection.post(&signal);
    }

    /// Answers a call to the menu, putting a chosen item in `queue`. False for a
    /// method it does not have.
    pub fn handle(self: *Menu, connection: *bus.Bus, call: bus.Message, queue: *Queue) bool {
        if (call.isMethodCall(interface, "GetLayout")) {
            self.getLayout(connection, call);
        } else if (call.isMethodCall(interface, "GetGroupProperties")) {
            self.getGroupProperties(connection, call);
        } else if (call.isMethodCall(interface, "GetProperty")) {
            self.getProperty(connection, call);
        } else if (call.isMethodCall(interface, "Event")) {
            self.event(connection, call, queue);
        } else if (call.isMethodCall(interface, "EventGroup")) {
            self.eventGroup(connection, call, queue);
        } else if (call.isMethodCall(interface, "AboutToShow")) {
            aboutToShow(connection, call);
        } else if (call.isMethodCall(interface, "AboutToShowGroup")) {
            aboutToShowGroup(connection, call);
        } else return properties.serve(connection, call, interface, self);
        return true;
    }

    fn getLayout(self: *const Menu, connection: *bus.Bus, call: bus.Message) void {
        var args = connection.arguments(call, "iias") orelse return;
        const parent = args.int().?;
        const depth = args.int().?;
        const names = args.enter().?;
        if (!known(parent)) return connection.refuse(call, invalid, "no such item");
        var reply = connection.replyTo(call);
        var out = reply.writer();
        out.uint32(revision);
        var node = out.open(.struct_, null);
        node.int32(@intCast(parent));
        self.writeProperties(&node, @intCast(parent), names);
        var children = node.open(.array, "v");
        if (parent == root and depth != 0) {
            for (std.enums.values(Item)) |item| {
                var variant = children.open(.variant, "(ia{sv}av)");
                var child = variant.open(.struct_, null);
                child.int32(@backingInt(item));
                self.writeProperties(&child, @backingInt(item), names);
                var none = child.open(.array, "v");
                child.close(&none);
                variant.close(&child);
                children.close(&variant);
            }
        }
        node.close(&children);
        out.close(&node);
        connection.post(&reply);
    }

    /// Appends the `a{sv}` of the known `id`, only what `names` asks for.
    fn writeProperties(self: *const Menu, out: *bus.Writer, id: i32, names: bus.Reader) void {
        var props = out.open(.array, "{sv}");
        for ([_][:0]const u8{ "type", "label", "enabled", "children-display" }) |name| {
            if (!wants(names, name)) continue;
            if (self.lookup(id, name)) |found| props.property(name, found);
        }
        out.close(&props);
    }

    fn lookup(self: *const Menu, id: i32, name: []const u8) ?bus.Value {
        if (id == root) return if (std.mem.eql(u8, name, "children-display")) .{ .string = "submenu" } else null;
        const item = std.enums.fromInt(Item, id) orelse return null;
        const label = item.label(self.state) orelse
            return if (std.mem.eql(u8, name, "type")) .{ .string = "separator" } else null;
        if (std.mem.eql(u8, name, "label")) return .{ .string = label };
        if (std.mem.eql(u8, name, "enabled")) return .{ .boolean = item.enabled(self.state) };
        return null;
    }

    fn getGroupProperties(self: *const Menu, connection: *bus.Bus, call: bus.Message) void {
        var args = connection.arguments(call, "aias") orelse return;
        const ids = args.enter().?;
        const names = args.enter().?;
        // By the menu's own ids, so that a long or repeating list makes no long reply.
        var found: [std.enums.values(Item).len + 1]i32 = undefined;
        var count: usize = 0;
        for (0..found.len) |id| {
            if (!asksFor(ids, @intCast(id))) continue;
            found[count] = @intCast(id);
            count += 1;
        }
        if (count == 0) return connection.refuse(call, invalid, "no such item");
        var reply = connection.replyTo(call);
        var out = reply.writer();
        var all = out.open(.array, "(ia{sv})");
        for (found[0..count]) |id| {
            var entry = all.open(.struct_, null);
            entry.int32(id);
            self.writeProperties(&entry, id, names);
            all.close(&entry);
        }
        out.close(&all);
        connection.post(&reply);
    }

    fn getProperty(self: *const Menu, connection: *bus.Bus, call: bus.Message) void {
        var args = connection.arguments(call, "is") orelse return;
        const id = args.int().?;
        const name = args.string().?;
        const found = (if (known(id)) self.lookup(@intCast(id), name) else null) orelse
            return connection.refuse(call, invalid, "no such property");
        var reply = connection.replyTo(call);
        var out = reply.writer();
        out.variant(found);
        connection.post(&reply);
    }

    /// Takes one event on a known item. Only a click does anything.
    fn take(self: *const Menu, id: i64, event_id: []const u8, queue: *Queue) void {
        if (!std.mem.eql(u8, event_id, "clicked")) return;
        const item = std.enums.fromInt(Item, id) orelse return;
        if (item.choice(self.state)) |choice| queue.push(choice);
    }

    fn event(self: *const Menu, connection: *bus.Bus, call: bus.Message, queue: *Queue) void {
        var args = connection.arguments(call, "isvu") orelse return;
        const id = args.int().?;
        if (!known(id)) return connection.refuse(call, invalid, "no such item");
        self.take(id, args.string().?, queue);
        var reply = connection.replyTo(call);
        connection.post(&reply);
    }

    fn eventGroup(self: *const Menu, connection: *bus.Bus, call: bus.Message, queue: *Queue) void {
        var args = connection.arguments(call, "a(isvu)") orelse return;
        const events = args.enter().?;
        var scan = events;
        var found: usize = 0;
        var unknown: usize = 0;
        while (scan.enter()) |one| {
            var fields = one;
            const id = fields.int().?;
            if (!known(id)) {
                unknown += 1;
                continue;
            }
            found += 1;
            self.take(id, fields.string().?, queue);
        }
        if (found == 0 and unknown > 0) return connection.refuse(call, invalid, "no such item");
        var reply = connection.replyTo(call);
        var out = reply.writer();
        var errors = out.open(.array, "i");
        scan = events;
        while (scan.enter()) |one| {
            var fields = one;
            const id = fields.int().?;
            if (!known(id)) errors.int32(@intCast(id));
        }
        out.close(&errors);
        connection.post(&reply);
    }

    fn aboutToShow(connection: *bus.Bus, call: bus.Message) void {
        var args = connection.arguments(call, "i") orelse return;
        if (!known(args.int().?)) return connection.refuse(call, invalid, "no such item");
        var reply = connection.replyTo(call);
        var out = reply.writer();
        // The layout the host has is current: changes are signalled as they happen.
        out.boolean(false);
        connection.post(&reply);
    }

    fn aboutToShowGroup(connection: *bus.Bus, call: bus.Message) void {
        var args = connection.arguments(call, "ai") orelse return;
        const ids = args.enter().?;
        var reply = connection.replyTo(call);
        var out = reply.writer();
        var updates = out.open(.array, "i");
        out.close(&updates);
        var errors = out.open(.array, "i");
        var scan = ids;
        while (scan.int()) |id| {
            if (!known(id)) errors.int32(@intCast(id));
        }
        out.close(&errors);
        connection.post(&reply);
    }
};

const testing = std.testing;

test "the queue keeps the order and drops what does not fit" {
    var queue: Queue = .{};
    queue.push(.toggle);
    for (0..20) |_| queue.push(.later);
    try testing.expectEqual(Choice.toggle, queue.pop().?);
    for (0..15) |_| try testing.expectEqual(Choice.later, queue.pop().?);
    try testing.expectEqual(null, queue.pop());
}
