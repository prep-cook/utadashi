//! The picture a player names for a song, as a file that a window can read. Nothing
//! here looks into the picture.

const std = @import("std");
const http = @import("http.zig");
const local = @import("local.zig");

const max_bytes = http.max_cover_bytes;

/// Below XDG_RUNTIME_DIR, which only its owner can enter.
const directory_name = "utadashi-cover";

/// Keeps at most one file, that of the newest cover that was not a file already.
pub const Covers = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// Owned. Not absolute when XDG_RUNTIME_DIR is not set.
    directory: []const u8,
    /// Counts the files, so that a new cover never has the name of the one before.
    count: u32 = 0,
    /// The path of the file kept, owned.
    kept: ?[]const u8 = null,
    /// The directory is there, and holds nothing of an earlier run.
    ready: bool = false,

    /// `runtime_dir` is XDG_RUNTIME_DIR, empty when it is not set.
    pub fn init(gpa: std.mem.Allocator, io: std.Io, runtime_dir: []const u8) !Covers {
        return .{ .gpa = gpa, .io = io, .directory = try std.fs.path.join(gpa, &.{ runtime_dir, directory_name }) };
    }

    pub fn deinit(self: *Covers) void {
        self.drop();
        if (self.ready) std.Io.Dir.deleteDirAbsolute(self.io, self.directory) catch |err| {
            std.log.warn("directory of the cover not removed: {t}", .{err});
        };
        self.gpa.free(self.directory);
    }

    /// The path of the picture at `url`, which the caller owns. It lasts until the next
    /// call or `deinit`. The file of the call before is removed whatever comes of this one.
    pub fn get(self: *Covers, network: http.Fetcher, url: [:0]const u8) ![]u8 {
        self.drop();
        if (std.mem.startsWith(u8, url, "file:")) return self.localFile(url);
        const picture = if (std.mem.cutPrefix(u8, url, "data:")) |data|
            try decoded(self.gpa, data)
        else if (std.mem.startsWith(u8, url, "http://") or std.mem.startsWith(u8, url, "https://"))
            try network.fetch(self.gpa, .{ .url = url, .purpose = .cover })
        else
            return error.UnknownScheme;
        defer self.gpa.free(picture);
        return self.keep(picture);
    }

    fn localFile(self: *Covers, url: []const u8) ![]u8 {
        const path = try local.pathOf(self.gpa, url) orelse return error.NotLocal;
        errdefer self.gpa.free(path);
        // Opened, not only looked at, which tells whether it can be read.
        const file = try local.openRegularFile(self.io, path) orelse return error.FileNotFound;
        defer file.close(self.io);
        if ((try file.stat(self.io)).size > max_bytes) return error.TooLarge;
        return path;
    }

    fn keep(self: *Covers, picture: []const u8) ![]u8 {
        if (!std.fs.path.isAbsolute(self.directory)) return error.NoRuntimeDirectory;
        const cwd: std.Io.Dir = .cwd();
        if (!self.ready) {
            // Left over by a run that did not end cleanly; no other instance runs.
            try cwd.deleteTree(self.io, self.directory);
            try cwd.createDir(self.io, self.directory, .fromMode(0o700));
            self.ready = true;
        }
        self.count += 1;
        const path = try self.gpa.print("{s}/{d}", .{ self.directory, self.count });
        errdefer self.gpa.free(path);
        const answer = try self.gpa.dupe(u8, path);
        errdefer self.gpa.free(answer);
        // One that is only half written is removed at once.
        errdefer cwd.deleteFile(self.io, path) catch |err| std.log.warn("cover not removed: {t}", .{err});
        try cwd.writeFile(self.io, .{ .sub_path = path, .data = picture });
        self.kept = path;
        return answer;
    }

    fn drop(self: *Covers) void {
        const path = self.kept orelse return;
        self.kept = null;
        defer self.gpa.free(path);
        std.Io.Dir.deleteFileAbsolute(self.io, path) catch |err| std.log.warn("cover not removed: {t}", .{err});
    }
};

