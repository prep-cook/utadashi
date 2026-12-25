//! The tray icon, a StatusNotifierItem that KDE's StatusNotifierWatcher hands to the
//! panel. Without a watcher it waits for one and says nothing.

const std = @import("std");
const bus = @import("bus");
const text = @import("text");
const entries = @import("menu");
const menu = @import("menu.zig");
const properties = @import("properties.zig");
const bus_name = @import("control.zig").bus_name;

pub const Choice = menu.Choice;

pub const path = "/StatusNotifierItem";
const interface = "org.kde.StatusNotifierItem";
const watcher = "org.kde.StatusNotifierWatcher";
const watcher_rule = "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus'," ++
    "member='NameOwnerChanged',arg0='" ++ watcher ++ "'";

const program = "utadashi";
const icon = "utadashi-symbolic";
/// Bytes of the song and artist, a longer line being cut.
const song_max = 256;
const ellipsis = "…";
/// Bytes of an activation token; KWin's is a UUID.
const token_max = 256;
/// How long after each refusal the registration is tried again: a watcher may take its
/// name before it serves its object. After the last of these it is given up on.
const default_retry_ms = [_]i64{ 500, 2000, 8000 };

/// The icon theme directory of the prefix the program is in, so that a build that is
/// not installed finds its icons too. The caller owns it.
pub fn iconThemePath(gpa: std.mem.Allocator, io: std.Io) ![:0]u8 {
    const directory = try std.process.executableDirPathAlloc(io, gpa);
    defer gpa.free(directory);
    const prefix = std.fs.path.dirname(directory) orelse "";
    return std.fmt.allocPrintSentinel(gpa, "{s}/share/icons", .{prefix}, 0);
}

/// Writes `title · artist` into `buffer`, cut between characters where it is too long.
/// Text that is not UTF-8 is left out, which D-Bus would refuse.
fn songLine(buffer: *[song_max]u8, title: []const u8, artist: []const u8) []const u8 {
    var out: std.Io.Writer = .fixed(buffer);
    var cut = false;
    for ([_][]const u8{ title, artist }) |part| {
        const clean = std.mem.sliceTo(part, 0);
        if (clean.len == 0 or !std.unicode.utf8ValidateSlice(clean)) continue;
        if (out.end > 0) {
            const dot = " · ";
            if (dot.len > out.unusedCapacityLen()) {
                cut = true;
                break;
            }
            // Cannot fail: it fits.
            out.writeAll(dot) catch unreachable;
        }
        const fits = @min(clean.len, out.unusedCapacityLen());
        // Cannot fail: no more than fits.
        out.writeAll(clean[0..fits]) catch unreachable;
        if (fits < clean.len) {
            cut = true;
            break;
        }
    }
    if (!cut) return out.buffered();
    var end = @min(out.end, song_max - ellipsis.len);
    // Back to the first byte of the character the cut would split.
    while (end > 0 and end < out.end and buffer[end] & 0xc0 == 0x80) end -= 1;
    @memcpy(buffer[end..][0..ellipsis.len], ellipsis);
    return buffer[0 .. end + ellipsis.len];
}

/// The host may read the tooltip's text as markup, which a song's name must not be.
/// Qt only does where it sees a tag or `&lt;`, so text without `<` is left as it is.
fn plain(buffer: *[song_max * 5]u8, line: []const u8) []const u8 {
    if (std.mem.findScalar(u8, line, '<') == null) return line;
    var out: std.Io.Writer = .fixed(buffer);
    for (line) |byte| {
        // Cannot fail: no byte takes more than the five the buffer has for each.
        switch (byte) {
            '&' => out.writeAll("&amp;") catch unreachable,
            '<' => out.writeAll("&lt;") catch unreachable,
            '>' => out.writeAll("&gt;") catch unreachable,
            else => out.writeByte(byte) catch unreachable,
        }
    }
    return out.buffered();
}

