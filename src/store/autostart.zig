//! Starting with the session: a desktop file in `autostart` that exists or does not.

const std = @import("std");

/// Below the configuration directory.
pub const file = "autostart/io.github.prep_cook.utadashi.desktop";

pub fn enabled(io: std.Io, path: []const u8) !bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    return true;
}

/// Writes the file, which runs `program`, or removes it.
pub fn set(gpa: std.mem.Allocator, io: std.Io, path: []const u8, program: []const u8, on: bool) !void {
    const cwd = std.Io.Dir.cwd();
    if (!on) return cwd.deleteFile(io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => err,
    };
    const content = try entry(gpa, program);
    defer gpa.free(content);
    var made = try cwd.createFileAtomic(io, path, .{ .make_path = true, .replace = true });
    defer made.deinit(io);
    try made.file.writeStreamingAll(io, content);
    try made.replace(io);
}

/// Has a file that runs another copy of the program run `program`. Without a file nothing
/// is written, and one that a person or a desktop changed stays.
pub fn adopt(gpa: std.mem.Allocator, io: std.Io, path: []const u8, program: []const u8) !void {
    const found = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 16)) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer gpa.free(found);
    if (!std.mem.startsWith(u8, found, before) or !std.mem.endsWith(u8, found, after)) return;
    if (found.len < before.len + after.len) return;
    // A second line would be a key this program did not write, and a quote that is not
    // escaped the start of an argument.
    var previous: u8 = 0;
    for (found[before.len .. found.len - after.len]) |byte| {
        if (byte == '\n' or (byte == '"' and previous != '\\')) return;
        previous = byte;
    }
    const own = try entry(gpa, program);
    defer gpa.free(own);
    if (!std.mem.eql(u8, found, own)) try set(gpa, io, path, program, true);
}

const before = "[Desktop Entry]\nType=Application\nName=utadashi\nIcon=utadashi\nExec=\"";
const after = "\"\n";

/// The caller owns it. `Exec` is quoted as the Desktop Entry Specification asks: an
/// argument in double quotes escapes `"`, `` ` ``, `$` and `\`, the value as a whole
/// then doubles each backslash, and `%` starts a field code.
fn entry(gpa: std.mem.Allocator, program: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const writer = &out.writer;
    try writer.writeAll(before);
    for (program) |byte| switch (byte) {
        '"', '`', '$' => try writer.print("\\\\{c}", .{byte}),
        '\\' => try writer.writeAll("\\\\\\\\"),
        '%' => try writer.writeAll("%%"),
        // A line break would start a key of its own.
        '\n', '\r' => return error.UnusableProgramPath,
        else => try writer.writeByte(byte),
    };
    try writer.writeAll(after);
    return out.toOwnedSlice();
}

const testing = std.testing;

test "the desktop file runs the program and is there or not" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPath(testing.io, &buffer);
    const path = try std.fs.path.join(testing.allocator, &.{ buffer[0..length], file });
    defer testing.allocator.free(path);

    try testing.expect(!try enabled(testing.io, path));
    // Turning off what is off is no failure.
    try set(testing.allocator, testing.io, path, "/usr/bin/utadashi", false);
    try set(testing.allocator, testing.io, path, "/opt/a b/utadashi", true);
    try testing.expect(try enabled(testing.io, path));
    const written = try tmp.dir.readFileAlloc(testing.io, file, testing.allocator, .unlimited);
    defer testing.allocator.free(written);
    try testing.expectEqualStrings(
        "[Desktop Entry]\nType=Application\nName=utadashi\nIcon=utadashi\nExec=\"/opt/a b/utadashi\"\n",
        written,
    );
    try set(testing.allocator, testing.io, path, "/opt/a b/utadashi", false);
    try testing.expect(!try enabled(testing.io, path));
}

test "a file that runs another copy is taken over, one that was changed or is missing is not" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPath(testing.io, &buffer);
    const path = try std.fs.path.join(testing.allocator, &.{ buffer[0..length], file });
    defer testing.allocator.free(path);

    try adopt(testing.allocator, testing.io, path, "/usr/bin/utadashi");
    try testing.expect(!try enabled(testing.io, path));

    for ([_][]const u8{ "/home/a/zig-out/bin/utadashi", "/home/a\"b\\/utadashi" }) |old| {
        try set(testing.allocator, testing.io, path, old, true);
        try adopt(testing.allocator, testing.io, path, "/usr/bin/utadashi");
        try expectContent(tmp.dir, before ++ "/usr/bin/utadashi" ++ after);
    }

    for ([_][]const u8{
        before ++ "/old/utadashi" ++ after ++ "Hidden=true\n",
        before ++ "/old/utadashi\"\nX-KDE-autostart-phase=\"2" ++ after,
        before ++ "/old/utadashi\" show\n",
        before ++ "/old/utadashi\" \"show" ++ after,
        "[Desktop Entry]\nExec=/old/utadashi\n",
        "",
    }) |changed| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = file, .data = changed });
        try adopt(testing.allocator, testing.io, path, "/usr/bin/utadashi");
        try expectContent(tmp.dir, changed);
    }
}

fn expectContent(dir: std.Io.Dir, content: []const u8) !void {
    const written = try dir.readFileAlloc(testing.io, file, testing.allocator, .unlimited);
    defer testing.allocator.free(written);
    try testing.expectEqualStrings(content, written);
}

test "characters the specification reserves are escaped" {
    const content = try entry(testing.allocator, "/a$b\\c%d\"e");
    defer testing.allocator.free(content);
    try testing.expect(std.mem.endsWith(u8, content, "Exec=\"/a\\\\$b\\\\\\\\c%%d\\\\\"e\"\n"));
    try testing.expectError(error.UnusableProgramPath, entry(testing.allocator, "/a\nHidden=true"));
}
