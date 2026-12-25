//! Local files: the lyric file beside an audio file, which is `song.ttml`, else
//! `song.lrc`, for `song.flac`, and a lyric file that a person chose.

const std = @import("std");
const types = @import("types");
const lyrics_formats = @import("lyrics");

/// A lyric file anywhere near this size is not one. The player chose the path, so the read is bounded.
pub const max_bytes = 1 << 20;

pub const Parse = *const fn (gpa: std.mem.Allocator, bytes: []const u8) anyerror!types.Lyrics;

/// Whether a file a person points at can be used as lyrics.
pub const FileState = enum { usable, unreadable, too_large, no_timed_lines };

pub const Reader = struct {
    /// Parses the `.lrc` file.
    parse: Parse,
    /// The thread that may touch files, which is the one that made the reader.
    owner: std.Thread.Id,

    pub fn init(parse: Parse) Reader {
        return .{ .parse = parse, .owner = std.Thread.getCurrentId() };
    }

    /// Null when `url` names no local file or there is no lyric file beside it.
    /// A TTML file that cannot be read or parsed gives way to the LRC file, and so does
    /// one among the `refused` songs, which names a file by its path. The caller owns
    /// the lyrics.
    pub fn find(self: Reader, gpa: std.mem.Allocator, io: std.Io, url: []const u8, refused: []const types.SongId) !?types.Lyrics {
        std.debug.assert(std.Thread.getCurrentId() == self.owner);
        const ttml = load(gpa, io, url, ".ttml", lyrics_formats.payload.parseTtml, refused) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => null,
        };
        return ttml orelse try load(gpa, io, url, ".lrc", self.parse, refused);
    }

    /// The lyrics of the file at `path`, which has to be absolute, null when it does not
    /// exist. The caller owns them.
    pub fn read(self: Reader, gpa: std.mem.Allocator, io: std.Io, path: []const u8) !?types.Lyrics {
        std.debug.assert(std.Thread.getCurrentId() == self.owner);
        if (!std.fs.path.isAbsolute(path) or std.mem.findScalar(u8, path, 0) != null) return error.InvalidPath;
        const bytes = try readRegularFile(gpa, io, path) orelse return null;
        defer gpa.free(bytes);
        const parse = if (std.ascii.endsWithIgnoreCase(path, ".ttml")) lyrics_formats.payload.parseTtml else self.parse;
        return try parse(gpa, bytes);
    }

    pub fn check(self: Reader, gpa: std.mem.Allocator, io: std.Io, path: []const u8) FileState {
        const read_lyrics = self.read(gpa, io, path) catch |err| return switch (err) {
            error.LyricsTooLarge => .too_large,
            error.InvalidUtf8, error.InvalidXml, error.NoTimedLines => .no_timed_lines,
            else => .unreadable,
        };
        var found = read_lyrics orelse return .unreadable;
        found.deinit(gpa);
        return .usable;
    }
};

fn load(gpa: std.mem.Allocator, io: std.Io, url: []const u8, extension: []const u8, parse: Parse, refused: []const types.SongId) !?types.Lyrics {
    const path = try sidecarPath(gpa, url, extension) orelse return null;
    defer gpa.free(path);
    for (refused) |song| {
        if (song.provider == .local and std.mem.eql(u8, song.id, path)) return null;
    }
    const bytes = try readRegularFile(gpa, io, path) orelse return null;
    defer gpa.free(bytes);
    return try parse(gpa, bytes);
}

/// The path a `file:` URL names on this machine, null for any other URL. The caller
/// owns it.
pub fn pathOf(gpa: std.mem.Allocator, url: []const u8) !?[]u8 {
    const rest = std.mem.cutPrefix(u8, url, "file://") orelse return null;
    const slash = std.mem.findScalar(u8, rest, '/') orelse return null;
    // RFC 8089: only an empty or "localhost" authority is this machine. Reading
    // "file://remote.example/x" as "/x" would let a player pick a local file.
    const authority = rest[0..slash];
    if (authority.len > 0 and !std.mem.eql(u8, authority, "localhost")) return null;

    // A literal '?' or '#' in a file name arrives percent-encoded.
    const end = std.mem.findAny(u8, rest, "?#") orelse rest.len;
    const buffer = try gpa.dupe(u8, rest[slash..end]);
    defer gpa.free(buffer);
    const path = std.Uri.percentDecodeInPlace(buffer);
    // "%00" cannot be part of a path.
    if (std.mem.findScalar(u8, path, 0) != null) return null;
    return try gpa.dupe(u8, path);
}

