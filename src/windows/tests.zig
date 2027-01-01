//! A window over a real socket in a private directory, with the real worker and its
//! database. The harness does what the poll loop does and stands for the player. No
//! service is asked: every source is off, and what a search finds is put in by hand.

const std = @import("std");
const link = @import("link");
const preferences = @import("preferences");
const session = @import("session");
const types = @import("types");
const worker = @import("worker");
const Windows = @import("windows.zig").Windows;

const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;

pub const a: types.Track = .{ .title = "A", .artist = "x", .duration = 200_000 };
pub const b: types.Track = .{ .title = "B", .artist = "x", .duration = 180_000 };
pub const song: types.SongId = .{ .provider = .netease, .id = "7" };
pub const for_settings: link.ToProgram = .{ .hello = .{ .window = .settings, .token = "" } };
pub const for_search: link.ToProgram = .{ .hello = .{ .window = .search, .token = "" } };

fn nothing(_: *worker.Lookup) anyerror!types.Answer {
    return .missing;
}

/// One line with the whole text of the file.
fn wholeFile(allocator: std.mem.Allocator, bytes: []const u8) anyerror!types.Lyrics {
    if (std.mem.eql(u8, bytes, "untimed")) return error.NoTimedLines;
    var arena: std.heap.ArenaAllocator = .init(allocator);
    errdefer arena.deinit();
    const lines = try arena.allocator().alloc(types.Line, 1);
    lines[0] = .{ .start = 0, .end = 1000, .text = try arena.allocator().dupe(u8, bytes) };
    return .{ .arena = arena.state, .lines = lines };
}