/// The bytes of a `data:` URL from past its scheme. The caller owns them.
fn decoded(gpa: std.mem.Allocator, data: []const u8) ![]u8 {
    const kind, const encoded = std.mem.cutScalar(u8, data, ',') orelse return error.NotBase64;
    if (!std.ascii.endsWithIgnoreCase(kind, ";base64")) return error.NotBase64;
    // Base64 is a third longer, and up to three times that with each byte escaped.
    if (encoded.len > max_bytes * 4 + 4) return error.TooLarge;
    const buffer = try gpa.dupe(u8, encoded);
    defer gpa.free(buffer);
    const text = std.Uri.percentDecodeInPlace(buffer);
    const decoder = std.base64.standard.Decoder;
    const length = try decoder.calcSizeForSlice(text);
    if (length > max_bytes) return error.TooLarge;
    const picture = try gpa.alloc(u8, length);
    errdefer gpa.free(picture);
    try decoder.decode(picture, text);
    return picture;
}

const testing = std.testing;
const linux = std.os.linux;

/// Answers a download, or fails the test where none is expected.
const Service = struct {
    reply: anyerror![]const u8 = error.TestUnexpectedDownload,

    fn send(context: *anyopaque, gpa: std.mem.Allocator, request: http.Request) anyerror![]u8 {
        const self: *Service = @ptrCast(@alignCast(context));
        try testing.expectEqual(.cover, request.purpose);
        return gpa.dupe(u8, try self.reply);
    }
};

const Bench = struct {
    tmp: std.testing.TmpDir,
    path: []const u8,
    arena: std.heap.ArenaAllocator,
    covers: Covers,
    service: Service = .{},

    fn init(self: *Bench) !void {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        const tmp = testing.tmpDir(.{ .iterate = true });
        const path = try tmp.dir.realPathFileAlloc(testing.io, ".", arena.allocator());
        self.* = .{ .tmp = tmp, .path = path, .arena = arena, .covers = try .init(testing.allocator, testing.io, path) };
    }

    fn deinit(self: *Bench) void {
        self.covers.deinit();
        self.arena.deinit();
        self.tmp.cleanup();
    }

    /// The path answered for `url`, in the arena.
    fn get(self: *Bench, url: [:0]const u8) ![]const u8 {
        const path = try self.covers.get(.{ .context = &self.service, .send = Service.send }, url);
        defer testing.allocator.free(path);
        return self.arena.allocator().dupe(u8, path);
    }

    fn expectPicture(self: *Bench, url: [:0]const u8, picture: []const u8) ![]const u8 {
        const path = try self.get(url);
        const found = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, self.arena.allocator(), .limited(max_bytes + 1));
        try testing.expectEqualStrings(picture, found);
        return path;
    }

    fn file(self: *Bench, name: []const u8) ![:0]const u8 {
        return self.arena.allocator().printSentinel("file://{s}/{s}", .{ self.path, name }, 0);
    }

    fn there(self: *Bench, path: []const u8) bool {
        self.tmp.dir.access(testing.io, path, .{}) catch return false;
        return true;
    }
};

test "a file gives its own path, whatever is no file within the limit is refused" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    try bench.tmp.dir.writeFile(testing.io, .{ .sub_path = "a b.png", .data = "picture" });
    const path = try bench.expectPicture(try bench.file("a%20b.png"), "picture");
    try testing.expectEqualStrings("a b.png", std.fs.path.basename(path));

    const large = try bench.arena.allocator().alloc(u8, max_bytes + 1);
    @memset(large, 'a');
    try bench.tmp.dir.writeFile(testing.io, .{ .sub_path = "most", .data = large[0..max_bytes] });
    _ = try bench.get(try bench.file("most"));
    try bench.tmp.dir.writeFile(testing.io, .{ .sub_path = "more", .data = large });
    try testing.expectError(error.TooLarge, bench.get(try bench.file("more")));

    try bench.tmp.dir.createDir(testing.io, "directory", .default_dir);
    try testing.expectError(error.NotRegularFile, bench.get(try bench.file("directory")));
    // Opening it would wait for a writer.
    const fifo = try std.fs.path.joinZ(bench.arena.allocator(), &.{ bench.path, "fifo" });
    try testing.expectEqual(.SUCCESS, linux.errno(linux.mknod(fifo, linux.S.IFIFO | 0o600, 0)));
    try testing.expectError(error.NotRegularFile, bench.get(try bench.file("fifo")));
    try testing.expectError(error.FileNotFound, bench.get(try bench.file("missing")));
    try testing.expectError(error.NotLocal, bench.get("file://remote.example/a.png"));
    // A cover that was the player's file is not ours to remove.
    try testing.expect(bench.there("a b.png"));
}

