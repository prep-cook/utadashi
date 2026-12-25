//! The desktop's wallpaper, found where Plasma keeps it.

const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const loading = @import("loading.zig");
const Io = std.Io;

const settings_file = "plasma-org.kde.plasma.desktop-appletsrc";
/// Plasma's wallpaper plugin for a picture. The others show no single one.
const picture_plugin = "org.kde.image";

/// The value that names the wallpaper of the first screen in the text of Plasma's settings,
/// or null when that desktop shows no picture. Borrowed from `text`.
fn chosen(text: []const u8) ?[]const u8 {
    var first: ?struct { id: []const u8, screen: u32, plugin: []const u8 } = null;
    var groups = std.mem.tokenizeSequence(u8, text, "\n[");
    while (groups.next()) |group| {
        const id, const rest = containmentOf(group) orelse continue;
        // Panels have another form.
        if (rest[0] == '[' or !std.mem.eql(u8, valueOf(rest, "formfactor"), "0")) continue;
        // -1 is a desktop that no screen shows.
        const screen = std.fmt.parseInt(u32, valueOf(rest, "lastScreen"), theme.decimal) catch std.math.maxInt(u32);
        if (first == null or screen < first.?.screen) first = .{ .id = id, .screen = screen, .plugin = valueOf(rest, "wallpaperplugin") };
    }
    const desktop = first orelse return null;
    if (!std.mem.eql(u8, desktop.plugin, picture_plugin)) return null;
    groups.reset();
    while (groups.next()) |group| {
        const id, const rest = containmentOf(group) orelse continue;
        if (!std.mem.eql(u8, id, desktop.id) or !std.mem.startsWith(u8, rest, "[Wallpaper][" ++ picture_plugin ++ "][General]\n")) continue;
        const image = valueOf(rest, "Image");
        return if (image.len > 0) image else null;
    }
    return null;
}

/// The number of a containment, and what follows it in a group such as "Containments][1][General]".
fn containmentOf(group: []const u8) ?struct { []const u8, []const u8 } {
    const start = std.mem.cutPrefix(u8, std.mem.trimStart(u8, group, "["), "Containments][") orelse return null;
    const id, const rest = std.mem.cutScalar(u8, start, ']') orelse return null;
    return if (rest.len > 0) .{ id, rest } else null;
}

fn valueOf(group: []const u8, key: []const u8) []const u8 {
    var lines = std.mem.tokenizeScalar(u8, group, '\n');
    while (lines.next()) |line| {
        const name, const value = std.mem.cutScalar(u8, line, '=') orelse continue;
        if (std.mem.eql(u8, name, key)) return value;
    }
    return "";
}

/// The path in a value: an absolute path or a "file:" address.
fn pathOf(arena: std.mem.Allocator, value: []const u8) !?[]const u8 {
    if (value[0] == '/') return value;
    const scheme = "file:";
    if (!std.mem.startsWith(u8, value, scheme)) return null;
    var rest = value[scheme.len..];
    // After "//" comes a host, which is this computer.
    if (std.mem.startsWith(u8, rest, "//")) {
        const slash = std.mem.findScalarPos(u8, rest, 2, '/') orelse return null;
        rest = rest[slash..];
    }
    if (rest.len == 0 or rest[0] != '/') return null;
    return std.Uri.percentDecodeInPlace(try arena.dupe(u8, rest));
}

/// The largest picture of a wallpaper package, whose files are named by their sizes.
fn ofPackage(io: Io, arena: std.mem.Allocator, package: []const u8) !?[]const u8 {
    const folder = try std.fs.path.join(arena, &.{ package, "contents/images" });
    var directory = Io.Dir.cwd().openDir(io, folder, .{ .iterate = true }) catch return null;
    defer directory.close(io);
    var best: ?[]const u8 = null;
    var most: u64 = 0;
    var files = directory.iterate();
    while (try files.next(io)) |file| {
        const size = std.fs.path.stem(file.name);
        const extension = std.fs.path.extension(file.name);
        const known = for ([_][]const u8{ ".png", ".jpg", ".jpeg" }) |one| {
            if (std.ascii.eqlIgnoreCase(one, extension)) break true;
        } else false;
        if (!known) continue;
        const width, const height = std.mem.cutScalar(u8, size, 'x') orelse continue;
        const pixels = @as(u64, std.fmt.parseInt(u32, width, theme.decimal) catch continue) * (std.fmt.parseInt(u32, height, theme.decimal) catch continue);
        if (pixels <= most) continue;
        most = pixels;
        best = try std.fs.path.join(arena, &.{ folder, file.name });
    }
    return best;
}

/// The picture that Plasma, whose settings are in `config`, shows on the first screen, no
/// larger than `theme.wallpaper_side`. Null when there is none that can be shown. The caller
/// frees it.
pub fn read(io: Io, gpa: std.mem.Allocator, config: []const u8) !?ui.DecodedImage {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try loading.bytesOf(io, arena, try std.fs.path.join(arena, &.{ config, settings_file }), theme.wallpaper_bytes) orelse return null;
    const value = chosen(text) orelse return null;
    var path = try pathOf(arena, value) orelse return null;
    const stat = Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    if (stat.kind == .directory) path = try ofPackage(io, arena, path) orelse return null;
    return loading.picture(io, gpa, path, theme.wallpaper_bytes, theme.wallpaper_side);
}

const testing = std.testing;