pub const Harness = struct {
    tmp: testing.TmpDir,
    directory: [:0]const u8,
    /// `directory` as the socket is reached, also once `install` has changed XDG_RUNTIME_DIR.
    socket_directory: []const u8 = "",
    environment: std.process.Environ.Map,
    jobs: *worker.Worker,
    windows: Windows,
    current: session.Session,
    settings: preferences.Preferences,
    playing: ?types.Track = null,
    cover: []const u8 = "",
    locked: bool = false,
    resets: usize = 0,
    outputs: []const []const u8 = &.{"HDMI-A-1"},
    output: []const u8 = "HDMI-A-1",
    output_width: ?u32 = 1920,
    now: types.Ms = 0,
    /// The number of the song that a window was last told of.
    song: u32 = 0,
    /// The worker's answers stay where they are, as if it had more to do first.
    held: bool = false,
    /// The settings the last request came with.
    before: ?preferences.Settings = null,

    pub fn start(self: *Harness) !void {
        try self.startWith("db");
    }

    pub fn startWith(self: *Harness, name: []const u8) !void {
        const tmp = testing.tmpDir(.{});
        const directory = try tmp.dir.realPathFileAlloc(io, ".", gpa);
        // A file where a directory should be: a database in it cannot be written.
        try tmp.dir.writeFile(io, .{ .sub_path = "blocked", .data = "" });
        const database = try std.fs.path.join(gpa, &.{ directory, name });
        defer gpa.free(database);
        self.* = .{
            .tmp = tmp,
            .directory = directory,
            .environment = .init(gpa),
            .jobs = try .start(gpa, io, database, wholeFile, .{ .find = nothing, .config_home = directory, .kwin = .{ .read = &.{ "sh", "-c", "echo 9" }, .write = &.{"true"} } }),
            .windows = undefined,
            .current = .init(gpa),
            .settings = .init(.{}),
        };
        for (&self.settings.committed.sources) |*source| source.enabled = false;
        self.settings.drop();
        // The shortest way to the directory: a socket's path is at most 107 bytes.
        self.socket_directory = try std.fmt.bufPrint(&runtime_dir, ".zig-cache/tmp/{s}", .{tmp.sub_path});
        try self.environment.put("XDG_RUNTIME_DIR", self.socket_directory);
        try self.environment.put("PATH", "/usr/bin:/bin");
        const program = try std.fs.path.join(gpa, &.{ directory, "utadashi" });
        defer gpa.free(program);
        self.windows = try .init(gpa, io, .{ .program = program, .environment = &self.environment, .locale = "" });
    }

    var runtime_dir: [64]u8 = undefined;

    pub fn stop(self: *Harness) void {
        self.windows.deinit();
        self.jobs.stop();
        self.current.deinit();
        self.environment.deinit();
        gpa.free(self.directory);
        self.tmp.cleanup();
    }

    pub fn connect(self: *Harness, hello: link.ToProgram) !link.Client {
        var client: link.Client = try .connect(gpa, self.socket_directory);
        errdefer client.deinit();
        try client.send(hello);
        return client;
    }

    pub fn open(self: *Harness, window: link.Window, token: []const u8) !bool {
        if (window == .search) try self.windows.aim(&self.current);
        return self.windows.open(window, token, self.now);
    }

    fn lookUp(self: *Harness, sequence: u64) !void {
        try self.jobs.findLyrics(sequence, self.current.track.?, self.settings.shown.search());
    }

    fn serve(self: *Harness, request: @import("windows.zig").Request) !void {
        switch (request) {
            .settings => |before| self.before = before,
            .look_up => |sequence| try self.lookUp(sequence),
            .lock => |on| self.locked = on,
            .reset_position => self.resets += 1,
            .ask_kwin, .output => {},
        }
    }

    pub fn parts(self: *Harness) @import("windows.zig").Program {
        return .{ .session = &self.current, .settings = &self.settings, .jobs = self.jobs };
    }

    /// One turn of the poll loop, which waits for nothing.
    pub fn turn(self: *Harness) !void {
        const program = self.parts();
        while (try self.windows.next(program)) |request| try self.serve(request);
        if (try self.current.follow(self.playing)) |sequence| try self.lookUp(sequence);
        while (if (self.held) null else self.jobs.next()) |result| switch (result) {
            .lyrics => |answer| _ = self.current.deliver(answer.sequence, answer.found catch .missing),
            .better => |better| _ = self.current.improve(better.sequence, better.found),
            .system => |system| self.windows.system = system,
            .autostart => |on| self.windows.system.autostart = on,
            .file => |file| {
                defer gpa.free(file.path);
                if (try self.windows.checked(program, file.path, file.state)) |request| try self.serve(request);
            },
            .decided => |made| try self.windows.decided(made.number, made.failure),
            .save_failed, .settings_unsaved => |err| return err,
            .blur_written => {},
            .placement, .settings => unreachable,
        };
        if (self.windows.connected) try self.windows.tell(self.settings.committed, .{ .outputs = self.outputs, .output = self.output, .output_width = self.output_width, .locked = self.locked, .blurs = true, .kwin = true });
        try self.windows.follow(&self.current, self.cover);
        var fds = self.windows.pollFds();
        _ = try std.posix.poll(&fds, 0);
        try self.windows.handle(&fds);
    }

    /// Turns until the client has something, five seconds at most.
    pub fn receive(self: *Harness, client: *link.Client) !link.Event(link.ToWindow) {
        for (0..5000) |_| {
            if (client.next()) |event| return event;
            try self.turn();
            var fds = [_]std.posix.pollfd{client.pollfd()};
            _ = try std.posix.poll(&fds, 1);
            try client.handle(fds[0].revents);
        }
        return error.NothingArrived;
    }

    /// The next message of `kind`, others being passed over.
    pub fn await(self: *Harness, client: *link.Client, kind: std.meta.Tag(link.ToWindow)) !std.json.Parsed(link.ToWindow) {
        while (true) {
            const event = try self.receive(client);
            if (event == .gone) return error.WindowDropped;
            if (event.message.value == .song) self.song = event.message.value.song.number;
            if (event.message.value == kind) return event.message;
            event.message.deinit();
        }
    }

    pub fn expect(self: *Harness, client: *link.Client, expected: link.ToWindow) !void {
        const message = try self.await(client, expected);
        defer message.deinit();
        try testing.expectEqualDeep(expected, message.value);
    }

    /// Turns until all that is under way has come, and expects no message of `kind`.
    pub fn expectNone(self: *Harness, client: *link.Client, kind: std.meta.Tag(link.ToWindow)) !void {
        for (0..60) |_| {
            try self.turn();
            var fds = [_]std.posix.pollfd{client.pollfd()};
            _ = try std.posix.poll(&fds, 1);
            try client.handle(fds[0].revents);
            while (client.next()) |event| {
                if (event == .gone) return error.WindowDropped;
                defer event.message.deinit();
                try testing.expect(event.message.value != kind);
            }
        }
    }

    pub fn play(self: *Harness, track: ?types.Track) !void {
        self.playing = track;
        for (0..5000) |_| {
            try self.turn();
            if (track == null or self.current.lyrics != .searching) return;
            try testing.io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.NotLookedUp;
    }

    /// Turns until the lyrics on the panel are those of `expected`.
    pub fn awaitInUse(self: *Harness, expected: types.SongId) !void {
        for (0..5000) |_| {
            try self.turn();
            if (self.current.inUse()) |used| if (std.mem.eql(u8, used.id, expected.id)) return;
            try testing.io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.NotInUse;
    }

    /// The window searches, and one source finds `id`.
    pub fn search(self: *Harness, client: *link.Client, number: u32, id: []const u8) !void {
        try client.send(.{ .search = .{ .song = self.song, .number = number, .title = "t", .artist = "" } });
        try self.expect(client, .{ .searched = .{ .song = self.song, .search = number, .incomplete = false } });
        const searcher = self.windows.searcher;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        const songs = try arena.allocator().alloc(worker.Found, 1);
        songs[0] = .{
            .song = .{ .provider = .netease, .id = try arena.allocator().dupe(u8, id) },
            .title = "t",
            .artist = "",
            .album = "",
            .duration = null,
            .words = true,
            .lines = &.{.{ .start = 1000, .text = "la" }},
            .payload = .{ .format = .lrc, .text = "[00:01.00]chosen" },
        };
        searcher.mutex.lockUncancelable(io);
        searcher.outbox.push(gpa, .{ .results = .{ .search = number, .songs = songs, .arena = arena.state } });
        searcher.mutex.unlock(io);
        const message = try self.await(client, .results);
        defer message.deinit();
        const results = message.value.results;
        try testing.expectEqual(number, results.search);
        try testing.expectEqualStrings(id, results.songs[0].song.id);
        try testing.expectEqual(.word, results.songs[0].timing);
        try testing.expectEqualStrings("la", results.songs[0].lines[0].text);
    }

    pub fn expectSong(self: *Harness, client: *link.Client, title: ?[]const u8) !void {
        const message = try self.await(client, .song);
        defer message.deinit();
        const track = message.value.song.track orelse return testing.expectEqual(null, title);
        try testing.expectEqualStrings(title.?, track.title);
    }

    fn expectSize(self: *Harness, client: *link.Client, size: f32) !void {
        const message = try self.await(client, .state);
        defer message.deinit();
        try testing.expectEqual(size, message.value.state.settings.size);
    }
};

test "a hello brings the state, with the system's values once they are read, and the song only for searching" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.play(a);
    var client = try h.connect(for_settings);
    defer client.deinit();
    const first = try h.await(&client, .state);
    defer first.deinit();
    try testing.expectEqualDeep(h.outputs, first.value.state.outputs);
    try testing.expectEqualStrings("HDMI-A-1", first.value.state.output);
    if (first.value.state.blur_strength == null) {
        const second = try h.await(&client, .state);
        defer second.deinit();
        try testing.expectEqual(9, second.value.state.blur_strength.?);
    }
    try h.expectNone(&client, .song);
    try testing.expect(try h.open(.search, "t"));
    try h.expect(&client, .{ .show = .{ .window = .search, .token = "t" } });
    try h.expectSong(&client, "A");
}

/// A window for settings that has been told all there is.
fn settled(h: *Harness) !link.Client {
    var client = try h.connect(for_settings);
    errdefer client.deinit();
    const message = try h.await(&client, .state);
    message.deinit();
    for (0..20) |_| {
        try h.turn();
        if (h.windows.system.blur == null) try testing.io.sleep(.fromMilliseconds(50), .awake);
        var fds = [_]std.posix.pollfd{client.pollfd()};
        _ = try std.posix.poll(&fds, 0);
        try client.handle(fds[0].revents);
    }
    while (client.next()) |event| event.message.deinit();
    return client;
}

test "the window's request to put the panel back at its first place is passed on once" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    var client = try settled(&h);
    defer client.deinit();
    try client.send(.reset_position);
    for (0..60) |_| {
        try h.turn();
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    try testing.expectEqual(1, h.resets);
}

test "what changed elsewhere reaches the window, several changes in one turn as one message" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    var client = try settled(&h);
    defer client.deinit();
    // The wheel, the tray and a monitor that went.
    try h.settings.commit(.{ .size = 48 });
    h.locked = true;
    h.outputs = &.{};
    h.output = "";
    const message = try h.await(&client, .state);
    defer message.deinit();
    try testing.expectEqual(48, message.value.state.settings.size);
    try testing.expect(message.value.state.locked);
    try testing.expectEqual(0, message.value.state.outputs.len);
    try h.expectNone(&client, .state);
}

