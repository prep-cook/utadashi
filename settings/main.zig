//! utadashi-settings: the program of the settings and search windows, started by the resident
//! program with the name of a window. `catalogue` shows the components instead.

const builtin = @import("builtin");
const std = @import("std");
const nanoui = @import("nanoui");
const link = @import("link");
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const installed = @import("installed.zig");
const strings = @import("strings.zig");
const message = @import("message.zig");
const Catalogue = @import("catalogue.zig").Catalogue;
const Connection = @import("connection.zig").Connection;
const Message = @import("connection.zig").Message;
const Frame = @import("frame.zig").Frame;
const Loading = @import("loading.zig").Loading;
const Search = @import("search.zig").Search;
const Window = @import("window.zig").Window;
const wallpaper = @import("wallpaper.zig");
const titlebar = @import("titlebar.zig");
const desktop_buttons = @import("desktop_buttons.zig");
const DesktopButtons = desktop_buttons.DesktopButtons;
const ui = nanoui.ui;

/// What the windows hold.
const Content = union(enum) {
    catalogue: Catalogue,
    connected: Connected,
    /// The program that has the settings does not run.
    not_running,
};

/// Both windows, of which one or both are open.
const Connected = struct {
    settings: Window,
    search: Search,
};

/// One window as the desktop has it.
const Shell = struct {
    main: *Main,
    which: link.Window,
    /// The program counts it as open.
    open: bool = false,
    /// Null before the start, and once it is closing.
    window: ?*nanoui.Window = null,
    /// What the window was last told to use.
    language: strings.Language = .en,

    fn title(self: *const Shell, language: strings.Language) []const u8 {
        if (self.main.content == .catalogue) return strings.get(language, .catalogue);
        return strings.get(language, switch (self.which) {
            .settings => .settings,
            .search => .choose_lyrics,
        });
    }

    /// Makes the window, which `run` does for one that is asked for before the start. Not
    /// on screen before `show`.
    fn make(self: *Shell) !void {
        const main_ = self.main;
        const app = main_.app orelse return;
        self.language = main_.language();
        const content: ui.View = .init(self, view);
        const window = try app.newWindow(.{
            .title = self.title(self.language),
            .width = theme.window_width,
            .height = theme.window_height,
            .title_bar = .hidden,
            .visible = false,
            .hide_caption_buttons = true,
            .content = .{ .view = content.withFontDefaults(.{ .proportional = theme.fieldFonts(self.language) }) },
            .on_close = .{ .ctx = self, .func = onClosed },
        });
        // On Linux nanoui does not read the smallest size from the options.
        window.setMinSize(theme.window_width, theme.window_height);
        self.window = window;
        nanoui.App.after(theme.opened, null, giveBack);
    }

    fn show(self: *Shell) void {
        const window = self.window orelse return;
        const main_ = self.main;
        // Read while the window comes up.
        if (self.which == .settings and main_.content == .connected and main_.wallpaper.thread == null) {
            if (main_.config) |config| main_.wallpaper.start(main_.io, wallpaper.read, config, main_, Main.redraw);
        }
        window.show();
    }

    fn view(self: *Shell, c: *ui.Context) void {
        self.follow();
        const program = self.main;
        const f: Frame = .init(c, self.language);
        _ = c.open(.{ .width = .fill, .height = .fill }, null);
        const action = titlebar.titleBar(f, self.title(self.language), program.buttons.layout, if (self.window) |window| window.isMaximized() else false);
        switch (program.content) {
            .catalogue => |*catalogue| catalogue.show(f),
            .connected => |*both| switch (self.which) {
                .settings => both.settings.show(f, program.wallpaper.image()),
                // The dialog has a loop of its own, so it waits for the event loop.
                .search => if (both.search.show(f)) nanoui.App.after(0, self, chooseFile),
            },
            .not_running => _ = message.centered(f, .not_running),
        }
        c.end();
        program.resend();
        const window = self.window orelse return;
        switch (action) {
            .none => {},
            .minimize => window.minimize(),
            .maximize => window.zoom(),
            // Closing frees the frame that is being built, so it waits for the event loop.
            .close => nanoui.App.after(0, self, end),
        }
    }

    /// Brings what nanoui keeps for the window to a language that was chosen in the settings.
    fn follow(self: *Shell) void {
        const language = self.main.language();
        if (language == self.language) return;
        self.language = language;
        const window = self.window orelse return;
        window.setTitle(self.title(language));
        if (window.surface) |surface| surface.view.font_defaults = .{ .proportional = theme.fieldFonts(language) };
        window.redraw();
    }

    /// Closes the window, with a popup, a drag or a dialog in it. Not called while a frame is built.
    fn end(context: ?*anyopaque) callconv(.c) void {
        const self: *Shell = @ptrCast(@alignCast(context.?));
        if (self.window) |window| window.close();
    }

    /// Every way of closing the window comes through here, once.
    fn onClosed(context: *anyopaque, _: *nanoui.Window) void {
        const self: *Shell = @ptrCast(@alignCast(context));
        self.window = null;
        self.main.closed(self.which);
    }

    /// Lets a person choose a lyric file. The dialog ends with the window.
    fn chooseFile(context: ?*anyopaque) callconv(.c) void {
        const self: *Shell = @ptrCast(@alignCast(context.?));
        const window = self.window orelse return;
        const gpa = self.main.gpa;
        const chosen = nanoui.dialog.openForWindow(gpa, window, .{
            .title = self.title(self.language),
            .filters = &.{.{ .name = strings.get(self.language, .lyrics), .extensions = &.{ "lrc", "ttml" } }},
        }) catch |err| return std.log.warn("no file dialog: {t}", .{err});
        const paths = chosen orelse return;
        defer nanoui.dialog.freePaths(gpa, paths);
        if (paths.len > 0) self.main.content.connected.search.takeFile(paths[0]);
        Main.redraw(self.main);
    }
};

