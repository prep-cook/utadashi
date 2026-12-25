//! Wires the modules together and runs the poll loop.

const std = @import("std");
const bus = @import("bus");
const control = @import("control");
const lyrics = @import("lyrics");
const menu = @import("menu");
const overlay = @import("overlay");
const player = @import("player");
const preferences = @import("preferences");
const scene = @import("scene");
const session = @import("session");
const startup = @import("startup");
const text = @import("text");
const types = @import("types");
const windows = @import("windows");
const worker = @import("worker");

const version = @import("build_options").version;

pub fn main(init: std.process.Init) !u8 {
    const environment = init.environ_map;
    const language = text.languageOf(environment.get("LC_ALL"), environment.get("LC_MESSAGES"), environment.get("LANG"));
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const action = control.parse(args[1..]) orelse return control.refuse(language, .help);
    switch (action) {
        .run => return run(init, language),
        .send => |command| {
            const connection = bus.Bus.open(init.gpa, null) catch return control.refuse(language, .no_bus);
            defer connection.close();
            return control.order(connection, language, command);
        },
        .probe => {
            const connection = bus.Bus.open(init.gpa, null) catch return control.refuse(language, .no_bus);
            defer connection.close();
            var buffer: [4096]u8 = undefined;
            var out = std.Io.File.stdout().writerStreaming(init.io, &buffer);
            // Until Ctrl-C; every line is flushed as it comes.
            try player.probe(init.gpa, connection, &out.interface, std.math.maxInt(i32));
        },
        .version => try std.Io.File.stdout().writeStreamingAll(init.io, "utadashi " ++ version ++ "\n"),
        .help => {
            try std.Io.File.stdout().writeStreamingAll(init.io, text.get(language, .help));
            try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        },
    }
    return 0;
}

/// Becomes the running instance, or has the one that runs show its panel.
fn run(init: std.process.Init, language: text.Language) !u8 {
    // libwayland takes WAYLAND_SOCKET out of the environment, and Zig reads the
    // environment when stderr is first used: have that done before it, and before
    // there is a second thread.
    _ = std.debug.lockStderr(&.{});
    std.debug.unlockStderr();
    const gpa = init.gpa;
    const connection = bus.Bus.open(gpa, null) catch return control.refuse(language, .no_bus);
    defer connection.close();
    var service: control.Service = .{ .gpa = gpa };
    defer service.deinit(connection);
    if (!try service.start(connection)) return control.order(connection, language, .show);

    // Before the worker thread exists, so that it inherits the mask.
    const signals = try startup.openSignals();
    defer _ = std.os.linux.close(signals);
    const environment = init.environ_map;
    const paths: startup.Paths = try .init(gpa, init.io, environment);
    defer paths.deinit(gpa);
    const locale = text.localeOf(environment.get("LC_ALL"), environment.get("LC_MESSAGES"), environment.get("LANG"));
    const jobs = try worker.Worker.start(gpa, init.io, paths.database, lyrics.lrc.parse, .{
        .locale = locale orelse "",
        .config_home = paths.config_home,
        .program = paths.program,
    });
    var spoken = language;
    // What the settings file did not take last is said on the way out.
    defer if (jobs.finish()) control.tell(connection, spoken, .settings_not_saved);

    const saved = try startup.loadSaved(connection, jobs, signals) orelse return 0;
    const placement = saved.placement;
    defer gpa.free(placement.output);
    const chosen = saved.settings orelse preferences.Settings{};
    const shown_in = chosen.language.resolve(language);
    if (saved.settings == null) control.tell(connection, shown_in, .settings_broken);
    // No surface until there is something to show on it.
    var off_screen = placement;
    off_screen.hidden = true;
    const surface = overlay.Overlay.open(gpa, off_screen) catch |err| switch (err) {
        error.NoDisplay => return control.cannotStart(connection, language, .no_display),
        error.NoLayerShell => return control.cannotStart(connection, language, .no_layer_shell),
        error.NoShm, error.NoCompositor => return control.cannotStart(connection, language, .unusable_compositor),
        error.ConnectionLost => return control.refuse(language, .display_lost),
        error.OutOfMemory => return err,
    };
    defer surface.close();

    const icons = try control.iconThemePath(gpa, init.io);
    defer gpa.free(icons);

    var app: App = .{
        .gpa = gpa,
        .system_language = language,
        .settings = .init(chosen),
        .connection = connection,
        .service = &service,
        .jobs = jobs,
        .windows = try .init(gpa, init.io, .{ .program = paths.program, .environment = environment, .locale = locale orelse "" }),
        .surface = surface,
        .signals = signals,
        .follower = .init(gpa, connection),
        .current = .init(gpa),
        .scene = .init(gpa, shown_in),
        .tray = .init(shown_in, icons),
        .locked = placement.locked,
        .hidden = placement.hidden,
    };
    app.current.translation = chosen.translation;
    defer app.deinit();
    defer spoken = app.settings.shown.language.resolve(language);
    app.loop() catch |err| switch (err) {
        error.Disconnected => return control.refuse(language, .bus_lost),
        error.ConnectionLost => return control.refuse(language, .display_lost),
        else => return err,
    };
    return 0;
}