test "an output of another width is told to the window" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    var client = try settled(&h);
    defer client.deinit();
    h.output_width = 4096;
    const message = try h.await(&client, .state);
    defer message.deinit();
    try testing.expectEqual(4096, message.value.state.output_width);
    try h.expectNone(&client, .state);
}

test "a request to the system is answered with a state, and one that failed with how it is" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    var client = try settled(&h);
    defer client.deinit();
    // The stand-in for KWin's settings takes any strength and keeps its own.
    for ([_]u8{ 12, 9 }) |strength| {
        try client.send(.{ .blur_strength = strength });
        const first = try h.await(&client, .state);
        defer first.deinit();
        try testing.expectEqual(strength, first.value.state.blur_strength.?);
        if (strength == 9) continue;
        const second = try h.await(&client, .state);
        defer second.deinit();
        try testing.expectEqual(9, second.value.state.blur_strength.?);
    }
    try h.expectNone(&client, .state);
    // It is off already.
    try client.send(.{ .autostart = false });
    const same = try h.await(&client, .state);
    defer same.deinit();
    try testing.expect(!same.value.state.autostart);
}

test "a preview shows, is not in the state, and is dropped when the window goes" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    var client = try settled(&h);
    var connected = true;
    defer if (connected) client.deinit();
    try client.send(.{ .change = .{ .change = .{ .size = 60 }, .commit = false } });
    try h.expectNone(&client, .state);
    try testing.expectEqual(60, h.settings.shown.size);
    try testing.expectEqual(40, h.before.?.size);
    try client.send(.{ .change = .{ .change = .{ .opacity = 0.5 }, .commit = true } });
    try h.expectSize(&client, 40);
    try testing.expectEqual(0.5, h.settings.committed.opacity);
    try client.send(.{ .change = .{ .change = .{ .size = 62 }, .commit = false } });
    try h.expectNone(&client, .state);

    client.deinit();
    connected = false;
    for (0..3) |_| try h.turn();
    try testing.expectEqual(40, h.settings.shown.size);
    try testing.expectEqual(62, h.before.?.size);
    // Only the commit was written. The answer to a check comes after what is saved.
    try h.jobs.checkFile("/nonexistent.lrc");
    var fds = [_]std.posix.pollfd{.{ .fd = h.jobs.fd(), .events = std.posix.POLL.IN, .revents = 0 }};
    try testing.expectEqual(1, try std.posix.poll(&fds, 5000));
    try h.turn();
    var buffer: [4096]u8 = undefined;
    const written = try h.tmp.dir.readFile(io, "utadashi/config.json", &buffer);
    try testing.expect(std.mem.find(u8, written, "0.5") != null and std.mem.find(u8, written, "62") == null);
}