const Main = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// Null before the start.
    app: ?*nanoui.App = null,
    shells: std.EnumArray(link.Window, Shell),
    /// Of the environment.
    system: strings.Language,
    content: Content = .not_running,
    connection: ?Connection = null,
    watch: ?nanoui.fdwatch.Watch = null,
    /// Where Plasma keeps its settings.
    config: ?[]const u8 = null,
    wallpaper: Loading,
    /// Where the title bars have their buttons.
    buttons: DesktopButtons = .{},
    /// A timer will send the rest of what the socket did not take.
    resending: bool = false,

    fn init(self: *Main, gpa: std.mem.Allocator, io: std.Io, system: strings.Language) void {
        self.* = .{ .gpa = gpa, .io = io, .system = system, .shells = undefined, .wallpaper = .{ .gpa = gpa } };
        for (std.enums.values(link.Window)) |which| self.shells.set(which, .{ .main = self, .which = which });
    }

    fn deinit(self: *Main) void {
        self.wallpaper.deinit();
        switch (self.content) {
            .catalogue => |*catalogue| catalogue.deinit(),
            .connected => |*both| {
                both.settings.deinit();
                both.search.deinit();
            },
            .not_running => {},
        }
        if (self.connection) |*open| open.close();
    }

    /// Ends the connection after what was changed last. Until then the program sends the next
    /// request for a window here, so nothing else is waited for before.
    fn leave(self: *Main) void {
        if (self.connection) |*open| open.finish();
        self.connection = null;
    }

    /// Whether a thread still reads a picture.
    fn busy(self: *const Main) bool {
        return self.wallpaper.busy() or (self.content == .connected and self.content.connected.search.cover.picture.busy());
    }

    fn language(self: *const Main) strings.Language {
        return if (self.content == .connected) self.content.connected.settings.language() else self.system;
    }

    /// Asks the program for its state and for the window `which`, which is made: the hello
    /// tells the program that there is one. False when there is to be no window.
    fn connect(self: *Main, which: link.Window, env: *const std.process.Environ.Map) !bool {
        const wanted: link.Show = .{ .window = which, .token = env.get("XDG_ACTIVATION_TOKEN") orelse "" };
        self.connection = Connection.open(self.gpa, env.get("XDG_RUNTIME_DIR"), wanted) catch |err| {
            std.log.info("no connection to utadashi: {t}", .{err});
            return true;
        };
        const connection = &self.connection.?;
        const told = connection.answer(theme.patience) catch |err| {
            if (err != error.Silent) return err;
            connection.close();
            self.connection = null;
            return true;
        };
        self.begin(told orelse return false);
        return true;
    }

    /// Has the windows ready, with the first state.
    fn begin(self: *Main, state: Message) void {
        const connection = &self.connection.?;
        self.content = .{ .connected = .{
            .settings = .init(self.gpa, .init(connection, state), self.system),
            .search = .init(self.gpa, connection, .init(self.gpa, self.io, self, redraw)),
        } };
    }

    /// Runs the windows that are open, of which `wanted` is to be asked of the program.
    fn run(self: *Main, init_: std.process.Init, wanted: ?link.Window) !void {
        icons.register();
        installed.registerLatin(self.gpa, self.io) catch |err| std.log.warn("no font for English: {t}", .{err});
        defer ui.unregisterFontFamilies(theme.latin);
        const app: *nanoui.App = try .create(init_, .{ .name = "utadashi-settings" });
        defer app.destroy();
        self.app = app;
        try app.startGtk(false);
        desktop_buttons.nameWindows("io.github.prep_cook.utadashi");
        self.buttons.start(self, redraw);
        defer self.buttons.stop();
        // Made before the program hears of this one, so that one that cannot make a window
        // says nothing to it, and shown once there is something to show.
        for (&self.shells.values) |*shell| if (shell.open) try shell.make();
        if (wanted) |which| if (!try self.connect(which, init_.environ_map)) return;
        for (&self.shells.values) |*shell| shell.show();
        if (self.connection) |*connection| {
            self.watch = try nanoui.fdwatch.readable(connection.client.pollfd().fd, self, readable);
            // What came together with the first state, or before it.
            self.hear();
        }
        // The program may be gone by now, and nothing would end the loop without a window.
        if (self.anyOpen()) try app.run();
    }

    fn anyOpen(self: *const Main) bool {
        for (self.shells.values) |shell| if (shell.open) return true;
        return false;
    }

    /// Brings a window to the front, and opens it when it was closed.
    fn present(self: *Main, show: link.Show) !void {
        const shell = self.shells.getPtr(show.window);
        if (!shell.open) {
            if (show.window == .settings) self.content.connected.settings.reset();
            shell.open = true;
            self.connection.?.send(.{ .hello = show });
            errdefer self.closed(show.window);
            try shell.make();
            shell.show();
        }
        const window = shell.window orelse return;
        activate(window, show.token);
        window.focus();
    }

    /// The window is closed. The program hears of it from the end of the connection when it was the last.
    fn closed(self: *Main, which: link.Window) void {
        self.shells.getPtr(which).open = false;
        if (self.content == .connected) switch (which) {
            .settings => self.content.connected.settings.choices.letGo(),
            // Here and not when it is opened again: the program may tell its song before the `show`.
            .search => self.content.connected.search.reset(),
        };
        if (self.anyOpen()) return self.connection.?.send(.{ .closed = which });
        if (self.watch) |watch| watch.cancel();
        self.watch = null;
    }

    fn resend(self: *Main) void {
        const connection = if (self.connection) |*open| open else return;
        if (self.resending or !connection.flush()) return;
        self.resending = true;
        nanoui.App.after(theme.resend, self, resendNow);
    }

    /// Takes what the program has said.
    fn hear(self: *Main) void {
        const connection = if (self.connection) |*open| open else return;
        while (connection.next()) |event| {
            switch (event) {
                .gone => {
                    for (&self.shells.values) |*shell| Shell.end(shell);
                    return;
                },
                .message => |told| self.take(told) catch |err| std.log.warn("a message was not followed: {t}", .{err}),
            }
        }
        redraw(self);
        self.resend();
    }

    /// Takes over `told`.
    fn take(self: *Main, told: Message) !void {
        const both = &self.content.connected;
        switch (told.value) {
            .state => both.settings.choices.take(told),
            .show => |show| {
                defer told.deinit();
                try self.present(show);
            },
            else => try both.search.take(told),
        }
    }

    fn redraw(context: ?*anyopaque) callconv(.c) void {
        const self: *Main = @ptrCast(@alignCast(context.?));
        for (self.shells.values) |shell| if (shell.window) |window| window.redraw();
    }

    fn resendNow(context: ?*anyopaque) callconv(.c) void {
        const self: *Main = @ptrCast(@alignCast(context.?));
        self.resending = false;
        self.resend();
        self.hear();
    }

    fn readable(context: ?*anyopaque) callconv(.c) void {
        const self: *Main = @ptrCast(@alignCast(context.?));
        const connection = if (self.connection) |*open| open else return;
        connection.client.handle(std.posix.POLL.IN) catch |err| std.log.warn("the program was not heard: {t}", .{err});
        self.hear();
    }
};

