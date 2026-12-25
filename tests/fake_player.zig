//! A scripted MPRIS player on a bus of the caller's choosing.
//!
//!     fake-player NAME [--address ADDRESS] [SCRIPT]
//!
//! NAME is `chrome` (Chrome's own service, which tells no URL), `plasma`
//! (plasma-browser-integration) or the last part of any other bus name. The bus is
//! ADDRESS or DBUS_SESSION_BUS_ADDRESS. The script comes from SCRIPT or stdin, one
//! command per line, and after its end the player stays until `quit`:
//!
//!     track TITLE|ARTIST|ALBUM|LENGTH_MS|URL|COVER   trailing fields may be left out
//!     play, pause, stop
//!     seek MS
//!     rate X
//!     hold       report this position from now on, while the song runs on
//!     carry      later tracks keep counting the position, as over a session
//!     wait MS
//!     stall METHOD        keep back the reply to the next `Get` or `GetAll`, then print `held`
//!     release             send the reply kept back
//!     fail N              answer the next N `GetAll` with an error
//!     leave               give the name up and stay on the bus
//!     quit
//!
//! Each command done is answered with `t=MONOTONIC_MS pos=POSITION_MS COMMAND`.

const std = @import("std");
const c = @import("c");
const monotonicMs = @import("bus").monotonicMs;

const prefix = "org.mpris.MediaPlayer2.";
const object_path = "/org/mpris/MediaPlayer2";
const player_interface = "org.mpris.MediaPlayer2.Player";
const properties_interface = "org.freedesktop.DBus.Properties";
const do_not_queue = 4;
const primary_owner = 1;
const released = 1;

const Status = enum { Playing, Paused, Stopped };

const Method = enum { Get, GetAll };

const Track = struct {
    number: u32 = 0,
    title: [:0]const u8 = "",
    artist: [:0]const u8 = "",
    album: [:0]const u8 = "",
    length: ?i64 = null,
    url: [:0]const u8 = "",
    cover: [:0]const u8 = "",
};