/// Puts a settings program in place that writes a line for each start.
fn install(h: *Harness) !void {
    try h.tmp.dir.writeFile(io, .{
        .sub_path = "utadashi-settings",
        .data = "#!/bin/sh\necho \"$1 $XDG_ACTIVATION_TOKEN\" >> \"$XDG_RUNTIME_DIR/started\"\n",
        .flags = .{ .permissions = .executable_file },
    });
    try h.environment.put("XDG_RUNTIME_DIR", h.directory);
}

fn expectStarted(h: *Harness, expected: []const u8) !void {
    var buffer: [256]u8 = undefined;
    var told: []const u8 = "";
    for (0..300) |_| {
        try testing.io.sleep(.fromMilliseconds(10), .awake);
        told = h.tmp.dir.readFile(io, "started", &buffer) catch "";
        if (told.len >= expected.len) break;
    }
    // Time for one start too many.
    try testing.io.sleep(.fromMilliseconds(100), .awake);
    told = try h.tmp.dir.readFile(io, "started", &buffer);
    try testing.expectEqualStrings(expected, told);
}

test "the program is started once, a second press reaches it, and one that never says hello is started anew" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    const socket = try gpa.dupe(u8, h.environment.get("XDG_RUNTIME_DIR").?);
    defer gpa.free(socket);
    try install(&h);
    try h.play(a);
    try testing.expect(try h.open(.search, "token"));
    try testing.expect(try h.open(.settings, ""));
    try expectStarted(&h, "search token\n");
    h.now += 60_000;
    // Its memory is the tray's.
    const token = try gpa.dupe(u8, "later");
    defer gpa.free(token);
    try testing.expect(try h.open(.search, ""));
    try testing.expect(try h.open(.settings, token));
    @memset(token, 'x');
    try expectStarted(&h, "search token\nsearch \n");

    // The song changes while the window starts: it is still for the one of the click.
    try h.play(b);
    try h.environment.put("XDG_RUNTIME_DIR", socket);
    var client = try h.connect(for_search);
    defer client.deinit();
    try h.expect(&client, .{ .show = .{ .window = .settings, .token = "later" } });
    try h.expectSong(&client, "A");
    // Now that it is there, it is told and not started.
    try testing.expect(try h.open(.settings, "again"));
    try h.expect(&client, .{ .show = .{ .window = .settings, .token = "again" } });
}

