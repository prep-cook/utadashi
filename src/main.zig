//! The commands, start-up, the resources of the running program and its shutdown.

const std = @import("std");
const bus = @import("bus");
const control = @import("control");
const lyrics = @import("lyrics");
const overlay = @import("overlay");
const player = @import("player");
const preferences = @import("preferences");
const startup = @import("startup");
const text = @import("text");
const worker = @import("worker");
const App = @import("app.zig").App;

const version = @import("build_options").version;

pub fn main(init: std.process.Init) !u8 {
    const environment = init.environ_map;
    const language = text.languageOf(.from(environment));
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
    const locale = text.Locale.from(environment).name();
    const jobs = try worker.Worker.start(gpa, init.io, paths.database, lyrics.payload.parseLrc, .{
        .locale = locale orelse "",
        .config_home = paths.config_home,
        .program = paths.program,
        .adopt_autostart = try startup.installed(gpa, init.io, paths.program, environment.get("PATH") orelse ""),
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
    app.current.overall = chosen.overall_shift;
    defer app.deinit();
    defer spoken = app.settings.shown.language.resolve(language);
    app.loop() catch |err| switch (err) {
        error.Disconnected => return control.refuse(language, .bus_lost),
        error.ConnectionLost => return control.refuse(language, .display_lost),
        else => return err,
    };
    return 0;
}