/// The caller owns the path.
fn sidecarPath(gpa: std.mem.Allocator, url: []const u8, extension: []const u8) !?[]u8 {
    const audio = try pathOf(gpa, url) orelse return null;
    defer gpa.free(audio);
    // A directory has no file beside it.
    if (std.mem.endsWith(u8, audio, "/")) return null;
    const stem = audio[0 .. audio.len - std.fs.path.extension(audio).len];
    return try std.mem.concat(gpa, u8, &.{ stem, extension });
}

/// The bytes of a regular file of at most `max_bytes`; null when the file does not
/// exist. The caller owns them.
pub fn readRegularFile(gpa: std.mem.Allocator, io: std.Io, path: []const u8) !?[]u8 {
    const file = try openRegularFile(io, path) orelse return null;
    defer file.close(io);

    // One byte over the limit tells a file that is too large from one that just fits.
    const buffer = try gpa.alloc(u8, max_bytes + 1);
    defer gpa.free(buffer);
    var length: usize = 0;
    while (length < buffer.len) {
        const count = try std.posix.read(file.handle, buffer[length..]);
        if (count == 0) break;
        length += count;
    }
    if (length > max_bytes) return error.LyricsTooLarge;
    return try gpa.dupe(u8, buffer[0..length]);
}

/// Null when the file does not exist. The caller closes it.
pub fn openRegularFile(io: std.Io, path: []const u8) !?std.Io.File {
    // Without NONBLOCK, opening a FIFO waits for a writer that may never come.
    const flags: std.posix.O = .{ .NONBLOCK = true, .NOCTTY = true, .CLOEXEC = true };
    const fd = std.posix.openat(std.posix.AT.FDCWD, path, flags, 0) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    const file: std.Io.File = .{ .handle = fd, .flags = .{ .nonblocking = true } };
    errdefer file.close(io);
    if ((try file.stat(io)).kind != .file) return error.NotRegularFile;
    return file;
}

/// Stands in for the LRC parser: one line holding the whole file.
fn wholeFile(gpa: std.mem.Allocator, bytes: []const u8) anyerror!types.Lyrics {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const lines = try arena.allocator().alloc(types.Line, 1);
    lines[0] = .{ .start = 0, .end = 0, .text = try arena.allocator().dupe(u8, bytes) };
    return .{ .arena = arena.state, .lines = lines };
}

const testing = std.testing;

fn expectPath(url: []const u8, expected: ?[]const u8) !void {
    const path = try sidecarPath(testing.allocator, url, ".lrc");
    defer if (path) |p| testing.allocator.free(p);
    if (expected) |text| {
        try testing.expectEqualStrings(text, path.?);
    } else try testing.expectEqual(null, path);
}

test "a file URL is percent-decoded and takes the lyric extension" {
    try expectPath("file:///music/%E6%AD%8C%20a%23b.flac", "/music/歌 a#b.lrc");
    try expectPath("file://localhost/music/song.flac", "/music/song.lrc");
    try expectPath("file:///music/v1.2/song", "/music/v1.2/song.lrc");
    try expectPath("file:///music/song.flac?v=1.2#t=2", "/music/song.lrc");
}

test "only a local file has a lyric file beside it" {
    try expectPath("file://remote.example/etc/song.flac", null);
    try expectPath("https://example.com/song.flac", null);
    try expectPath("", null);
    try expectPath("file://", null);
    try expectPath("file:///", null);
    try expectPath("file:///music/", null);
    try expectPath("file:///music/a%00b.flac", null);
}