const Fake = struct {
    /// Holds the strings of the script; a session of them is small.
    arena: std.mem.Allocator,
    connection: *c.DBusConnection,
    chrome: bool,
    status: Status = .Stopped,
    track: Track = .{},
    /// Position in milliseconds at monotonic time `at`.
    base: i64 = 0,
    at: i64 = 0,
    rate: f64 = 1,
    held: ?i64 = null,
    carry: bool = false,
    wait_until: i64 = 0,
    done: bool = false,
    name: [:0]const u8,
    /// The method whose next reply is kept back.
    stall: ?Method = null,
    /// How many more `GetAll` are answered with an error.
    failing: u32 = 0,
    stalled: ?*c.DBusMessage = null,
    /// `held` is still to be printed.
    announce: bool = false,

    fn position(self: *const Fake, now: i64) i64 {
        if (self.status != .Playing) return self.base;
        const elapsed: f64 = @floatFromInt(now - self.at);
        return self.base + @as(i64, @intFromFloat(elapsed * self.rate));
    }

    fn rebase(self: *Fake, now: i64) void {
        self.base = self.position(now);
        self.at = now;
    }

    fn run(self: *Fake, line: []const u8) !void {
        const word, const rest = std.mem.cutScalar(u8, line, ' ') orelse .{ line, "" };
        const Command = enum { track, play, pause, stop, seek, rate, hold, carry, wait, stall, release, fail, leave, quit };
        const command = std.meta.stringToEnum(Command, word) orelse return error.UnknownCommand;
        const now = monotonicMs();
        self.rebase(now);
        switch (command) {
            .track => {
                try self.setTrack(rest);
                if (!self.carry) self.base = 0;
                self.held = null;
                try self.changed("Metadata");
            },
            .play, .pause, .stop => {
                self.status = switch (command) {
                    .play => .Playing,
                    .pause => .Paused,
                    else => .Stopped,
                };
                try self.changed("PlaybackStatus");
            },
            .seek => {
                self.base = try std.fmt.parseInt(i64, rest, 10);
                self.held = null;
                try self.seeked();
            },
            .rate => {
                self.rate = try std.fmt.parseFloat(f64, rest);
                try self.changed("Rate");
            },
            .hold => self.held = self.base,
            .carry => self.carry = true,
            .wait => self.wait_until = now + try std.fmt.parseInt(i64, rest, 10),
            .stall => self.stall = std.meta.stringToEnum(Method, rest) orelse return error.UnknownMethod,
            .fail => self.failing = try std.fmt.parseInt(u32, rest, 10),
            .release => {
                const reply = self.stalled orelse return error.NothingHeld;
                self.stalled = null;
                defer c.dbus_message_unref(reply);
                if (c.dbus_connection_send(self.connection, reply, null) == 0) return error.OutOfMemory;
            },
            .leave => if (c.dbus_bus_release_name(self.connection, self.name.ptr, null) != released) return error.NameNotHeld,
            .quit => self.done = true,
        }
        c.dbus_connection_flush(self.connection);
    }

    fn setTrack(self: *Fake, fields: []const u8) !void {
        var parts = std.mem.splitScalar(u8, fields, '|');
        var track: Track = .{ .number = self.track.number + 1 };
        track.title = try self.arena.dupeSentinel(u8, parts.first(), 0);
        track.artist = try self.arena.dupeSentinel(u8, parts.next() orelse "", 0);
        track.album = try self.arena.dupeSentinel(u8, parts.next() orelse "", 0);
        const length = parts.next() orelse "";
        if (length.len > 0) track.length = try std.fmt.parseInt(i64, length, 10);
        const url = parts.next() orelse "";
        if (!self.chrome) track.url = try self.arena.dupeSentinel(u8, url, 0);
        track.cover = try self.arena.dupeSentinel(u8, parts.next() orelse "", 0);
        self.track = track;
    }

    fn answer(self: *Fake, call: *c.DBusMessage) !void {
        const is_get = c.dbus_message_is_method_call(call, properties_interface, "Get") != 0;
        const is_get_all = c.dbus_message_is_method_call(call, properties_interface, "GetAll") != 0;
        var args: c.DBusMessageIter = undefined;
        _ = c.dbus_message_iter_init(call, &args);
        const interface = readString(&args);
        const name = if (is_get) readString(&args) else "";
        const ours = std.mem.eql(u8, interface, player_interface);

        if (is_get_all and self.failing > 0) {
            self.failing -= 1;
            const refusal = c.dbus_message_new_error(call, "org.freedesktop.DBus.Error.Failed", "not ready") orelse
                return error.OutOfMemory;
            defer c.dbus_message_unref(refusal);
            if (c.dbus_connection_send(self.connection, refusal, null) == 0) return error.OutOfMemory;
            return;
        }

        const known = is_get_all or (is_get and ours and std.mem.eql(u8, name, "Position"));
        const reply = (if (known)
            c.dbus_message_new_method_return(call)
        else
            c.dbus_message_new_error(call, "org.freedesktop.DBus.Error.UnknownMethod", "not offered")) orelse
            return error.OutOfMemory;
        var keep = false;
        defer if (!keep) c.dbus_message_unref(reply);
        if (known) {
            var out: c.DBusMessageIter = undefined;
            c.dbus_message_iter_init_append(reply, &out);
            if (is_get) {
                self.variant(&out, "Position");
            } else {
                var dict = open(&out, c.DBUS_TYPE_ARRAY, "{sv}");
                if (ours) {
                    for ([_][:0]const u8{ "PlaybackStatus", "Position", "Rate", "Metadata" }) |property| {
                        self.entry(&dict, property);
                    }
                }
                close(&out, &dict);
            }
        }
        const method: Method = if (is_get) .Get else .GetAll;
        if (known and self.stall == method) {
            self.stall = null;
            self.stalled = reply;
            self.announce = true;
            keep = true;
            return;
        }
        if (c.dbus_connection_send(self.connection, reply, null) == 0) return error.OutOfMemory;
    }

    fn changed(self: *Fake, property: [:0]const u8) !void {
        const signal = c.dbus_message_new_signal(object_path, properties_interface, "PropertiesChanged") orelse
            return error.OutOfMemory;
        defer c.dbus_message_unref(signal);
        var out: c.DBusMessageIter = undefined;
        c.dbus_message_iter_init_append(signal, &out);
        appendString(&out, c.DBUS_TYPE_STRING, player_interface);
        var dict = open(&out, c.DBUS_TYPE_ARRAY, "{sv}");
        self.entry(&dict, property);
        close(&out, &dict);
        var invalidated = open(&out, c.DBUS_TYPE_ARRAY, "s");
        close(&out, &invalidated);
        if (c.dbus_connection_send(self.connection, signal, null) == 0) return error.OutOfMemory;
    }

    fn seeked(self: *Fake) !void {
        const signal = c.dbus_message_new_signal(object_path, player_interface, "Seeked") orelse
            return error.OutOfMemory;
        defer c.dbus_message_unref(signal);
        var out: c.DBusMessageIter = undefined;
        c.dbus_message_iter_init_append(signal, &out);
        appendInt(&out, self.base * 1000);
        if (c.dbus_connection_send(self.connection, signal, null) == 0) return error.OutOfMemory;
    }

    fn entry(self: *Fake, dict: *c.DBusMessageIter, property: [:0]const u8) void {
        var pair = open(dict, c.DBUS_TYPE_DICT_ENTRY, null);
        appendString(&pair, c.DBUS_TYPE_STRING, property);
        self.variant(&pair, property);
        close(dict, &pair);
    }

    /// Appends the value of one of the four properties this player has.
    fn variant(self: *Fake, out: *c.DBusMessageIter, property: []const u8) void {
        if (std.mem.eql(u8, property, "PlaybackStatus")) {
            variantString(out, c.DBUS_TYPE_STRING, "s", @tagName(self.status));
        } else if (std.mem.eql(u8, property, "Position")) {
            var value = open(out, c.DBUS_TYPE_VARIANT, "x");
            appendInt(&value, (self.held orelse self.position(monotonicMs())) * 1000);
            close(out, &value);
        } else if (std.mem.eql(u8, property, "Rate")) {
            var value = open(out, c.DBUS_TYPE_VARIANT, "d");
            _ = c.dbus_message_iter_append_basic(&value, c.DBUS_TYPE_DOUBLE, &self.rate);
            close(out, &value);
        } else {
            var value = open(out, c.DBUS_TYPE_VARIANT, "a{sv}");
            var dict = open(&value, c.DBUS_TYPE_ARRAY, "{sv}");
            self.metadata(&dict);
            close(&value, &dict);
            close(out, &value);
        }
    }

    fn metadata(self: *Fake, dict: *c.DBusMessageIter) void {
        const track = self.track;
        if (track.number == 0) return;
        var buffer: [64]u8 = undefined;
        const id = std.fmt.bufPrintSentinel(&buffer, "/org/utadashi/track/{d}", .{track.number}, 0) catch unreachable;
        metadataString(dict, "mpris:trackid", c.DBUS_TYPE_OBJECT_PATH, "o", id);
        metadataString(dict, "xesam:title", c.DBUS_TYPE_STRING, "s", track.title);
        if (track.album.len > 0) metadataString(dict, "xesam:album", c.DBUS_TYPE_STRING, "s", track.album);
        if (track.url.len > 0) metadataString(dict, "xesam:url", c.DBUS_TYPE_STRING, "s", track.url);
        if (track.cover.len > 0) metadataString(dict, "mpris:artUrl", c.DBUS_TYPE_STRING, "s", track.cover);
        if (track.length) |length| {
            var pair = open(dict, c.DBUS_TYPE_DICT_ENTRY, null);
            appendString(&pair, c.DBUS_TYPE_STRING, "mpris:length");
            var value = open(&pair, c.DBUS_TYPE_VARIANT, "x");
            appendInt(&value, length * 1000);
            close(&pair, &value);
            close(dict, &pair);
        }
        if (track.artist.len > 0) {
            var pair = open(dict, c.DBUS_TYPE_DICT_ENTRY, null);
            appendString(&pair, c.DBUS_TYPE_STRING, "xesam:artist");
            var value = open(&pair, c.DBUS_TYPE_VARIANT, "as");
            var list = open(&value, c.DBUS_TYPE_ARRAY, "s");
            appendString(&list, c.DBUS_TYPE_STRING, track.artist);
            close(&value, &list);
            close(&pair, &value);
            close(dict, &pair);
        }
    }
};

