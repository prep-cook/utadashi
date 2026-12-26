const std = @import("std");
const testing = std.testing;
const types = @import("types");
const lyrics = @import("lyrics");
const preferences = @import("preferences");
const worker_file = @import("worker.zig");

const Worker = worker_file.Worker;
const Result = worker_file.Result;
const gpa = testing.allocator;
const io = testing.io;

/// A worker whose configuration and database are in a temporary directory, with a
/// fake in the place of KDE's configuration tools.
const Rig = struct {
    tmp: std.testing.TmpDir,
    directory: [:0]u8,
    database: [:0]u8,
    strength: [:0]u8,
    read: [4][]const u8 = undefined,
    write: [4][]const u8 = undefined,

    fn init(self: *Rig) !void {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const length = try tmp.dir.realPath(io, &buffer);
        const directory = try gpa.dupeSentinel(u8, buffer[0..length], 0);
        self.* = .{
            .tmp = tmp,
            .directory = directory,
            .database = try std.fmt.allocPrintSentinel(gpa, "{s}/db", .{directory}, 0),
            .strength = try std.fmt.allocPrintSentinel(gpa, "{s}/strength", .{directory}, 0),
        };
        // The value is the last argument of the writer.
        self.read = .{ "/bin/sh", "-c", "cat \"$0\" 2>/dev/null || echo 15", self.strength };
        self.write = .{ "/bin/sh", "-c", "for value; do :; done; echo \"$value\" > \"$0\"", self.strength };
    }

    fn deinit(self: *Rig) void {
        gpa.free(self.directory);
        gpa.free(self.database);
        gpa.free(self.strength);
        self.tmp.cleanup();
    }

    fn start(self: *const Rig) !*Worker {
        return Worker.start(gpa, io, self.database, lyrics.lrc.parse, .{
            .locale = "zh_CN.UTF-8",
            .config_home = self.directory,
            .program = "/usr/bin/utadashi",
            .kwin = .{ .read = &self.read, .write = &self.write },
        });
    }
};

fn await(worker: *Worker) !Result {
    var fds = [_]std.posix.pollfd{.{ .fd = worker.fd(), .events = std.posix.POLL.IN, .revents = 0 }};
    if (try std.posix.poll(&fds, 10_000) != 1) return error.NoResultInTime;
    return worker.next().?;
}

fn load(worker: *Worker) !preferences.Settings {
    worker.loadSettings();
    return (try await(worker)).settings;
}

test "what is queued at shutdown is written, the newest settings winning, and no preview with it" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    var held: preferences.Preferences = .init(.{});
    {
        const worker = try rig.start();
        defer worker.stop();
        try testing.expectEqualDeep(preferences.Settings{}, try load(worker));
        try held.commit(.{ .opacity = 0.5 });
        worker.saveSettings(held.committed);
        try held.preview(.{ .accent = 0x123456 });
        // As the wheel saves, in the middle of a preview.
        try held.commit(.{ .size = 52 });
        worker.saveSettings(held.committed);
        worker.setAutostart(true);
        worker.setBlur(4);
    }
    const worker = try rig.start();
    defer worker.stop();
    const saved = try load(worker);
    try testing.expectEqualDeep(held.committed, saved);
    try testing.expectEqual(52, saved.size);
    try testing.expectEqual(0.5, saved.opacity);
    try testing.expectEqual((preferences.Settings{}).accent, saved.accent);
    worker.loadSystem();
    try testing.expectEqualDeep(worker_file.System{ .autostart = true, .blur = 4 }, (try await(worker)).system);
}

test "the settings are answered before the placement asked for after them" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const worker = try rig.start();
    defer worker.stop();
    worker.loadSettings();
    worker.loadPlacement();
    var first = try await(worker);
    defer first.deinit(gpa);
    try testing.expect(first == .settings);
    var second = try await(worker);
    defer second.deinit(gpa);
    try testing.expect(second == .placement);
}

test "a broken settings file is reported" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.tmp.dir.createDirPath(io, "utadashi");
    try rig.tmp.dir.writeFile(io, .{ .sub_path = "utadashi/config.json", .data = "{" });
    const worker = try rig.start();
    defer worker.stop();
    try testing.expectError(error.UnexpectedEndOfInput, load(worker));
}

test "autostart and the blur strength are changed and read back" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const worker = try rig.start();
    defer worker.stop();
    worker.loadSystem();
    try testing.expectEqualDeep(worker_file.System{ .autostart = false, .blur = 15 }, (try await(worker)).system);
    worker.setAutostart(true);
    try testing.expectEqual(true, (try await(worker)).autostart);
    worker.setAutostart(false);
    try testing.expectEqual(false, (try await(worker)).autostart);
    worker.setBlur(2);
    try testing.expectEqual(2, (try await(worker)).blur_written);
    try testing.expectEqual(2, (try await(worker)).system.blur);
}