/// Gives the window the right to come to the front. nanoui has no call for it, and has loaded
/// GTK for all.
fn activate(window: *nanoui.Window, token: []const u8) void {
    if (token.len == 0) return;
    var buffer: [link.line_max]u8 = undefined;
    const id = std.fmt.bufPrintSentinel(&buffer, "{s}", .{token}, 0) catch return;
    const symbol = std.c.dlsym(null, "gtk_window_set_startup_id") orelse return;
    const set: *const fn (*anyopaque, [*:0]const u8) callconv(.c) void = @ptrCast(@alignCast(symbol));
    set(@ptrCast(window.gtkwindow orelse return), id);
}

extern "c" fn malloc_trim(pad: usize) c_int;

/// Returns what making a window has freed: when the driver has to compile its shaders, malloc
/// keeps tens of megabytes of that otherwise.
fn giveBack(_: ?*anyopaque) callconv(.c) void {
    if (comptime builtin.abi.isGnu()) _ = malloc_trim(0);
}

/// Where Plasma keeps its settings.
fn configPath(init: std.process.Init) !?[]const u8 {
    const env = init.environ_map;
    if (env.get("XDG_CONFIG_HOME")) |path| if (path.len > 0) return path;
    const home = env.get("HOME") orelse return null;
    return try std.fs.path.join(init.arena.allocator(), &.{ home, ".config" });
}

