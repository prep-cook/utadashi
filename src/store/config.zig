//! The settings file, `$XDG_CONFIG_HOME/utadashi/config.json`, and where the
//! configuration directory is.

const std = @import("std");
const preferences = @import("preferences");

const Settings = preferences.Settings;

/// Reads a regular file under the size limit of lyric files; null when there is none.
pub const Read = *const fn (gpa: std.mem.Allocator, io: std.Io, path: []const u8) anyerror!?[]u8;

/// `$XDG_CONFIG_HOME`, or `~/.config`. The caller owns the path.
pub fn configHome(gpa: std.mem.Allocator, config_home: ?[]const u8, home: []const u8) ![]u8 {
    // The XDG spec ignores a value that is unset, empty or relative.
    if (config_home) |base| {
        if (std.fs.path.isAbsolute(base)) return gpa.dupe(u8, base);
    }
    return std.fs.path.join(gpa, &.{ home, ".config" });
}

pub const ConfigFile = struct {
    path: []const u8,
    /// What the next save does with the file that is there, as the last load found it:
    /// replaces it, keeps it as `.bad` first because it is damaged, or leaves it alone
    /// because it was not read.
    there: enum { good, damaged, unread } = .good,

    /// The defaults when there is no file, and in place of each setting that cannot be used,
    /// such as one of a later version. An error means the whole file was not taken.
    pub fn load(self: *ConfigFile, gpa: std.mem.Allocator, io: std.Io, read: Read) !Settings {
        const found = read(gpa, io, self.path) catch |err| {
            // A file over the limit was read as far as it takes to know that.
            self.there = if (err == error.LyricsTooLarge) .damaged else .unread;
            return err;
        };
        const bytes = found orelse return .{};
        defer gpa.free(bytes);
        var settings: Settings = .{};
        const whole = take(gpa, bytes, &settings) catch |err| {
            self.there = if (err == error.OutOfMemory) .unread else .damaged;
            return err;
        };
        self.there = if (whole) .good else .damaged;
        return settings;
    }

    /// Whether every setting in the file was taken.
    fn take(gpa: std.mem.Allocator, bytes: []const u8, settings: *Settings) !bool {
        const parsed = try std.json.parseFromSlice(std.json.Value, gpa, bytes, .{});
        defer parsed.deinit();
        if (parsed.value != .object) return error.UnexpectedToken;
        var whole = true;
        var fields = parsed.value.object.iterator();
        while (fields.next()) |field| {
            takeOne(parsed.arena.allocator(), field.key_ptr.*, field.value_ptr.*, settings) catch |err| {
                if (err == error.OutOfMemory) return err;
                std.log.warn("setting {s} not taken: {t}", .{ field.key_ptr.*, err });
                whole = false;
            };
        }
        return whole;
    }

    fn takeOne(arena: std.mem.Allocator, name: []const u8, value: std.json.Value, settings: *Settings) !void {
        var changed = settings.*;
        inline for (comptime std.meta.fieldNames(Settings)) |field| {
            if (std.mem.eql(u8, name, field)) {
                const Value = @FieldType(Settings, field);
                @field(changed, field) = if (Value == preferences.Sources)
                    // The file may be older than one of the sources.
                    try preferences.completeSources(try std.json.parseFromValueLeaky([]const preferences.Source, arena, value, .{}))
                else
                    try std.json.parseFromValueLeaky(Value, arena, value, .{});
                if (!changed.valid()) return error.OutOfRange;
                settings.* = changed;
                return;
            }
        }
        return error.UnknownField;
    }

    /// Replaces the file atomically, creating its directory when needed.
    /// `SettingsNotRead`: the file there was not read, and stays.
    pub fn save(self: *ConfigFile, gpa: std.mem.Allocator, io: std.Io, settings: Settings) !void {
        if (self.there == .unread) return error.SettingsNotRead;
        const bytes = try std.json.Stringify.valueAlloc(gpa, settings, .{ .whitespace = .indent_2 });
        defer gpa.free(bytes);
        const cwd = std.Io.Dir.cwd();
        var file = try cwd.createFileAtomic(io, self.path, .{ .make_path = true, .replace = true });
        defer file.deinit(io);
        try file.file.writeStreamingAll(io, bytes);
        try file.file.sync(io);
        // Only now that the new file is complete: a failure above leaves the old one.
        if (self.there == .damaged) {
            const kept = try std.mem.concat(gpa, u8, &.{ self.path, ".bad" });
            defer gpa.free(kept);
            cwd.rename(self.path, cwd, kept, io) catch |err| switch (err) {
                error.FileNotFound => {},
                else => return err,
            };
        }
        try file.replace(io);
        self.there = .good;
    }
};

const testing = std.testing;
const test_io = testing.io;
const test_gpa = testing.allocator;

fn readAll(allocator: std.mem.Allocator, _: std.Io, path: []const u8) anyerror!?[]u8 {
    return std.Io.Dir.cwd().readFileAlloc(test_io, path, allocator, .limited(1 << 20)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => err,
    };
}

