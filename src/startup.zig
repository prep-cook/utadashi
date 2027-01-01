//! What the resident program has before its panel: the signals that end it, the paths
//! of its files, and what was saved.

const std = @import("std");
const linux = std.os.linux;
const bus = @import("bus");
const preferences = @import("preferences");
const store = @import("store");
const types = @import("types");
const worker = @import("worker");

/// All owned.
pub const Paths = struct {
    database: [:0]const u8,
    config_home: []const u8,
    /// Of the running program.
    program: [:0]const u8,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, environment: *const std.process.Environ.Map) !Paths {
        const home = environment.get("HOME") orelse "/";
        const database = try store.databasePath(gpa, environment.get("XDG_DATA_HOME"), home);
        errdefer gpa.free(database);
        const config_home = try store.config.configHome(gpa, environment.get("XDG_CONFIG_HOME"), home);
        errdefer gpa.free(config_home);
        return .{ .database = database, .config_home = config_home, .program = try std.process.executablePathAlloc(io, gpa) };
    }

    pub fn deinit(self: Paths, gpa: std.mem.Allocator) void {
        gpa.free(self.database);
        gpa.free(self.config_home);
        gpa.free(self.program);
    }
};

/// Whether `program` is what its name in a shell runs: an installed copy, not one in a
/// build directory.
pub fn installed(gpa: std.mem.Allocator, io: std.Io, program: []const u8, search_path: []const u8) !bool {
    var directories = std.mem.tokenizeScalar(u8, search_path, ':');
    while (directories.next()) |directory| {
        if (!std.fs.path.isAbsolute(directory)) continue;
        const candidate = try std.fs.path.join(gpa, &.{ directory, std.fs.path.basename(program) });
        defer gpa.free(candidate);
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        // The path of a running program has its links followed.
        const length = std.Io.Dir.cwd().realPathFile(io, candidate, &buffer) catch continue;
        return std.mem.eql(u8, buffer[0..length], program);
    }
    return false;
}

test "a program is installed when it is the first of its name on the search path" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const base = buffer[0..try tmp.dir.realPath(io, &buffer)];
    for ([_][]const u8{ "one", "two", "empty" }) |name| try tmp.dir.createDirPath(io, name);
    for ([_][]const u8{ "one/p", "two/p" }) |name| try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "" });
    try tmp.dir.symLink(io, "two", "linked", .{});
    const search_path = try std.fmt.allocPrint(gpa, "relative:{0s}/empty:{0s}/linked:{0s}/one", .{base});
    defer gpa.free(search_path);
    for ([_][]const u8{ "two", "one", "empty" }, [_]bool{ true, false, false }) |name, expected| {
        const program = try std.fs.path.join(gpa, &.{ base, name, "p" });
        defer gpa.free(program);
        try std.testing.expectEqual(expected, try installed(gpa, io, program, search_path));
    }
    try std.testing.expect(!try installed(gpa, io, "/nowhere/p", ""));
}

test "the paths follow the XDG variables" {
    var environment: std.process.Environ.Map = .init(std.testing.allocator);
    defer environment.deinit();
    try environment.put("HOME", "/home/someone");
    try environment.put("XDG_CONFIG_HOME", "/etc/mine");
    const paths: Paths = try .init(std.testing.allocator, std.testing.io, &environment);
    defer paths.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("/home/someone/.local/share/utadashi/utadashi.db", paths.database);
    try std.testing.expectEqualStrings("/etc/mine", paths.config_home);
    try std.testing.expect(std.fs.path.isAbsolute(paths.program));
}

/// A descriptor that becomes readable on SIGINT and SIGTERM, which no longer kill.
/// Call it before there is a second thread, so that all inherit the mask.
pub fn openSignals() !std.posix.fd_t {
    var set = linux.sigemptyset();
    linux.sigaddset(&set, .INT);
    linux.sigaddset(&set, .TERM);
    if (linux.errno(linux.sigprocmask(linux.SIG.BLOCK, &set, null)) != .SUCCESS) return error.SignalMaskFailed;
    const rc = linux.signalfd(-1, &set, linux.SFD.CLOEXEC);
    if (linux.errno(rc) != .SUCCESS) return error.SignalFdFailed;
    return @intCast(rc);
}

/// What was saved. `settings` is null when its file was not taken.
pub const Saved = struct { placement: types.Placement, settings: ?preferences.Settings };

/// The saved settings and placement, or the default ones. Nothing is on screen yet, but
/// commands are answered while they are read (I1). Null on SIGINT or SIGTERM.
/// The caller owns the placement's `output`.
pub fn loadSaved(connection: *bus.Bus, jobs: *worker.Worker, signals: std.posix.fd_t) !?Saved {
    jobs.loadSettings();
    jobs.loadPlacement();
    var settings: ?preferences.Settings = null;
    while (true) {
        while (jobs.next()) |result| switch (result) {
            .settings => |loaded| settings = loaded catch |err| not_taken: {
                std.log.warn("settings not loaded: {t}", .{err});
                break :not_taken null;
            },
            // The settings were asked for first, so their answer is here.
            .placement => |loaded| {
                const placed = loaded catch |err| failed: {
                    std.log.warn("panel placement not loaded: {t}", .{err});
                    break :failed null;
                };
                return .{ .placement = placed orelse .{}, .settings = settings };
            },
            // Nothing else has been asked for yet.
            .lyrics, .better, .save_failed, .settings_unsaved, .system, .autostart, .blur_written, .file, .decided => unreachable,
        };
        var fds: [6]std.posix.pollfd = undefined;
        fds[0] = .{ .fd = jobs.fd(), .events = std.posix.POLL.IN, .revents = 0 };
        fds[1] = .{ .fd = signals, .events = std.posix.POLL.IN, .revents = 0 };
        const watched = connection.pollFds(fds[2..]);
        _ = try std.posix.poll(fds[0 .. 2 + watched.len], connection.timeoutMs() orelse -1);
        if (fds[1].revents != 0) return null;
        try connection.dispatch(watched);
    }
}
