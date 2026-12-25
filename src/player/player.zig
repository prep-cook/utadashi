//! Which player to follow, its track and its playback clock.
//!
//! The caller owns the poll loop: after each `Bus.dispatch` it calls `update`,
//! and it sleeps no longer than `timeoutMs`.

const std = @import("std");
const types = @import("types");
const bus = @import("bus");
const mpris = @import("mpris.zig");
const selection = @import("selection.zig");
const tracking = @import("tracker.zig");

const Ms = types.Ms;
pub const probe = @import("probe.zig").probe;

/// Players do not signal Position, so it is read this often while playing.
const poll_interval: Ms = 500;

const object_path = "/org/mpris/MediaPlayer2";
const player_interface = "org.mpris.MediaPlayer2.Player";
const properties_interface = "org.freedesktop.DBus.Properties";

const matches = [_][:0]const u8{
    "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0namespace='org.mpris.MediaPlayer2'",
    "type='signal',path='" ++ object_path ++ "',interface='" ++ properties_interface ++
        "',member='PropertiesChanged',arg0='" ++ player_interface ++ "'",
    "type='signal',path='" ++ object_path ++ "',interface='" ++ player_interface ++ "',member='Seeked'",
};

pub const Player = struct {
    gpa: std.mem.Allocator,
    connection: *bus.Bus,
    tracker: tracking.Tracker,
    /// Receives one JSON line per event when set.
    log: ?*std.Io.Writer = null,
    /// What went wrong in a callback, returned by the next `update`.
    failure: ?anyerror = null,
    /// Numbers the property reads, so that a reply tells which of them it answers.
    reads: u64 = 0,
    /// The specification limits bus names to 255 bytes.
    name_buffer: [256]u8 = undefined,

    pub fn init(gpa: std.mem.Allocator, connection: *bus.Bus) Player {
        return .{ .gpa = gpa, .connection = connection, .tracker = .{ .gpa = gpa } };
    }

    /// Starts watching. `self` must not move until `deinit`.
    pub fn start(self: *Player) !void {
        try self.connection.onSignal(self, onSignal);
        for (matches) |rule| self.connection.addMatch(rule);
        try self.connection.call(daemonMethod("ListNames", &.{}), self, "", onNames);
    }

    pub fn deinit(self: *Player) void {
        self.connection.cancel(self);
        self.tracker.deinit();
    }

    /// The followed track; its slices last until the next `dispatch` or `update`.
    pub fn track(self: *Player) ?types.Track {
        return if (self.tracker.followed()) |player| player.believed() else null;
    }

    /// The `mpris:artUrl` of the followed track, empty when the player tells none. It
    /// lasts as long as `track` does.
    pub fn cover(self: *Player) []const u8 {
        return if (self.tracker.followed()) |player| player.cover else "";
    }

    pub fn playing(self: *Player) bool {
        return if (self.tracker.followed()) |player| player.status == .playing else false;
    }

    /// Position of the followed track at `now`, from `bus.monotonicMs`.
    pub fn position(self: *Player, now: Ms) ?Ms {
        return if (self.tracker.timing()) |player| player.clock.position(now) else null;
    }

    /// Sends a due position poll, and reads again where a first read failed.
    pub fn update(self: *Player, now: Ms) !void {
        if (self.failure) |err| return err;
        for (self.tracker.players.items) |*player| {
            if (player.takeRetry(now)) try self.read(player);
        }
        const followed = self.tracker.followed() orelse return;
        const timing = self.tracker.timing().?;
        // A player newly counted has not been polled for a while, so it is read at once.
        if (followed.status == .playing and timing.poll == 0 and now - timing.polled_at >= poll_interval) {
            const args = [_]bus.Arg{ .{ .string = player_interface }, .{ .string = "Position" } };
            timing.poll = try self.ask(timing.name, "Get", &args, onPosition);
            timing.polled_at = now;
        }
    }

    /// Longest time to sleep before the next position poll or read that is tried again.
    pub fn timeoutMs(self: *Player, now: Ms) ?i32 {
        var due: ?Ms = null;
        for (self.tracker.players.items) |player| {
            if (player.retry_at) |at| due = @min(due orelse at, at);
        }
        if (self.tracker.followed()) |followed| {
            const timing = self.tracker.timing().?;
            if (followed.status == .playing and timing.poll == 0) {
                const at = timing.polled_at + poll_interval;
                due = @min(due orelse at, at);
            }
        }
        return @intCast(std.math.clamp((due orelse return null) - now, 0, std.math.maxInt(i32)));
    }

    /// A terminated copy of a bus name, valid until the next call of this.
    fn destination(self: *Player, name: []const u8) ![:0]const u8 {
        return std.fmt.bufPrintSentinel(&self.name_buffer, "{s}", .{name}, 0);
    }

    fn daemonMethod(member: [:0]const u8, args: []const bus.Arg) bus.Method {
        return .{ .destination = bus.daemon, .path = bus.daemon_path, .interface = bus.daemon, .member = member, .args = args };
    }

    fn onNames(context: *anyopaque, _: []const u8, reply: bus.Message) void {
        const self: *Player = @ptrCast(@alignCast(context));
        var args = reply.reader();
        var names = args.enter() orelse return;
        while (!names.done()) {
            const name = names.string() orelse continue;
            if (selection.isPlayer(name)) self.discover(name) catch |err| {
                self.failure = err;
            };
        }
    }

    /// Asks who owns `name`, for its signals, and reads its properties.
    fn discover(self: *Player, name: []const u8) !void {
        const player = try self.tracker.add(name);
        const terminated = try self.destination(name);
        try self.connection.call(daemonMethod("GetNameOwner", &.{.{ .string = terminated }}), self, name, onOwner);
        try self.read(player);
    }

    /// Asks for all properties of `player`. The position is one of them, so a poll
    /// still out is superseded.
    fn read(self: *Player, player: *tracking.Player) !void {
        player.asked = try self.ask(player.name, "GetAll", &.{.{ .string = player_interface }}, onProperties);
        player.poll = 0;
    }

    /// Calls `member` of the properties interface of `name`. Returns the number of
    /// this read, which `untag` finds again in the reply's tag.
    fn ask(self: *Player, name: []const u8, member: [:0]const u8, args: []const bus.Arg, reply: bus.ReplyFn) !u64 {
        self.reads += 1;
        var buffer: [280]u8 = undefined;
        // A bus name has no space.
        const tag = try std.fmt.bufPrint(&buffer, "{d} {s}", .{ self.reads, name });
        try self.connection.call(.{
            .destination = try self.destination(name),
            .path = object_path,
            .interface = properties_interface,
            .member = member,
            .args = args,
        }, self, tag, reply);
        return self.reads;
    }

    fn untag(tag: []const u8) struct { u64, []const u8 } {
        const number, const name = std.mem.cutScalar(u8, tag, ' ').?;
        // `ask` wrote it.
        return .{ std.fmt.parseInt(u64, number, 10) catch unreachable, name };
    }

    fn onOwner(context: *anyopaque, name: []const u8, reply: bus.Message) void {
        const self: *Player = @ptrCast(@alignCast(context));
        const player = self.tracker.find(name) orelse return;
        if (reply.isError()) return;
        var args = reply.reader();
        const owner = args.string() orelse return;
        self.tracker.setOwner(player, owner) catch |err| {
            self.failure = err;
        };
    }

    fn onProperties(context: *anyopaque, tag: []const u8, reply: bus.Message) void {
        const self: *Player = @ptrCast(@alignCast(context));
        const number, const name = untag(tag);
        const player = self.tracker.find(name) orelse return;
        // Overtaken by a newer read, or asked of a former owner of the name.
        if (number <= player.answered) return;
        player.answered = number;
        // A player that cannot answer keeps what was known of it.
        if (reply.isError()) return player.readFailed(bus.monotonicMs());
        player.readSucceeded();
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const now = bus.monotonicMs();
        self.apply(arena.allocator(), player, reply, now) catch |err| {
            self.failure = err;
        };
    }

    fn apply(self: *Player, arena: std.mem.Allocator, player: *tracking.Player, reply: bus.Message, now: Ms) !void {
        const snapshot = try mpris.snapshot(arena, reply);
        try self.tracker.apply(player, snapshot, now);
        try self.record("properties", player.name, snapshot.position, now);
    }

    fn onPosition(context: *anyopaque, tag: []const u8, reply: bus.Message) void {
        const self: *Player = @ptrCast(@alignCast(context));
        const number, const name = untag(tag);
        const player = self.tracker.find(name) orelse return;
        // Superseded by a seek or a whole read, or asked of a former owner.
        if (number != player.poll) return;
        player.poll = 0;
        if (reply.isError()) return;
        var args = reply.reader();
        var value = args.enter() orelse return;
        const report = mpris.position(value.int()) orelse return;
        const now = bus.monotonicMs();
        player.clock.sample(report, now);
        self.record("position", name, report, now) catch |err| {
            self.failure = err;
        };
    }

    fn onSignal(context: *anyopaque, signal: bus.Message) void {
        const self: *Player = @ptrCast(@alignCast(context));
        self.handle(signal) catch |err| {
            self.failure = err;
        };
    }

    fn handle(self: *Player, signal: bus.Message) !void {
        var args = signal.reader();
        const now = bus.monotonicMs();
        if (signal.isSignal(bus.daemon, "NameOwnerChanged")) {
            const name = args.string() orelse return;
            args.skip();
            const owner = args.string() orelse return;
            if (!selection.isPlayer(name)) return;
            // A new owner is another player: nothing known of the old one applies.
            try self.tracker.remove(name);
            if (owner.len == 0) return self.record("vanished", name, null, now);
            const player = try self.tracker.add(name);
            // Replies still under way are the former owner's.
            player.answered = self.reads;
            try self.tracker.setOwner(player, owner);
            try self.read(player);
            return self.record("appeared", name, null, now);
        }
        const sender = signal.sender() orelse return;
        if (signal.isSignal(player_interface, "Seeked")) {
            const report = mpris.position(args.int()) orelse return;
            self.tracker.seeked(sender, report, now);
            for (self.tracker.players.items) |*player| {
                if (!std.mem.eql(u8, player.owner, sender)) continue;
                // A whole read still out may answer with the old position: ask again.
                if (player.asked > player.answered) {
                    player.answered = player.asked;
                    try self.read(player);
                }
                try self.record("seeked", player.name, report, now);
            }
        } else if (signal.isSignal(properties_interface, "PropertiesChanged")) {
            const interface = args.string() orelse return;
            if (!std.mem.eql(u8, interface, player_interface)) return;
            // Status and speed take effect at once. Everything is then read again: one
            // consistent view, and invalidated properties included.
            const announced = mpris.announced(&args);
            for (self.tracker.players.items) |*player| {
                if (!std.mem.eql(u8, player.owner, sender)) continue;
                self.tracker.announce(player, announced, now);
                // A read still out may answer with what was so before this.
                player.answered = player.asked;
                try self.read(player);
            }
        }
    }

    fn record(self: *Player, event: []const u8, service: []const u8, report: ?Ms, now: Ms) !void {
        const out = self.log orelse return;
        const player = self.tracker.find(service);
        const followed = self.tracker.followed();
        try std.json.Stringify.value(.{
            .t = now,
            .event = event,
            .service = service,
            .status = if (player) |p| @as(?selection.Status, p.status) else null,
            .title = if (player) |p| p.track.title else "",
            .artist = if (player) |p| p.track.artist else "",
            .album = if (player) |p| p.track.album else "",
            .length = if (player) |p| p.track.duration else null,
            .host = if (player) |p| types.hostOf(p.track.url) else "",
            .song = if (player) |p| if (types.exactId(p.track.url)) |song| song.id else null else null,
            .position = report,
            .selected = if (followed) |f| @as(?[]const u8, f.name) else null,
            .estimate = self.position(now),
        }, .{}, out);
        try out.writeByte('\n');
    }
};

test {
    _ = @import("clock.zig");
    _ = selection;
    _ = @import("pair.zig");
    _ = tracking;
    _ = mpris;
    _ = probe;
}