const Directory = struct {
    tmp: std.testing.TmpDir,
    path: []u8,

    fn init() !Directory {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const length = try tmp.dir.realPath(test_io, &buffer);
        const path = try std.fs.path.join(test_gpa, &.{ buffer[0..length], "utadashi", "config.json" });
        return .{ .tmp = tmp, .path = path };
    }

    fn deinit(self: *Directory) void {
        test_gpa.free(self.path);
        self.tmp.cleanup();
    }

    fn write(self: *Directory, content: []const u8) !void {
        try self.tmp.dir.createDirPath(test_io, "utadashi");
        try self.tmp.dir.writeFile(test_io, .{ .sub_path = "utadashi/config.json", .data = content });
    }

    fn expectFile(self: *Directory, name: []const u8, content: []const u8) !void {
        const found = try self.tmp.dir.readFileAlloc(test_io, name, test_gpa, .unlimited);
        defer test_gpa.free(found);
        try testing.expectEqualStrings(content, found);
    }
};

test "the configuration lives under XDG_CONFIG_HOME, or under home without an absolute one" {
    for ([_][2]?[]const u8{ .{ "/conf", "/conf" }, .{ null, "/home/a/.config" }, .{ "", "/home/a/.config" }, .{ "relative", "/home/a/.config" } }) |case| {
        const path = try configHome(test_gpa, case[0], "/home/a");
        defer test_gpa.free(path);
        try testing.expectEqualStrings(case[1].?, path);
    }
}

test "every field comes back from the file" {
    var directory: Directory = try .init();
    defer directory.deinit();
    const written: Settings = .{
        .font = try .from("Noto \"Sans\" 繁"),
        .size = 57,
        .accent = 0x010203,
        .text = 0x040506,
        .background = 0x070809,
        .material = .clear,
        .opacity = 0.25,
        .radius = 0,
        .width = 0.25,
        .fixed_width = true,
        .translation = false,
        .script = .as_is,
        .sources = .{ .{ .provider = .lrclib }, .{ .provider = .netease, .enabled = false }, .{ .provider = .qqmusic, .enabled = false }, .{ .provider = .kugou } },
        .language = .zh_cn,
        .overall_shift = -1200,
    };
    var file: ConfigFile = .{ .path = directory.path };
    try file.save(test_gpa, test_io, written);
    try testing.expectEqualDeep(written, try file.load(test_gpa, test_io, readAll));
}

test "a setting the file does not name is the default" {
    var directory: Directory = try .init();
    defer directory.deinit();
    try directory.write("{\"size\": 50}");
    var file: ConfigFile = .{ .path = directory.path };
    try testing.expectEqualDeep(Settings{ .size = 50 }, try file.load(test_gpa, test_io, readAll));
    try testing.expectEqual(0.55, (Settings{}).radius);
}

test "the overall shift is 0 in a file without it, and taken only within its range" {
    var directory: Directory = try .init();
    defer directory.deinit();
    var file: ConfigFile = .{ .path = directory.path };
    try directory.write("{\"size\": 50}");
    try testing.expectEqual(0, (try file.load(test_gpa, test_io, readAll)).overall_shift);
    try directory.write("{\"overall_shift\": -5000}");
    try testing.expectEqual(-5000, (try file.load(test_gpa, test_io, readAll)).overall_shift);
    for ([_][]const u8{ "{\"overall_shift\": 5001}", "{\"overall_shift\": -5001}" }) |content| {
        try directory.write(content);
        try testing.expectEqual(0, (try file.load(test_gpa, test_io, readAll)).overall_shift);
        try testing.expectEqual(.damaged, file.there);
    }
    // A good file in its place is not kept as a damaged one.
    try directory.write("{}");
    _ = try file.load(test_gpa, test_io, readAll);
    try testing.expectEqual(.good, file.there);
}

test "a file older than QQ Music gets it switched on, and keeps everything else" {
    var directory: Directory = try .init();
    defer directory.deinit();
    // As the version before wrote it, with nothing at its default.
    try directory.write(
        \\{"font": "LXGW Bright", "size": 63, "accent": 16777215, "text": 10790058, "background": 1842206,
        \\ "material": "clear", "opacity": 0.6499999761581421, "radius": 0.7300000190734863, "width": 0.5,
        \\ "fixed_width": true, "translation": false, "context": true, "script": "simplified", "sources": [
        \\ {"provider": "kugou", "enabled": false}, {"provider": "netease", "enabled": true},
        \\ {"provider": "lrclib", "enabled": false}], "language": "zh_tw"}
    );
    var file: ConfigFile = .{ .path = directory.path };
    try testing.expectEqualDeep(Settings{
        .font = try .from("LXGW Bright"),
        .size = 63,
        .accent = 0xffffff,
        .text = 0xa4a4aa,
        .background = 0x1c1c1e,
        .material = .clear,
        .opacity = 0.65,
        .radius = 0.73,
        .width = 0.5,
        .fixed_width = true,
        .translation = false,
        .context = true,
        .script = .simplified,
        .sources = .{
            .{ .provider = .kugou, .enabled = false },
            .{ .provider = .netease },
            .{ .provider = .qqmusic },
            .{ .provider = .lrclib, .enabled = false },
        },
        .language = .zh_tw,
    }, try file.load(test_gpa, test_io, readAll));
    try testing.expectEqual(.good, file.there);
}