pub fn main(init: std.process.Init) !u8 {
    const env = init.environ_map;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const Wanted = enum { settings, search, catalogue };
    const wanted = (if (args.len == 2) std.meta.stringToEnum(Wanted, args[1]) else null) orelse {
        std.log.err("usage: utadashi-settings settings|search|catalogue", .{});
        return 1;
    };
    var self: Main = undefined;
    self.init(init.gpa, init.io, strings.languageOf(env.get("LC_ALL"), env.get("LC_MESSAGES"), env.get("LANG")));
    defer self.deinit();
    self.config = try configPath(init);
    switch (wanted) {
        .catalogue => {
            self.content = .{ .catalogue = undefined };
            self.content.catalogue.init();
            self.shells.getPtr(.settings).open = true;
        },
        inline else => |which| self.shells.getPtr(@field(link.Window, @tagName(which))).open = true,
    }
    try self.run(init, switch (wanted) {
        .catalogue => null,
        inline else => |which| @field(link.Window, @tagName(which)),
    });
    self.leave();
    // A thread that hangs in a read cannot be waited for, and the memory goes with the process.
    if (self.busy()) std.process.exit(0);
    return 0;
}

test {
    std.testing.refAllDecls(@This());
    _ = @import("tests.zig");
    _ = @import("tests_connection.zig");
    _ = @import("tests_search.zig");
    _ = @import("tests_window.zig");
    _ = @import("tests_panel.zig");
    _ = @import("tests_preview.zig");
}

test "the connection ends, after the last change, while the wallpaper is still being read" {
    const bench = @import("tests_connection.zig");
    var line: bench.Line = undefined;
    try line.init();
    defer line.deinit();
    try line.server.send(.{ .state = bench.usual });
    var self: Main = undefined;
    self.init(std.testing.allocator, std.testing.io, .en);
    defer self.deinit();
    self.connection = line.connection;
    line.connection = .{ .client = .{ .gpa = std.testing.allocator, .stream = null } };
    self.begin((try self.connection.?.answer(theme.patience)).?);
    self.shells.getPtr(.settings).open = true;
    var read: std.Io.Event = .unset;
    self.wallpaper.thread = try .spawn(.{}, std.Io.Event.waitUncancelable, .{ &read, std.testing.io });
    defer read.set(std.testing.io);

    // The window is closed in the middle of a drag.
    self.content.connected.settings.choices.change(.{ .size = 50 }, .moving);
    self.closed(.settings);
    self.leave();
    try line.expectNext(.{ .change = .{ .change = .{ .size = 50 }, .commit = false } });
    try line.expectNext(.{ .change = .{ .change = .{ .size = 50 }, .commit = true } });
    try std.testing.expectEqual(.gone, std.meta.activeTag(line.server.next().?));
    try std.testing.expect(self.wallpaper.busy());
}

test "a second window for the settings ends without having begun" {
    const gpa = std.testing.allocator;
    const bench = @import("tests_connection.zig");
    var line: bench.Line = undefined;
    try line.init();
    defer line.deinit();
    var env: std.process.Environ.Map = .init(gpa);
    defer env.deinit();
    var buffer: [64]u8 = undefined;
    try env.put("XDG_RUNTIME_DIR", try std.fmt.bufPrint(&buffer, ".zig-cache/tmp/{s}", .{line.tmp.sub_path}));
    var done: std.atomic.Value(bool) = .init(false);
    const program = try std.Thread.spawn(.{}, bench.Line.serve, .{ &line, &done });
    defer program.join();
    defer done.store(true, .release);
    var self: Main = undefined;
    self.init(gpa, std.testing.io, .en);
    defer self.deinit();
    try std.testing.expect(!try self.connect(.settings, &env));
}