test "a second program makes way, and the first is told to show and is not greeted again" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.play(a);
    var first = try settled(&h);
    defer first.deinit();
    var second = try h.connect(for_search);
    defer second.deinit();
    try h.expect(&second, .busy);
    try h.expect(&first, .{ .show = .{ .window = .search, .token = "" } });
    try h.expectSong(&first, "A");
    try h.expectNone(&first, .state);
}

test "a program that does not say hello in its time is told once, one that does is not" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try install(&h);
    try testing.expect(try h.open(.settings, ""));
    try testing.expect(!h.windows.overdue(h.now));
    h.now += 60_000;
    try testing.expect(h.windows.overdue(h.now));
    try testing.expect(!h.windows.overdue(h.now));

    try testing.expect(try h.open(.settings, ""));
    {
        // Closed by a person as soon as it is there.
        var client = try h.connect(for_settings);
        defer client.deinit();
        (try h.await(&client, .state)).deinit();
    }
    h.now += 60_000;
    try h.turn();
    try testing.expect(!h.windows.overdue(h.now));
}

test "a program that is missing is told, and is tried again at the next press" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try testing.expect(!try h.open(.settings, ""));
    try testing.expect(!try h.open(.settings, ""));
}

test "the end closes the window's connection" {
    var h: Harness = undefined;
    try h.start();
    var client = client: {
        defer h.stop();
        break :client try settled(&h);
    };
    defer client.deinit();
    for (0..100) |_| {
        var fds = [_]std.posix.pollfd{client.pollfd()};
        _ = try std.posix.poll(&fds, 100);
        try client.handle(fds[0].revents);
        const event = client.next() orelse continue;
        if (event == .gone) return;
        event.message.deinit();
    }
    return error.StillConnected;
}

test "closing the settings alone ends their preview" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.play(a);
    var client = try settled(&h);
    defer client.deinit();
    try testing.expect(try h.open(.search, ""));
    try h.expectSong(&client, "A");
    for ([_]link.Window{ .search, .settings }, [_]f32{ 60, 40 }) |window, size| {
        try client.send(.{ .change = .{ .change = .{ .size = 60 }, .commit = false } });
        try client.send(.{ .closed = window });
        try h.expectNone(&client, .state);
        try testing.expectEqual(size, h.settings.shown.size);
    }
    try testing.expectEqual(60, h.before.?.size);
}

test "an open window costs no memory while nothing it is told changes" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.play(a);
    var client = try settled(&h);
    defer client.deinit();
    try testing.expect(try h.open(.search, ""));
    try h.expectSong(&client, "A");
    var counting: testing.FailingAllocator = .init(gpa, .{});
    h.windows.gpa = counting.allocator();
    h.windows.server.gpa = counting.allocator();
    for (0..100) |_| try h.turn();
    try testing.expectEqual(0, counting.allocations);
    h.locked = true;
    try h.turn();
    try testing.expect(counting.allocations > 0);
}