test "no file gives the defaults and nothing to keep" {
    var directory: Directory = try .init();
    defer directory.deinit();
    var file: ConfigFile = .{ .path = directory.path };
    try testing.expectEqualDeep(Settings{}, try file.load(test_gpa, test_io, readAll));
    try testing.expectEqual(.good, file.there);
}

test "a broken file is not taken, and is kept when a new one is written" {
    for ([_][]const u8{ "{\"size\": 40", "[]", "{\"size\": 40, \"size\": 50}" }) |content| {
        var directory: Directory = try .init();
        defer directory.deinit();
        try directory.write(content);
        var file: ConfigFile = .{ .path = directory.path };
        if (file.load(test_gpa, test_io, readAll)) |_| return error.TestUnexpectedResult else |_| {}
        // Loading leaves it where it was.
        try directory.expectFile("utadashi/config.json", content);
        try expectKept(&directory, &file, content);
    }
}

test "a setting that cannot be used costs only itself, and the file is kept" {
    for ([_][]const u8{
        "\"accent\": 16777216",
        "\"opacity\": 2",
        "\"radius\": 1.5",
        "\"width\": 0.95",
        "\"width\": 0.05",
        "\"font\": \"\"",
        "\"material\": \"unheard\"",
        "\"sources\": [{\"provider\":\"netease\"},{\"provider\":\"netease\"},{\"provider\":\"lrclib\"}]",
        "\"sources\": [{\"provider\":\"unheard\"}]",
        "\"sources\": {}",
        // As a later version may write it.
        "\"colour\": 1",
    }) |unusable| {
        var directory: Directory = try .init();
        defer directory.deinit();
        const content = try std.mem.concat(test_gpa, u8, &.{ "{\"size\": 48, ", unusable, ", \"language\": \"zh_tw\"}" });
        defer test_gpa.free(content);
        try directory.write(content);
        var file: ConfigFile = .{ .path = directory.path };
        try testing.expectEqualDeep(Settings{ .size = 48, .language = .zh_tw }, try file.load(test_gpa, test_io, readAll));
        try directory.expectFile("utadashi/config.json", content);
        try expectKept(&directory, &file, content);
    }
}

fn expectKept(directory: *Directory, file: *ConfigFile, content: []const u8) !void {
    try file.save(test_gpa, test_io, .{ .size = 50 });
    try directory.expectFile("utadashi/config.json.bad", content);
    try testing.expectEqual(50, (try file.load(test_gpa, test_io, readAll)).size);
    // Only the first is kept: the next save does not put a good file over it.
    try file.save(test_gpa, test_io, .{ .size = 51 });
    try directory.expectFile("utadashi/config.json.bad", content);
}

fn refuseRead(_: std.mem.Allocator, _: std.Io, _: []const u8) anyerror!?[]u8 {
    return error.AccessDenied;
}

fn tooLarge(_: std.mem.Allocator, _: std.Io, _: []const u8) anyerror!?[]u8 {
    return error.LyricsTooLarge;
}

test "a file that could not be read is neither moved nor replaced, one over the limit is kept" {
    var directory: Directory = try .init();
    defer directory.deinit();
    const content = "{\"size\": 40}";
    try directory.write(content);
    var file: ConfigFile = .{ .path = directory.path };
    try testing.expectError(error.AccessDenied, file.load(test_gpa, test_io, refuseRead));
    try testing.expectError(error.SettingsNotRead, file.save(test_gpa, test_io, .{ .size = 50 }));
    try directory.expectFile("utadashi/config.json", content);
    try testing.expectError(error.FileNotFound, directory.tmp.dir.access(test_io, "utadashi/config.json.bad", .{}));

    try testing.expectError(error.LyricsTooLarge, file.load(test_gpa, test_io, tooLarge));
    try file.save(test_gpa, test_io, .{ .size = 50 });
    try directory.expectFile("utadashi/config.json.bad", content);
}

test "a damaged file stays in place when its replacement cannot be written" {
    var directory: Directory = try .init();
    defer directory.deinit();
    try directory.write("{");
    var file: ConfigFile = .{ .path = directory.path };
    try testing.expectError(error.UnexpectedEndOfInput, file.load(test_gpa, test_io, readAll));
    // No file may grow: the write of the new one fails, as on a full disk.
    const posix = std.posix;
    var former: posix.Sigaction = undefined;
    posix.sigaction(.XFSZ, &.{ .handler = .{ .handler = posix.SIG.IGN }, .mask = posix.sigemptyset(), .flags = 0 }, &former);
    defer posix.sigaction(.XFSZ, &former, null);
    const limit = try posix.getrlimit(.FSIZE);
    try posix.setrlimit(.FSIZE, .{ .cur = 0, .max = limit.max });
    const saved = file.save(test_gpa, test_io, .{ .size = 50 });
    try posix.setrlimit(.FSIZE, limit);
    try testing.expectError(error.FileTooBig, saved);
    try directory.expectFile("utadashi/config.json", "{");
}