test "the limit is read whole, one byte more is refused" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var directory: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPath(io, &directory);
    const url = try std.fmt.allocPrint(gpa, "file://{s}/song.flac", .{directory[0..length]});
    defer gpa.free(url);
    const reader: Reader = .init(wholeFile);

    try testing.expectEqual(null, try reader.find(gpa, io, url, &.{}));

    const content = try gpa.alloc(u8, max_bytes + 1);
    defer gpa.free(content);
    @memset(content, 'a');
    try tmp.dir.writeFile(io, .{ .sub_path = "song.lrc", .data = content[0..max_bytes] });
    var lyrics = (try reader.find(gpa, io, url, &.{})).?;
    defer lyrics.deinit(gpa);
    try testing.expectEqual(max_bytes, lyrics.lines[0].text.len);

    try tmp.dir.writeFile(io, .{ .sub_path = "song.lrc", .data = content });
    try testing.expectError(error.LyricsTooLarge, reader.find(gpa, io, url, &.{}));
}

fn findAndFree(gpa: std.mem.Allocator, url: []const u8) !void {
    const reader: Reader = .init(wholeFile);
    var lyrics = (try reader.find(gpa, testing.io, url, &.{})).?;
    lyrics.deinit(gpa);
}

fn expectFound(url: []const u8, expected: ?[]const u8) !void {
    const reader: Reader = .init(wholeFile);
    var found = try reader.find(testing.allocator, testing.io, url, &.{});
    defer if (found) |*lyrics| lyrics.deinit(testing.allocator);
    if (expected) |text| {
        try testing.expectEqualStrings(text, found.?.lines[0].text);
    } else try testing.expectEqual(null, found);
}

test "a file a person points at is usable, or it is said why not" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var directory: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPath(io, &directory);
    const large = try gpa.alloc(u8, max_bytes + 1);
    defer gpa.free(large);
    @memset(large, 'a');
    const ttml = "<tt><body><p begin=\"1\" end=\"2\">words</p></body></tt>";
    const reader: Reader = .init(lyrics_formats.payload.parseLrc);
    for ([_]struct { []const u8, []const u8, FileState }{
        .{ "credits.lrc", "[00:01.00]词：阿岚", .no_timed_lines },
        .{ "credits.ttml", "<tt><body><p begin=\"1\" end=\"2\">曲：小舟</p></body></tt>", .no_timed_lines },
        .{ "a.lrc", "[00:01.00]a", .usable },
        .{ "a.TTML", ttml, .usable },
        .{ "b.lrc", ttml, .no_timed_lines },
        .{ "b.ttml", "<tt>broken", .no_timed_lines },
        .{ "c.txt", "a\nb\n", .no_timed_lines },
        .{ "d.lrc", large, .too_large },
    }) |case| {
        const name, const data, const expected = case;
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = data });
        const path = try std.fs.path.join(gpa, &.{ directory[0..length], name });
        defer gpa.free(path);
        try testing.expectEqual(expected, reader.check(gpa, io, path));
    }
    const missing = try std.fs.path.join(gpa, &.{ directory[0..length], "missing" });
    defer gpa.free(missing);
    for ([_][]const u8{ missing, directory[0..length], "a.lrc", "", "/a\x00b" }) |path| {
        try testing.expectEqual(.unreadable, reader.check(gpa, io, path));
    }
}

test "TTML comes first, and the LRC stands in for one that cannot be used" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var directory: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPath(io, &directory);
    const url = try std.fmt.allocPrint(gpa, "file://{s}/song.flac", .{directory[0..length]});
    defer gpa.free(url);
    const ttml = "<tt><body><p begin=\"1\" end=\"2\">words</p></body></tt>";

    try tmp.dir.writeFile(io, .{ .sub_path = "song.ttml", .data = ttml });
    try expectFound(url, "words");
    try tmp.dir.writeFile(io, .{ .sub_path = "song.lrc", .data = "lines" });
    try expectFound(url, "words");
    // Running out of memory is not a bad file: it must not fall back.
    try testing.checkAllAllocationFailures(gpa, findAndFree, .{url});

    try tmp.dir.writeFile(io, .{ .sub_path = "song.ttml", .data = "<tt>broken" });
    try expectFound(url, "lines");
    try tmp.dir.deleteFile(io, "song.ttml");
    try tmp.dir.createDir(io, "song.ttml", .default_dir);
    try expectFound(url, "lines");
    try tmp.dir.deleteFile(io, "song.lrc");
    try expectFound(url, null);
}