/// One frame for `Overlay.present` to draw.
const Picture = struct {
    scene: *scene.Scene,
    frame: scene.Frame,

    fn draw(self: Picture, canvas: types.Canvas) void {
        self.scene.draw(canvas, self.frame);
    }

    fn drawLabel(self: Picture, canvas: types.Canvas) void {
        self.frame.label.?.draw(canvas);
    }
};

/// The running program: what is playing, what the person chose, and what is on screen.
const App = struct {
    gpa: std.mem.Allocator,
    /// The language of the system, which `Settings.language` may leave in charge.
    system_language: text.Language,
    settings: preferences.Preferences,
    kwin: control.KWin = .{},
    appearance: control.Appearance = .{},
    connection: *bus.Bus,
    service: *control.Service,
    jobs: *worker.Worker,
    windows: windows.Windows,
    surface: *overlay.Overlay,
    signals: std.posix.fd_t,
    follower: player.Player,
    current: session.Session,
    scene: scene.Scene,
    tray: control.Tray,
    menu: scene.Menu = .{},
    /// The window that waits for the token asked for.
    opening: windows.Window = .settings,
    locked: bool,
    /// By the person's choice, the only thing that takes the panel off the screen.
    hidden: bool,
    on_screen: bool = false,
    /// When what is on screen next changes by itself, by the monotonic clock.
    due: ?types.Ms = null,
    quit: bool = false,

    fn deinit(self: *App) void {
        // First, so that they close at once.
        self.windows.deinit();
        // The wheel may not have rested yet.
        if (self.current.save_due != null) self.saveSize() catch |err| std.log.warn("panel placement not saved: {t}", .{err});
        self.kwin.stop(self.connection);
        self.appearance.stop(self.connection);
        self.tray.stop();
        self.scene.deinit();
        self.current.deinit();
        self.follower.deinit();
    }

    fn loop(self: *App) !void {
        try self.follower.start();
        try self.tray.start(self.connection);
        try self.appearance.start(self.connection);
        while (!self.quit) try self.turn();
    }

    fn turn(self: *App) !void {
        // First, so that a click acts on the song that was on screen when it was made.
        try self.takeEvents();
        try self.takeChoices();
        while (try self.windows.next(self.program())) |request| try self.serve(request);
        // After the hellos, so that one that came in time counts.
        if (self.windows.overdue(bus.monotonicMs())) self.tellNoWindow();
        // At once: with nothing playing, no other event may ever end the wait below.
        if (self.quit) return;
        if (self.current.takeSave(bus.monotonicMs())) try self.saveSize();
        try self.follow();
        try self.takeResults();
        if (self.current.takeRetry(bus.monotonicMs())) |sequence| try self.lookUp(sequence);
        while (self.service.next()) |command| try self.obey(command);
        self.updateTray();
        try self.tellWindows();
        try self.draw();
        try self.drawMenu();
        // Null: the overlay has events, which the next turn takes.
        const wayland = try self.surface.prepare() orelse return;
        try self.wait(wayland);
    }

    fn wait(self: *App, wayland: i16) !void {
        var fds: [11]std.posix.pollfd = undefined;
        fds[0] = .{ .fd = self.surface.fd(), .events = wayland, .revents = 0 };
        fds[1] = .{ .fd = self.jobs.fd(), .events = std.posix.POLL.IN, .revents = 0 };
        fds[2] = .{ .fd = self.signals, .events = std.posix.POLL.IN, .revents = 0 };
        fds[3..7].* = self.windows.pollFds();
        const watched = self.connection.pollFds(fds[7..]);
        _ = std.posix.poll(fds[0 .. 7 + watched.len], self.timeout()) catch |err| {
            try self.surface.finish(0);
            return err;
        };
        try self.surface.finish(fds[0].revents);
        try self.windows.handle(fds[3..7]);
        try self.connection.dispatch(watched);
        if (fds[2].revents != 0) self.quit = true;
    }

    /// Until what happens without a descriptor: a D-Bus timeout, a position poll or
    /// a change of the picture. -1 when there is none.
    fn timeout(self: *App) i32 {
        const now = bus.monotonicMs();
        var shortest: ?i32 = null;
        for ([_]?i32{
            self.connection.timeoutMs(),
            self.follower.timeoutMs(now),
            self.windows.server.timeoutMs(),
            session.until(self.windows.starting, now),
            session.until(self.due, now),
            session.until(self.current.save_due, now),
            session.until(self.current.retry_due, now),
        }) |due| {
            const left = due orelse continue;
            shortest = if (shortest) |other| @min(other, left) else left;
        }
        return shortest orelse -1;
    }

    fn follow(self: *App) !void {
        const now = bus.monotonicMs();
        try self.follower.update(now);
        // A stopped player is no playback; a paused one still shows its line.
        const track: ?types.Track = if (self.follower.tracker.followed()) |followed|
            if (followed.status != .stopped and followed.track.title.len > 0) followed.believed() else null
        else
            null;
        const before = self.current.sequence;
        const looked_up = try self.current.follow(track);
        // A button held down was pressed on the song before.
        if (self.current.sequence != before) self.scene.dropSongPress();
        const sequence = looked_up orelse {
            // Nothing is followed, so the lookup in hand is of no use.
            if (track == null) self.jobs.abandon();
            return;
        };
        try self.lookUp(sequence);
    }

    fn lookUp(self: *App, sequence: u64) !void {
        try self.jobs.findLyrics(sequence, self.current.track.?, self.settings.shown.search());
    }

    fn takeResults(self: *App) !void {
        while (self.jobs.next()) |result| switch (result) {
            // The session takes the lyrics over, so the result is not freed.
            .lyrics => |answer| {
                const found = answer.found catch |err| failed: {
                    // A cancelled lookup's song is gone, and its answer with it.
                    if (err != error.Cancelled) std.log.warn("lyrics not looked up: {t}", .{err});
                    break :failed .missing;
                };
                // A stale answer is dropped by the session; a new one shows in the next picture.
                if (self.current.deliver(answer.sequence, found)) self.current.retryLater(bus.monotonicMs());
            },
            .save_failed => |err| std.log.warn("not saved: {t}", .{err}),
            .settings_unsaved => control.tell(self.connection, self.settings.shown.language.resolve(self.system_language), .settings_not_saved),
            .system => |system| self.windows.system = system,
            .autostart => |on| self.windows.system.autostart = on,
            .file => |file| {
                defer self.gpa.free(file.path);
                if (try self.windows.checked(self.program(), file.path, file.state)) |request| try self.serve(request);
            },
            .decided => |made| try self.windows.decided(made.number, made.failure),
            .blur_written => try self.kwin.reconfigure(self.connection),
            // Asked for once, before the loop.
            .placement, .settings => unreachable,
        };
    }

    /// What the windows may change.
    fn program(self: *App) windows.Program {
        return .{ .session = &self.current, .settings = &self.settings, .jobs = self.jobs };
    }

    fn serve(self: *App, request: windows.Request) !void {
        switch (request) {
            .settings => |before| try self.showSettings(before),
            .look_up => |sequence| try self.lookUp(sequence),
            .ask_kwin => try self.kwin.ask(self.connection),
            .output => |name| {
                if (name.len == 0) self.surface.preferNoOutput() else if (!try self.surface.moveToOutput(name)) return;
                try self.save();
            },
            .lock => |on| try self.obey(if (on) .lock else .unlock),
            .reset_position => try self.obey(.reset_position),
        }
    }

    fn tellWindows(self: *App) !void {
        if (self.windows.connected) {
            // On the stack, because this is done for every frame.
            var names: [32][]const u8 = undefined;
            var stack: std.heap.BufferFirstAllocator = .init(std.mem.sliceAsBytes(&names), self.gpa);
            const outputs = try self.surface.listOutputs(stack.allocator());
            defer stack.allocator().free(outputs.names);
            try self.windows.tell(self.settings.committed, .{
                .outputs = outputs.names,
                .output = if (outputs.current) |index| outputs.names[index] else "",
                .output_width = outputs.width,
                .locked = self.locked,
                .blurs = self.surface.canBlur(),
                .kwin = self.kwin.blurs,
            });
        }
        try self.windows.follow(&self.current, self.follower.cover());
    }

    fn openWindow(self: *App, window: windows.Window, token: []const u8) !void {
        if (!try self.windows.open(window, token, bus.monotonicMs())) self.tellNoWindow();
    }

    fn tellNoWindow(self: *App) void {
        control.tell(self.connection, self.settings.shown.language.resolve(self.system_language), .no_settings_program);
    }

    /// Opens it with a token for the last click or key on the panel, where there is one to be had.
    fn openFromPanel(self: *App, window: windows.Window) !void {
        self.opening = window;
        if (!try self.surface.askToken()) try self.openWindow(window, "");
    }

    /// What was clicked in the tray. Taken before the song is followed, so that it
    /// acts on the one that was on screen.
    fn takeChoices(self: *App) !void {
        while (self.tray.next()) |choice| switch (choice) {
            .search => {
                try self.windows.aim(&self.current);
                try self.openWindow(.search, self.tray.takeToken());
            },
            .settings => try self.openWindow(.settings, self.tray.takeToken()),
            else => try self.choose(choice),
        };
    }

    /// Does what an entry of either menu says. The two that open a window do it from the panel.
    fn choose(self: *App, choice: menu.Choice) !void {
        switch (choice) {
            .show => try self.obey(.show),
            .hide => try self.obey(.hide),
            .toggle => try self.obey(if (self.hidden) .show else .hide),
            .lock => try self.obey(.lock),
            .unlock => try self.obey(.unlock),
            .next_output => try self.obey(.next_output),
            .reset_position => try self.obey(.reset_position),
            .search => {
                try self.windows.aim(&self.current);
                try self.openFromPanel(.search);
            },
            .settings => try self.openFromPanel(.settings),
            .wrong => try self.refuseLyrics(),
            .earlier => try self.shift(.earlier),
            .later => try self.shift(.later),
            .reset_timing => try self.shift(.reset),
            .quit => self.quit = true,
        }
    }

    fn obey(self: *App, command: control.Command) !void {
        switch (command) {
            .lock => self.locked = true,
            .unlock => self.locked = false,
            .show => self.hidden = false,
            .hide => self.hidden = true,
            .next_output => try self.surface.moveToNextOutput(),
            .reset_position => self.surface.resetPlace(),
        }
        try self.save();
    }

    /// What the entries of both menus depend on.
    fn menuState(self: *const App) menu.State {
        const language = self.settings.shown.language.resolve(self.system_language);
        return .{ .language = language, .hidden = self.hidden, .locked = self.locked, .playing = self.current.track != null, .song = self.current.inUse() != null and !self.hidden, .shifted = self.current.adjustment() != 0, .several_screens = self.surface.hasOtherOutput() };
    }

    fn updateTray(self: *App) void {
        const track: types.Track = self.current.track orelse .{ .title = "" };
        self.tray.update(self.menuState(), track.title, track.artist);
    }

    /// Opens it, or closes the one there is.
    fn openMenu(self: *App, from: overlay.PopupFrom, serial: u32) !void {
        if (self.menu.open) return self.closeMenu();
        if (self.surface.dragging()) return;
        const outline = self.menu.begin(self.menuState(), self.appearance.dark);
        try self.surface.openPopup(outline.size, outline.card, from, serial);
        self.menu.open = self.surface.popup != null;
    }

    fn closeMenu(self: *App) void {
        self.surface.closePopup();
        self.menu.open = false;
    }

    /// Draws the open menu when it has changed, and closes it when the panel cannot have one.
    fn drawMenu(self: *App) !void {
        const popup = if (self.surface.popup) |*popup| popup else return;
        if (self.hidden or self.locked or !self.menu.follow(self.menuState(), self.current.sequence + self.current.answers, self.appearance.dark)) return self.closeMenu();
        const scale = popup.scale;
        if (!popup.hasRoom() or !self.menu.stale(scale)) return;
        try popup.present(self.surface, &self.menu, scene.Menu.draw);
        self.menu.presented(scale);
    }

    fn takeEvents(self: *App) !void {
        while (self.surface.nextEvent()) |event| switch (event) {
            .dragged => try self.save(),
            .scrolled => |steps| _ = try self.resize(steps),
            .button => |button| if (self.scene.button(button.at, button.code, button.pressed)) |action| try self.act(action, button),
            .entered, .moved => |at| self.scene.pointerAt(at),
            .left => self.scene.pointerLeft(),
            // Each ends the wait, and what has changed is drawn then.
            .frame, .output_changed => {},
            .token => |token| try self.openWindow(self.opening, token),
            .popup => |on_menu| if (self.menu.take(on_menu)) |answer| {
                self.closeMenu();
                if (answer == .choose) try self.choose(answer.choose);
            },
            .scale_changed, .blur_changed => self.scene.redraw(),
        };
        self.surface.setCursor(self.scene.cursor());
    }

    /// Changes the committed size by `steps`; `takeSave` writes it once that rests. Whether it
    /// is another one.
    fn resize(self: *App, steps: i32) !bool {
        const size = self.current.resize(self.settings.committed.size, steps, self.locked, bus.monotonicMs()) orelse return false;
        const before = self.settings.shown;
        // Cannot fail: the session keeps the size in range.
        self.settings.commit(.{ .size = size }) catch unreachable;
        try self.showSettings(before);
        return size != before.size;
    }

    fn act(self: *App, action: scene.Action, press: @FieldType(overlay.Event, "button")) !void {
        switch (action) {
            .drag => self.surface.beginDrag(),
            .menu => try self.openMenu(.{ .at = press.at }, press.serial),
            .button => |which| switch (which) {
                .lock => {
                    self.locked = !self.locked;
                    try self.save();
                },
                .earlier => try self.shift(.earlier),
                .later => try self.shift(.later),
                .search => try self.choose(.search),
                .quit => self.quit = true,
                .settings => try self.openFromPanel(.settings),
                .smaller => if (try self.resize(-1)) self.scene.resizedByBar(self.settings.shown.size),
                .larger => if (try self.resize(1)) self.scene.resizedByBar(self.settings.shown.size),
                .more => try self.openMenu(self.scene.besideBar() orelse return, press.serial),
            },
        }
    }

    /// Applies what differs between `before` and what is to be shown now.
    fn showSettings(self: *App, before: preferences.Settings) !void {
        const now = &self.settings.shown;
        if (std.meta.eql(before, now.*)) return;
        self.current.translation = now.translation;
        self.current.sized(now.size);
        self.scene.setLanguage(now.language.resolve(self.system_language));
        // The cache answers for the same song in another script. New sources count
        // from the next lookup on.
        if (now.script != before.script) {
            if (self.current.again()) |sequence| try self.lookUp(sequence);
        }
    }

    fn shift(self: *App, direction: session.Direction) !void {
        const adjusted = self.current.adjust(direction, bus.monotonicMs()) orelse return;
        try self.jobs.adjust(self.current.track.?, adjusted.song, adjusted.adjustment);
    }

    /// The lyrics shown are wrong: they are kept away from the track and the next are looked up.
    fn refuseLyrics(self: *App) !void {
        const refused = try self.current.refuse() orelse return;
        self.scene.dropSongPress();
        const track = self.current.track.?;
        try self.jobs.refuse(track, refused.song);
        try self.lookUp(refused.sequence);
    }

    /// What the wheel has come to: the size, and the place it left the panel at.
    fn saveSize(self: *App) !void {
        self.jobs.saveSettings(self.settings.committed);
        try self.save();
    }

    fn save(self: *App) !void {
        var placement = self.surface.placement;
        placement.locked = self.locked;
        placement.hidden = self.hidden;
        try self.jobs.savePlacement(placement);
    }

    /// Draws when what is shown has changed or moves, and otherwise leaves the surface alone (I2).
    fn draw(self: *App) !void {
        // One reading of the clocks for the picture and for when it changes next.
        const microseconds = bus.monotonicUs();
        const now = @divFloor(microseconds, 1000);
        // `playing` found a followed player.
        const playing = self.follower.playing();
        const rate = if (playing) self.follower.tracker.timing().?.clock.speed() else null;
        const shown = self.current.show(.{
            .now = now,
            .position = self.follower.position(now),
            .rate = rate,
            .part = @as(f64, @floatFromInt(microseconds - now * 1000)) / 1000,
        });
        self.due = null;
        self.scene.noteLock(self.locked);
        if (self.hidden) return self.leaveScreen();
        self.due = scene.nextSeen(shown, self.current.notice(now), now);
        // Read on the way out, after a frame composed here may have set it.
        defer if (self.scene.due(now)) |due| {
            self.due = @min(self.due orelse due, due);
        };
        if (!self.on_screen) {
            self.surface.show();
            self.on_screen = true;
        }
        // One picture a refresh: what changes meanwhile goes into the next. What is composed
        // is shown, because the next line change starts from it.
        if (!self.surface.hasRoom()) return;
        const frame = try self.scene.compose(.{
            .view = shown.view,
            .notice = shown.notice,
            .locked = self.locked,
            .style = self.settings.shown.style(),
            .context = self.settings.shown.context,
            .translation = self.settings.shown.translation,
            .trying = self.settings.shown.size != self.settings.committed.size,
            .playing = playing,
            .blurred = self.surface.canBlur(),
            .menu = self.menu.open,
            .dragging = self.surface.dragging(),
            .dark = self.appearance.dark,
            .surface = self.surface.surfaceRect(),
            .where = self.surface.where().?,
        }, @as(f64, @floatFromInt(microseconds)) / 1000) orelse return;
        try self.surface.setBlur(frame.blur());
        const picture: Picture = .{ .scene = &self.scene, .frame = frame };
        const labelled = try self.surface.setLabel(if (frame.label) |label| label.spot() else null, picture, Picture.drawLabel);
        try self.surface.present(frame.layout, picture, Picture.draw);
        self.scene.presented(frame);
        // The label that found no buffer comes with the next picture.
        if (!labelled) self.scene.redraw();
        // `takeSave` writes it once the wheel rests; a size chosen in the settings is final.
        if (frame.layout.place != null and self.current.save_due == null) try self.save();
    }

    /// Takes the panel off the screen. Not during a drag, which that would end
    /// without keeping the new place; the release brings us back here.
    fn leaveScreen(self: *App) void {
        if (!self.on_screen or self.surface.dragging()) return;
        self.surface.hide();
        self.on_screen = false;
        self.scene.reset();
    }
};