test "a picture inside the URL is decoded, and refused when it is not base64 or too large" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    _ = try bench.expectPicture("data:image/png;base64,cGljdHVyZQ==", "picture");
    _ = try bench.expectPicture("data:image/png;base64,cGljdHVyZQ%3D%3D", "picture");
    try testing.expectError(error.NotBase64, bench.get("data:image/svg+xml,<svg/>"));
    try testing.expectError(error.NotBase64, bench.get("data:image/png;base64"));
    try testing.expectError(error.InvalidCharacter, bench.get("data:image/png;base64,cGlj*HVyZQ=="));
    try testing.expectError(error.InvalidPadding, bench.get("data:image/png;base64,cGljdHVyZQ"));

    const encoder = std.base64.standard.Encoder;
    const zeros = try bench.arena.allocator().alloc(u8, max_bytes + 1);
    @memset(zeros, 0);
    const text = try bench.arena.allocator().alloc(u8, encoder.calcSize(zeros.len));
    for ([_]usize{ max_bytes, max_bytes + 1 }) |size| {
        const address = try std.mem.concatWithSentinel(bench.arena.allocator(), u8, &.{ "data:;base64,", encoder.encode(text, zeros[0..size]) }, 0);
        if (size == max_bytes) _ = try bench.expectPicture(address, zeros[0..size]) else try testing.expectError(error.TooLarge, bench.get(address));
    }
}

test "one file is kept in a private directory, until the next cover or the end" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    // Of a run that crashed.
    try bench.tmp.dir.createDirPath(testing.io, directory_name);
    try bench.tmp.dir.writeFile(testing.io, .{ .sub_path = directory_name ++ "/9", .data = "old" });

    bench.service.reply = "first";
    const first = try bench.expectPicture("https://example.org/1.jpg", "first");
    try testing.expect(!bench.there(directory_name ++ "/9"));
    const stat = try bench.tmp.dir.statFile(testing.io, directory_name, .{});
    try testing.expectEqual(0o700, stat.permissions.toMode() & 0o777);

    bench.service.reply = "second";
    const second = try bench.expectPicture("http://example.org/2.jpg", "second");
    try testing.expect(!std.mem.eql(u8, first, second));
    try testing.expect(!bench.there(first));
    // One that cannot be had ends the one before too.
    bench.service.reply = error.Offline;
    try testing.expectError(error.Offline, bench.get("https://example.org/3.jpg"));
    try testing.expect(!bench.there(second));

    bench.service.reply = "last";
    _ = try bench.get("https://example.org/4.jpg");
    bench.covers.deinit();
    defer bench.covers = Covers.init(testing.allocator, testing.io, bench.path) catch unreachable;
    try testing.expect(!bench.there(directory_name));
}

test "without a runtime directory only the player's own file is a cover, and other schemes are none" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.covers.deinit();
    bench.covers = try .init(testing.allocator, testing.io, "");
    try testing.expectError(error.NoRuntimeDirectory, bench.get("data:;base64,cGljdHVyZQ=="));
    try bench.tmp.dir.writeFile(testing.io, .{ .sub_path = "a.png", .data = "picture" });
    _ = try bench.expectPicture(try bench.file("a.png"), "picture");
    for ([_][:0]const u8{ "", "ftp://example.org/a.png", "/a.png" }) |url| try testing.expectError(error.UnknownScheme, bench.get(url));
}