/// Two pixels, the smallest PNG that is not square.
const png = @embedFile("testdata/two.png");

const Desktop = struct {
    tmp: testing.TmpDir,
    arena: std.heap.ArenaAllocator,
    path: []const u8,

    fn init() !Desktop {
        const tmp = testing.tmpDir(.{});
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer arena.deinit();
        return .{ .tmp = tmp, .path = try tmp.dir.realPathFileAlloc(testing.io, ".", arena.allocator()), .arena = arena };
    }

    fn deinit(self: *Desktop) void {
        self.arena.deinit();
        self.tmp.cleanup();
    }

    /// Whether a wallpaper is shown when the settings have `format`, with the folder for "{s}".
    fn shows(self: *Desktop, comptime format: []const u8) !bool {
        return self.showsValue(try std.fmt.allocPrint(self.arena.allocator(), format, .{self.path}));
    }

    fn showsValue(self: *Desktop, value: []const u8) !bool {
        const text = try std.fmt.allocPrint(self.arena.allocator(),
            \\[Containments][1]
            \\formfactor=0
            \\lastScreen=0
            \\wallpaperplugin=org.kde.image
            \\
            \\[Containments][1][Wallpaper][org.kde.image][General]
            \\Image={s}
            \\
        , .{value});
        try self.write(settings_file, text);
        const found = try read(testing.io, testing.allocator, self.path) orelse return false;
        defer found.deinit(testing.allocator);
        return found.w == 2 and found.h == 1;
    }

    fn write(self: *Desktop, name: []const u8, bytes: []const u8) !void {
        try self.tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = bytes });
    }
};

test "a path, a file address and a package are found, and nothing else" {
    var d: Desktop = try .init();
    defer d.deinit();
    try testing.expectEqual(null, try read(testing.io, testing.allocator, d.path));
    try d.write("a b.png", png);
    try d.write("text.png", "no picture");
    try d.tmp.dir.createDirPath(testing.io, "package/contents/images");
    try d.write("package/contents/images/2x1.png", png);
    try d.write("package/contents/images/1x1.png", "a smaller one");
    try d.write("package/contents/images/9x9.webp", "a kind that is not decoded");
    try d.tmp.dir.createDirPath(testing.io, "folder");
    try testing.expect(try d.shows("{s}/a b.png"));
    try testing.expect(try d.shows("file://{s}/a%20b.png"));
    try testing.expect(try d.shows("file://{s}/a b.png"));
    try testing.expect(try d.shows("file:{s}/a%20b.png"));
    try testing.expect(try d.shows("file://localhost{s}/a%20b.png"));
    try testing.expect(try d.shows("file://{s}/package/"));
    try testing.expect(!try d.shows("{s}/a%20b.png"));
    try testing.expect(!try d.shows("https://example.org{s}/a%20b.png"));
    try testing.expect(!try d.showsValue("file:"));
    try testing.expect(!try d.shows("{s}/missing.png"));
    try testing.expect(!try d.shows("{s}/text.png"));
    try testing.expect(!try d.shows("{s}/folder"));
    // Reading a pipe that nobody writes to would never end.
    const pipe = try std.fs.path.joinZ(d.arena.allocator(), &.{ d.path, "pipe.png" });
    try testing.expectEqual(0, std.os.linux.mknod(pipe, std.os.linux.S.IFIFO | 0o600, 0));
    try testing.expect(!try d.shows("{s}/pipe.png"));
}

test "a picture with too many pixels is not decoded" {
    var d: Desktop = try .init();
    defer d.deinit();
    var huge = png.*;
    // The width and the height, and the checksum of their chunk.
    std.mem.writeInt(u32, huge[16..20], 100_000, .big);
    std.mem.writeInt(u32, huge[20..24], 100_000, .big);
    std.mem.writeInt(u32, huge[29..33], std.hash.Crc32.hash(huge[12..29]), .big);
    try d.write("huge.png", &huge);
    try testing.expect(!try d.shows("{s}/huge.png"));
}

test "the wallpaper is the first screen's, and only when it is a picture" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const desktop = "[Containments][{d}]\nformfactor={d}\nlastScreen={d}\nwallpaperplugin={s}\n[Containments][{d}][Wallpaper][org.kde.image][General]\nImage={s}\n";
    const picture = "org.kde.image";
    const second = try std.fmt.allocPrint(arena, desktop, .{ 30, 0, 1, picture, 30, "/second" });
    const panel = try std.fmt.allocPrint(arena, desktop, .{ 2, 2, 0, picture, 2, "/panel" });
    const first = try std.fmt.allocPrint(arena, desktop, .{ 1, 0, 0, picture, 1, "/first" });
    const plain = try std.fmt.allocPrint(arena, desktop, .{ 1, 0, 0, "org.kde.color", 1, "/old" });
    const all = try std.mem.concat(arena, u8, &.{ second, panel, first });
    try testing.expectEqualStrings("/first", chosen(all).?);
    try testing.expectEqualStrings("/first", chosen(try std.mem.concat(arena, u8, &.{ first, second })).?);
    try testing.expectEqualStrings("/second", chosen(second).?);
    try testing.expectEqual(null, chosen(panel));
    try testing.expectEqual(null, chosen(try std.mem.concat(arena, u8, &.{ second, plain })));
    try testing.expectEqual(null, chosen("[Containments]\n[\nImage=/x\n[Containments][1\nImage=/x\n"));
}