// The appends fail only when memory runs out, which ends a test helper anyway.

fn open(parent: *c.DBusMessageIter, kind: c_int, signature: ?[*:0]const u8) c.DBusMessageIter {
    var child: c.DBusMessageIter = undefined;
    std.debug.assert(c.dbus_message_iter_open_container(parent, kind, signature, &child) != 0);
    return child;
}

fn close(parent: *c.DBusMessageIter, child: *c.DBusMessageIter) void {
    std.debug.assert(c.dbus_message_iter_close_container(parent, child) != 0);
}

fn appendString(out: *c.DBusMessageIter, kind: c_int, text: [:0]const u8) void {
    const pointer: [*:0]const u8 = text.ptr;
    std.debug.assert(c.dbus_message_iter_append_basic(out, kind, @ptrCast(&pointer)) != 0);
}

fn appendInt(out: *c.DBusMessageIter, value: i64) void {
    std.debug.assert(c.dbus_message_iter_append_basic(out, c.DBUS_TYPE_INT64, &value) != 0);
}

fn variantString(out: *c.DBusMessageIter, kind: c_int, signature: [*:0]const u8, text: [:0]const u8) void {
    var value = open(out, c.DBUS_TYPE_VARIANT, signature);
    appendString(&value, kind, text);
    close(out, &value);
}