pub const Tray = struct {
    /// Null until `start`.
    connection: ?*bus.Bus = null,
    menu: menu.Menu,
    /// The icon theme directory installed with the program; empty when unknown.
    icons: [:0]const u8,
    /// The song and artist playing, empty without one.
    song: [song_max]u8 = undefined,
    song_len: usize = 0,
    queue: menu.Queue = .{},
    /// What the host gave last to let a window take the focus.
    token: [token_max]u8 = undefined,
    token_len: usize = 0,
    retry_ms: []const i64 = &default_retry_ms,
    /// Refusals of the watcher that has the name now.
    refusals: usize = 0,

    /// `icons` must outlive the tray.
    pub fn init(language: text.Language, icons: [:0]const u8) Tray {
        return .{
            .menu = .{ .state = .{ .language = language } },
            .icons = if (std.unicode.utf8ValidateSlice(icons)) icons else "",
        };
    }

    /// Serves the item and its menu and registers with the watcher, now and whenever
    /// one appears. `self` must not move until `stop`.
    pub fn start(self: *Tray, connection: *bus.Bus) !void {
        self.connection = connection;
        try connection.serve(path, self, onItem);
        try connection.serve(menu.path, self, onMenu);
        try connection.onSignal(self, onSignal);
        // Before the registration, so that no watcher can appear unseen between them.
        connection.addMatch(watcher_rule);
        try self.register();
    }

    pub fn stop(self: *Tray) void {
        if (self.connection) |connection| connection.cancel(self);
        self.connection = null;
    }

    /// The oldest choice not yet taken.
    pub fn next(self: *Tray) ?Choice {
        return self.queue.pop();
    }

    /// The token for a window opened by the choice just taken, empty when the host gave
    /// none. Each is good for one window. Borrowed until the bus is served again.
    pub fn takeToken(self: *Tray) []const u8 {
        defer self.token_len = 0;
        return self.token[0..self.token_len];
    }

    /// Shows `state` and the song playing, signalling only what changed. Empty strings
    /// for no song.
    pub fn update(self: *Tray, state: entries.State, title: []const u8, artist: []const u8) void {
        const connection = self.connection orelse return;
        self.menu.set(connection, state);
        var buffer: [song_max]u8 = undefined;
        const line = songLine(&buffer, title, artist);
        if (std.mem.eql(u8, line, self.song[0..self.song_len])) return;
        @memcpy(self.song[0..line.len], line);
        self.song_len = line.len;
        for ([_][:0]const u8{ "NewTitle", "NewToolTip" }) |member| {
            var signal = connection.newSignal(path, interface, member);
            connection.post(&signal);
        }
    }

    fn register(self: *Tray) !void {
        try self.connection.?.call(.{
            .destination = watcher,
            .path = "/StatusNotifierWatcher",
            .interface = watcher,
            .member = "RegisterStatusNotifierItem",
            .args = &.{.{ .string = bus_name }},
        }, self, "", onRegistered);
    }

    fn onRegistered(context: *anyopaque, _: []const u8, reply: bus.Message) void {
        const self: *Tray = @ptrCast(@alignCast(context));
        // A desktop without a tray has no watcher, which is not worth a word.
        if (!reply.isError() or reply.isNamedError("org.freedesktop.DBus.Error.ServiceUnknown")) return;
        if (self.refusals == self.retry_ms.len) return std.log.warn("tray icon not registered", .{});
        self.connection.?.after(self.retry_ms[self.refusals], self, onRetry) catch |err|
            return std.log.warn("tray icon not registered: {t}", .{err});
        self.refusals += 1;
    }

    fn onRetry(context: *anyopaque) void {
        const self: *Tray = @ptrCast(@alignCast(context));
        self.register() catch |err| std.log.warn("tray icon not registered: {t}", .{err});
    }

    fn onSignal(context: *anyopaque, signal: bus.Message) void {
        const self: *Tray = @ptrCast(@alignCast(context));
        if (!signal.isSignal(bus.daemon, "NameOwnerChanged") or !signal.hasSignature("sss")) return;
        // Another program can send a signal of this name straight to us.
        if (!std.mem.eql(u8, signal.sender() orelse return, bus.daemon)) return;
        var args = signal.reader();
        if (!std.mem.eql(u8, args.string().?, watcher)) return;
        args.skip();
        // What was asked of the former owner, or waits to be, is of no use now.
        self.connection.?.forget(self);
        self.refusals = 0;
        if (args.string().?.len == 0) return;
        self.register() catch |err| std.log.warn("tray icon not registered: {t}", .{err});
    }

    fn onMenu(context: *anyopaque, call: bus.Message) bool {
        const self: *Tray = @ptrCast(@alignCast(context));
        return self.menu.handle(self.connection.?, call, &self.queue);
    }

    fn onItem(context: *anyopaque, call: bus.Message) bool {
        const self: *Tray = @ptrCast(@alignCast(context));
        const connection = self.connection.?;
        // A left click, a middle click, the menu (which the host draws itself) and the wheel.
        const methods = [_]struct { [:0]const u8, [:0]const u8, ?Choice }{
            .{ "Activate", "ii", .toggle },
            .{ "SecondaryActivate", "ii", null },
            .{ "ContextMenu", "ii", null },
            .{ "Scroll", "is", null },
        };
        for (methods) |method| {
            if (!call.isMethodCall(interface, method[0])) continue;
            _ = connection.arguments(call, method[1]) orelse return true;
            if (method[2]) |choice| self.queue.push(choice);
            var reply = connection.replyTo(call);
            connection.post(&reply);
            return true;
        }
        // KDE's addition to the protocol, called before the click that it belongs to.
        if (call.isMethodCall(interface, "ProvideXdgActivationToken")) {
            var args = connection.arguments(call, "s") orelse return true;
            const token = args.string().?;
            self.token_len = if (token.len > token_max) 0 else token.len;
            @memcpy(self.token[0..self.token_len], token[0..self.token_len]);
            var reply = connection.replyTo(call);
            connection.post(&reply);
            return true;
        }
        return properties.serve(connection, call, interface, self);
    }

    /// The properties of the item, named as the host asks for them.
    pub const Property = enum { Category, Id, Title, Status, WindowId, IconName, IconThemePath, ToolTip, ItemIsMenu, Menu };

    pub fn value(self: *const Tray, property: Property, out: *bus.Writer) void {
        const song = self.song[0..self.song_len];
        switch (property) {
            .Category => out.variant(.{ .string = "ApplicationStatus" }),
            .Id => out.variant(.{ .string = program }),
            .Title => {
                var buffer: [song_max + 32]u8 = undefined;
                // Cannot fail: the buffer holds the name, the dot and the longest line.
                const title = std.fmt.bufPrintSentinel(&buffer, "{s}{s}{s}", .{ program, if (song.len > 0) " · " else "", song }, 0) catch unreachable;
                out.variant(.{ .string = title });
            },
            .Status => out.variant(.{ .string = "Active" }),
            .WindowId => out.variant(.{ .int32 = 0 }),
            .IconName => out.variant(.{ .string = icon }),
            .IconThemePath => out.variant(.{ .string = self.icons }),
            .ToolTip => writeToolTip(out, song),
            .ItemIsMenu => out.variant(.{ .boolean = false }),
            .Menu => out.variant(.{ .object_path = menu.path }),
        }
    }

    /// The icon's name, no pixels, the title and the text under it.
    fn writeToolTip(out: *bus.Writer, song: []const u8) void {
        var escaped: [song_max * 5]u8 = undefined;
        const body = plain(&escaped, song);
        var buffer: [song_max * 5 + 1]u8 = undefined;
        @memcpy(buffer[0..body.len], body);
        buffer[body.len] = 0;
        var variant = out.open(.variant, "(sa(iiay)ss)");
        var tip = variant.open(.struct_, null);
        tip.string(icon);
        var pixmaps = tip.open(.array, "(iiay)");
        tip.close(&pixmaps);
        tip.string(program);
        tip.string(buffer[0..body.len :0]);
        variant.close(&tip);
        out.close(&variant);
    }
};

