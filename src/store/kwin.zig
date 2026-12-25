//! KWin's blur strength, which is KWin's own setting for the whole desktop: key
//! `BlurStrength`, 1 to 15, default 15, in group `Effect-blur` of `kwinrc` (KWin
//! 6.8, src/plugins/blur/blur.kcfg and blur_config.ui). The effect reads it again
//! when told to over D-Bus, which `control` does.

const std = @import("std");

pub const weakest = 1;
pub const strongest = 15;

/// The commands that read and write KDE configuration, which tests replace.
pub const Tools = struct {
    read: []const []const u8 = &.{"kreadconfig6"},
    write: []const []const u8 = &.{"kwriteconfig6"},
};

const file_args = [_][]const u8{ "--file", "kwinrc", "--group", "Effect-blur", "--key", "BlurStrength" };
/// How long a tool is given.
const timeout: std.Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } };

pub fn read(gpa: std.mem.Allocator, io: std.Io, tools: Tools) !u8 {
    const output = try run(gpa, io, tools.read, &.{ "--default", std.fmt.comptimePrint("{d}", .{strongest}) });
    defer gpa.free(output);
    const value = try std.fmt.parseInt(i64, std.mem.trim(u8, output, " \t\r\n"), 10);
    // Anyone may have written the file.
    return @intCast(std.math.clamp(value, weakest, strongest));
}

pub fn write(gpa: std.mem.Allocator, io: std.Io, tools: Tools, strength: u8) !void {
    std.debug.assert(strength >= weakest and strength <= strongest);
    var buffer: [3]u8 = undefined;
    const value = std.fmt.bufPrint(&buffer, "{d}", .{strength}) catch unreachable;
    gpa.free(try run(gpa, io, tools.write, &.{value}));
}

/// The standard output of `tool` with the arguments that name the key, then `more`.
fn run(gpa: std.mem.Allocator, io: std.Io, tool: []const []const u8, more: []const []const u8) ![]u8 {
    const argv = try std.mem.concat(gpa, []const u8, &.{ tool, &file_args, more });
    defer gpa.free(argv);
    const result = try std.process.run(gpa, io, .{
        .argv = argv,
        .stdout_limit = .limited(256),
        .stderr_limit = .limited(4096),
        .timeout = timeout,
    });
    defer gpa.free(result.stderr);
    errdefer gpa.free(result.stdout);
    if (result.term != .exited or result.term.exited != 0) return error.ToolFailed;
    return result.stdout;
}

const testing = std.testing;

/// Stands in for both tools: keeps its arguments, then answers as `body` does.
fn fake(comptime body: []const u8, out: []const u8) [4][]const u8 {
    return .{ "/bin/sh", "-c", "out=$0; printf '%s\\n' \"$@\" > \"$out\"; " ++ body, out };
}

test "the strength is read and written under KWin's own group and key" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPath(testing.io, &buffer);
    const out = try std.fs.path.join(testing.allocator, &.{ buffer[0..length], "args" });
    defer testing.allocator.free(out);

    const reads = fake("echo 7", out);
    try testing.expectEqual(7, try read(testing.allocator, testing.io, .{ .read = &reads }));
    try expectArgs(tmp.dir, "--file\nkwinrc\n--group\nEffect-blur\n--key\nBlurStrength\n--default\n15\n");
    const writes = fake("true", out);
    try write(testing.allocator, testing.io, .{ .write = &writes }, 3);
    try expectArgs(tmp.dir, "--file\nkwinrc\n--group\nEffect-blur\n--key\nBlurStrength\n3\n");

    const high = fake("echo 99", out);
    try testing.expectEqual(15, try read(testing.allocator, testing.io, .{ .read = &high }));
    const failing = fake("exit 1", out);
    try testing.expectError(error.ToolFailed, read(testing.allocator, testing.io, .{ .read = &failing }));
    try testing.expectError(error.FileNotFound, write(testing.allocator, testing.io, .{ .write = &.{"/nonexistent/kwriteconfig6"} }, 3));
}

fn expectArgs(directory: std.Io.Dir, expected: []const u8) !void {
    const found = try directory.readFileAlloc(testing.io, "args", testing.allocator, .unlimited);
    defer testing.allocator.free(found);
    try testing.expectEqualStrings(expected, found);
}