fn metadataString(dict: *c.DBusMessageIter, key: [:0]const u8, kind: c_int, signature: [*:0]const u8, text: [:0]const u8) void {
    var pair = open(dict, c.DBUS_TYPE_DICT_ENTRY, null);
    appendString(&pair, c.DBUS_TYPE_STRING, key);
    variantString(&pair, kind, signature, text);
    close(dict, &pair);
}

fn readString(args: *c.DBusMessageIter) []const u8 {
    if (c.dbus_message_iter_get_arg_type(args) != c.DBUS_TYPE_STRING) return "";
    var pointer: [*:0]const u8 = undefined;
    c.dbus_message_iter_get_basic(args, @ptrCast(&pointer));
    _ = c.dbus_message_iter_next(args);
    return std.mem.span(pointer);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var name: ?[]const u8 = null;
    // Never left to libdbus, which would start a bus of its own when there is none.
    var address: ?[]const u8 = init.environ_map.get("DBUS_SESSION_BUS_ADDRESS");
    var script: std.Io.File = .stdin();
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--address") and i + 1 < args.len) {
            i += 1;
            address = args[i];
        } else if (name == null) {
            name = args[i];
        } else {
            script = try std.Io.Dir.cwd().openFile(init.io, args[i], .{});
        }
    }
    const short = name orelse return error.NoName;
    const bus_address = try arena.dupeSentinel(u8, address orelse return error.NoBusAddress, 0);

    const connection = c.dbus_connection_open_private(bus_address.ptr, null) orelse return error.ConnectFailed;
    c.dbus_connection_set_exit_on_disconnect(connection, 0);
    if (c.dbus_bus_register(connection, null) == 0) return error.ConnectFailed;

    const chrome = std.mem.eql(u8, short, "chrome");
    const full = if (chrome)
        try std.fmt.allocPrintSentinel(arena, prefix ++ "chromium.instance{d}", .{std.c.getpid()}, 0)
    else if (std.mem.eql(u8, short, "plasma"))
        prefix ++ "plasma-browser-integration"
    else
        try std.fmt.allocPrintSentinel(arena, prefix ++ "{s}", .{short}, 0);
    if (c.dbus_bus_request_name(connection, full.ptr, do_not_queue, null) != primary_owner) return error.NameTaken;

    var fake: Fake = .{ .arena = arena, .connection = connection, .chrome = chrome, .name = full, .at = monotonicMs() };
    try serve(init.io, &fake, script.handle);
}

/// Runs script lines as they arrive and answers the bus, until `quit` or the bus goes.
fn serve(io: std.Io, fake: *Fake, script: std.posix.fd_t) !void {
    var fd: c_int = undefined;
    if (c.dbus_connection_get_unix_fd(fake.connection, &fd) == 0) return error.ConnectFailed;
    var buffer: [4096]u8 = undefined;
    var filled: usize = 0;
    var ended = false;
    while (!fake.done) {
        const now = monotonicMs();
        const waiting = now < fake.wait_until;
        if (!waiting) {
            const newline = std.mem.findScalar(u8, buffer[0..filled], '\n');
            // The last line of a file may lack its newline.
            const end = newline orelse if (ended) filled else null;
            if (end != null and filled > 0) {
                const line = std.mem.trim(u8, buffer[0..end.?], " \r\t");
                if (line.len > 0 and line[0] != '#') {
                    try fake.run(line);
                    var out: [4200]u8 = undefined;
                    const t = monotonicMs();
                    try std.Io.File.stdout().writeStreamingAll(io, try std.fmt.bufPrint(
                        &out,
                        "t={d} pos={d} {s}\n",
                        .{ t, fake.position(t), line },
                    ));
                }
                const used = @min(end.? + 1, filled);
                @memmove(buffer[0 .. filled - used], buffer[used..filled]);
                filled -= used;
                continue;
            }
        }

        if (c.dbus_connection_read_write(fake.connection, 0) == 0) return;
        while (c.dbus_connection_pop_message(fake.connection)) |message| {
            defer c.dbus_message_unref(message);
            if (c.dbus_message_get_type(message) == c.DBUS_MESSAGE_TYPE_METHOD_CALL) try fake.answer(message);
        }
        c.dbus_connection_flush(fake.connection);
        if (fake.announce) {
            fake.announce = false;
            try std.Io.File.stdout().writeStreamingAll(io, "held\n");
        }

        var fds = [_]std.posix.pollfd{
            .{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 },
            .{ .fd = if (ended or waiting) -1 else script, .events = std.posix.POLL.IN, .revents = 0 },
        };
        _ = try std.posix.poll(&fds, if (waiting) @intCast(fake.wait_until - now) else -1);
        if (fds[1].revents != 0) {
            if (filled == buffer.len) return error.LineTooLong;
            const count = try std.posix.read(script, buffer[filled..]);
            filled += count;
            ended = count == 0;
        }
    }
}