test "an installed program takes over the autostart of another copy, a copy leaves it" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const old = "/old/utadashi";
    const new = "/usr/bin/utadashi";
    // The first turns it on, the others only start.
    for ([_][]const u8{ old, new, new }, [_]bool{ false, false, true }, [_][]const u8{ old, old, new }, 0..) |program, adopt, runs, i| {
        const worker = try Worker.start(gpa, io, rig.database, lyrics.lrc.parse, .{ .config_home = rig.directory, .program = program, .adopt_autostart = adopt });
        defer worker.stop();
        if (i == 0) {
            worker.setAutostart(true);
            try testing.expectEqual(true, (try await(worker)).autostart);
        }
        const content = try rig.tmp.dir.readFileAlloc(io, "autostart/io.github.prep_cook.utadashi.desktop", gpa, .unlimited);
        defer gpa.free(content);
        try testing.expect(std.mem.find(u8, content, runs) != null);
    }
}

test "a change of autostart starts no KWin tool" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    // The reader leaves a mark where it has run.
    rig.read = .{ "/bin/sh", "-c", "echo >> \"$0.read\"; echo 15", rig.strength };
    const worker = try rig.start();
    defer worker.stop();
    worker.setAutostart(true);
    try testing.expectEqual(true, (try await(worker)).autostart);
    // Answered after whatever the change set off.
    worker.loadSettings();
    _ = (try await(worker)).settings catch unreachable;
    try testing.expectError(error.FileNotFound, rig.tmp.dir.access(io, "strength.read", .{}));
}

test "a waiting lookup goes before reads of the system" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "[00:01.00]a\n" });
    const url = try std.fmt.allocPrint(gpa, "file://{s}/a.flac", .{rig.directory});
    defer gpa.free(url);
    // The writer holds the worker until the other requests wait.
    rig.write = .{ "/bin/sh", "-c", "while [ ! -e \"$0.go\" ]; do sleep 0.01; done", rig.strength };
    const worker = try rig.start();
    defer worker.stop();
    worker.setBlur(2);
    worker.loadSystem();
    try worker.findLyrics(1, .{ .title = "a", .url = url }, .{});
    try rig.tmp.dir.writeFile(io, .{ .sub_path = "strength.go", .data = "" });
    try testing.expectEqual(2, (try await(worker)).blur_written);
    var found = try await(worker);
    defer found.deinit(gpa);
    try testing.expect(found == .lyrics);
    try testing.expect((try await(worker)) == .system);
}

test "without KDE's tools the blur strength is unavailable and a write says so" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const worker = try Worker.start(gpa, io, rig.database, lyrics.lrc.parse, .{
        .config_home = rig.directory,
        .kwin = .{ .read = &.{"/nonexistent/kreadconfig6"}, .write = &.{"/nonexistent/kwriteconfig6"} },
    });
    defer worker.stop();
    worker.setBlur(2);
    try testing.expectEqual(error.FileNotFound, (try await(worker)).save_failed);
    try testing.expectEqual(null, (try await(worker)).system.blur);
}

test "another script converts the song that is playing" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    try rig.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "[00:01.00]我在里面看着软件\n" });
    const url = try std.fmt.allocPrint(gpa, "file://{s}/a.flac", .{rig.directory});
    defer gpa.free(url);
    const track: types.Track = .{ .title = "a", .url = url };
    const worker = try rig.start();
    defer worker.stop();
    const cases = [_]struct { preferences.Script, []const u8 }{
        .{ .system, "我在里面看着软件" },
        .{ .traditional, "我在裡面看著軟件" },
        .{ .as_is, "我在里面看着软件" },
        .{ .simplified, "我在里面看着软件" },
    };
    for (cases, 1..) |case, sequence| {
        try worker.findLyrics(sequence, track, .{ .script = case[0] });
        var result = try await(worker);
        defer result.deinit(gpa);
        try testing.expectEqualStrings(case[1], (try result.lyrics.found).lyrics.lines[0].text);
    }
}

test "a settings file that cannot be written is told once, and again after a write that succeeded" {
    var rig: Rig = undefined;
    try rig.init();
    defer rig.deinit();
    const worker = try rig.start();
    var running = true;
    defer if (running) worker.stop();
    _ = try load(worker);
    // A file where the directory belongs.
    const block: std.Io.Dir.WriteFileOptions = .{ .sub_path = "utadashi", .data = "" };
    try rig.tmp.dir.writeFile(io, block);
    worker.saveSettings(.{});
    try testing.expect((try await(worker)) == .settings_unsaved);
    worker.saveSettings(.{});
    try drained(worker);
    try rig.tmp.dir.deleteFile(io, "utadashi");
    worker.saveSettings(.{});
    try drained(worker);
    try rig.tmp.dir.deleteTree(io, "utadashi");
    try rig.tmp.dir.writeFile(io, block);
    worker.saveSettings(.{});
    // Not taken by `next`, so the end says it.
    running = false;
    try testing.expect(worker.finish());
}

/// Waits until the worker has done what was asked before, which answered nothing.
fn drained(worker: *Worker) !void {
    // A reading of the system is answered after the writes asked for before it.
    worker.loadSystem();
    try testing.expect((try await(worker)) == .system);
}