test "a song told before the window it is for is shown again is kept" {
    const gpa = std.testing.allocator;
    const bench = @import("tests_connection.zig");
    var line: bench.Line = undefined;
    try line.init();
    defer line.deinit();
    try line.server.send(.{ .state = bench.usual });
    var self: Main = undefined;
    self.init(gpa, std.testing.io, .en);
    defer self.deinit();
    self.connection = line.connection;
    line.connection = .{ .client = .{ .gpa = gpa, .stream = null } };
    self.begin((try self.connection.?.answer(theme.patience)).?);
    self.shells.getPtr(.settings).open = true;
    self.shells.getPtr(.search).open = true;
    self.closed(.search);
    try line.expect(&.{.{ .closed = .search }});

    try line.server.send(.{ .song = .{ .number = 2, .track = .{ .title = "Echoes" }, .cover = null } });
    try self.connection.?.client.handle(std.posix.POLL.IN);
    self.hear();
    try line.expectNext(.{ .search = .{ .song = 2, .number = 1, .title = "Echoes", .artist = "" } });
    try self.present(.{ .window = .search, .token = "" });
    try line.expect(&.{.{ .hello = .{ .window = .search, .token = "" } }});
    try std.testing.expect(self.content.connected.search.told != null);
}

test "each window is closed and shown again while the other is open" {
    const gpa = std.testing.allocator;
    const bench = @import("tests_connection.zig");
    for ([_][2]link.Window{ .{ .settings, .search }, .{ .search, .settings } }) |pair| {
        const stays, const goes = pair;
        var line: bench.Line = undefined;
        try line.init();
        defer line.deinit();
        try line.server.send(.{ .state = bench.usual });
        var self: Main = undefined;
        self.init(gpa, std.testing.io, .en);
        defer self.deinit();
        self.connection = line.connection;
        line.connection = .{ .client = .{ .gpa = gpa, .stream = null } };
        self.begin((try self.connection.?.answer(theme.patience)).?);
        self.shells.getPtr(stays).open = true;
        const client = &self.connection.?.client;

        // The first `show` for the other one opens it, and a second one only brings it to the front.
        for ([_][]const link.ToProgram{ &.{.{ .hello = .{ .window = goes, .token = "a" } }}, &.{} }) |sent| {
            try line.server.send(.{ .show = .{ .window = goes, .token = "a" } });
            try client.handle(std.posix.POLL.IN);
            self.hear();
            try line.expect(sent);
            try std.testing.expect(self.shells.get(goes).open);
        }
        try line.server.send(.{ .song = .{ .number = 1, .track = .{ .title = "Echoes" }, .cover = null } });
        try client.handle(std.posix.POLL.IN);
        self.hear();
        try line.expectNext(.{ .search = .{ .song = 1, .number = 1, .title = "Echoes", .artist = "" } });
        self.content.connected.settings.choices.change(.{ .size = 50 }, .moving);
        try line.expectNext(.{ .change = .{ .change = .{ .size = 50 }, .commit = false } });

        self.content.connected.settings.page = 1;
        self.closed(goes);
        // A drag in the window that goes ends with it.
        if (goes == .settings) try line.expectNext(.{ .change = .{ .change = .{ .size = 50 }, .commit = true } });
        try line.expect(&.{.{ .closed = goes }});
        try self.present(.{ .window = goes, .token = "b" });
        try line.expect(&.{.{ .hello = .{ .window = goes, .token = "b" } }});
        // The settings begin at their first page again.
        try std.testing.expectEqual(@as(usize, if (goes == .settings) 0 else 1), self.content.connected.settings.page);
        // The search window that was closed waits for the song that the program tells then.
        try std.testing.expectEqual(goes == .settings, self.content.connected.search.told != null);

        // The last one says nothing: the end of the connection does.
        self.closed(goes);
        try line.expect(&.{.{ .closed = goes }});
        self.closed(stays);
        try std.testing.expect(!self.anyOpen());
        if (stays == .settings) try line.expectNext(.{ .change = .{ .change = .{ .size = 50 }, .commit = true } });
        try line.expect(&.{});
    }
}
