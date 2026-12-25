//! A picture that is read and decoded on a thread of its own: a file may be slow, and decoding
//! takes longer than a frame.

const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Io = std.Io;

pub const Ready = *const fn (?*anyopaque) callconv(.c) void;

/// The picture in the file at `path`, scaled to `side` at most. Null when there is none that can be
/// shown. The caller frees it.
pub fn picture(io: Io, gpa: std.mem.Allocator, path: []const u8, most: usize, side: u32) !?ui.DecodedImage {
    const bytes = try bytesOf(io, gpa, path, most) orelse return null;
    defer gpa.free(bytes);
    // It refuses what is no picture, and one with too many pixels before it decodes it.
    return ui.decodeImage(gpa, bytes, side) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

/// What a plain file of at most `most` bytes holds. A pipe would never end.
pub fn bytesOf(io: Io, gpa: std.mem.Allocator, path: []const u8, most: usize) !?[]const u8 {
    const stat = Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    if (stat.kind != .file) return null;
    return Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(most)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

/// Reads one picture, once.
pub const Loading = struct {
    gpa: std.mem.Allocator,
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = .init(false),
    /// The thread's until `done`.
    found: ?ui.DecodedImage = null,

    /// Calls `read` with `source`, which outlives this. `ready` is called with `context` on the
    /// main thread when the picture is there. Without a thread there is none.
    pub fn start(self: *Loading, io: Io, comptime read: fn (Io, std.mem.Allocator, []const u8) anyerror!?ui.DecodedImage, source: []const u8, context: *anyopaque, ready: Ready) void {
        const Work = struct {
            fn run(loading: *Loading, own_io: Io, path: []const u8, told: *anyopaque, tell: Ready) void {
                loading.found = read(own_io, loading.gpa, path) catch |err| none: {
                    std.log.warn("a picture was not read: {t}", .{err});
                    break :none null;
                };
                loading.done.store(true, .release);
                _ = nanoui.App.onMain(told, tell);
            }
        };
        self.thread = std.Thread.spawn(.{}, Work.run, .{ self, io, source, context, ready }) catch |err| {
            return std.log.warn("no thread for a picture: {t}", .{err});
        };
    }

    /// Whether the thread still reads. It cannot be stopped, and a file system may let it
    /// wait for as long as it likes.
    pub fn busy(self: *const Loading) bool {
        return self.thread != null and !self.done.load(.acquire);
    }

    /// Waits for the thread.
    pub fn deinit(self: *Loading) void {
        if (self.thread) |thread| thread.join();
        if (self.found) |found| found.deinit(self.gpa);
    }

    pub fn image(self: *const Loading) ?ui.DecodedImage {
        return if (self.done.load(.acquire)) self.found else null;
    }
};