const testing = std.testing;

test "the song and artist are joined, and a long line is cut between characters" {
    var buffer: [song_max]u8 = undefined;
    try testing.expectEqualStrings("青い風 · テスト", songLine(&buffer, "青い風", "テスト"));
    try testing.expectEqualStrings("Song", songLine(&buffer, "Song", ""));
    try testing.expectEqualStrings("", songLine(&buffer, "", ""));
    try testing.expectEqualStrings("Artist", songLine(&buffer, "\xff\xfe", "Artist"));
    // Three bytes a character: the 253 bytes before the ellipsis end inside the 85th.
    var title: [300]u8 = undefined;
    for (0..100) |i| @memcpy(title[i * 3 ..][0..3], "歌");
    const line = songLine(&buffer, &title, "artist");
    try testing.expect(std.unicode.utf8ValidateSlice(line));
    try testing.expectEqual(84 * 3 + ellipsis.len, line.len);
    try testing.expect(std.mem.endsWith(u8, line, "歌" ++ ellipsis));
    // The title alone fills the line to the last byte, and the artist does not fit.
    const full: [song_max]u8 = @splat('a');
    try testing.expectEqualStrings(full[0 .. song_max - ellipsis.len] ++ ellipsis, songLine(&buffer, &full, "b"));
}

test "a name that looks like markup is told as text" {
    var buffer: [song_max * 5]u8 = undefined;
    try testing.expectEqualStrings("AC&DC", plain(&buffer, "AC&DC"));
    try testing.expectEqualStrings("&lt;img src=x&gt; &amp; y", plain(&buffer, "<img src=x> & y"));
}
