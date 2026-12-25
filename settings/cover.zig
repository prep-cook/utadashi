//! The cover of the song in the search window.

const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const loading = @import("loading.zig");
const Frame = @import("frame.zig").Frame;

fn read(io: std.Io, gpa: std.mem.Allocator, path: []const u8) !?ui.DecodedImage {
    return loading.picture(io, gpa, path, theme.cover_bytes, theme.cover_side);
}

pub const Cover = struct {
    io: std.Io,
    /// The file of the song's cover, owned. Empty without one.
    path: []const u8 = "",
    /// The file that `picture` is of, owned.
    read_path: []const u8 = "",
    /// The numbers of the songs of `path` and `read_path`: a player may give every song's
    /// picture the same name.
    song: u32 = 0,
    read_song: u32 = 0,
    picture: loading.Loading,
    /// Counts the pictures: nanoui knows a new one by its name.
    count: usize = 0,
    context: *anyopaque,
    redraw: loading.Ready,

    /// `redraw` is called with `context` on the main thread when there is another picture.
    pub fn init(gpa: std.mem.Allocator, io: std.Io, context: *anyopaque, redraw: loading.Ready) Cover {
        return .{ .io = io, .picture = .{ .gpa = gpa }, .context = context, .redraw = redraw };
    }

    /// Waits for a picture that is still read.
    pub fn deinit(self: *Cover) void {
        const gpa = self.picture.gpa;
        self.picture.deinit();
        gpa.free(self.read_path);
        gpa.free(self.path);
    }

    /// Shows the picture at `path`, or none, for the song of number `song`. The same one of
    /// the same song is not read again.
    pub fn set(self: *Cover, path: ?[]const u8, song: u32) !void {
        const wanted = try self.picture.gpa.dupe(u8, path orelse "");
        self.picture.gpa.free(self.path);
        self.path = wanted;
        self.song = song;
        try self.follow();
    }

    /// Reads the picture that is wanted now, once the one before has been read.
    fn follow(self: *Cover) !void {
        const gpa = self.picture.gpa;
        if (self.picture.busy() or self.path.len == 0 or self.current()) return;
        const path = try gpa.dupe(u8, self.path);
        self.picture.deinit();
        gpa.free(self.read_path);
        self.read_path = path;
        self.read_song = self.song;
        self.picture = .{ .gpa = gpa };
        self.count += 1;
        self.picture.start(self.io, read, path, self, onRead);
    }

    /// The main thread calls this when the thread has read.
    pub fn onRead(context: ?*anyopaque) callconv(.c) void {
        const self: *Cover = @ptrCast(@alignCast(context.?));
        self.follow() catch |err| std.log.warn("no cover: {t}", .{err});
        self.redraw(self.context);
    }

    /// The picture of the song that is shown now.
    pub fn image(self: *const Cover) ?ui.DecodedImage {
        return if (self.current()) self.picture.image() else null;
    }

    /// The picture that was read last is the one that is wanted.
    fn current(self: *const Cover) bool {
        return self.song == self.read_song and std.mem.eql(u8, self.path, self.read_path);
    }

    pub fn show(self: *const Cover, f: Frame) void {
        const side = theme.cover;
        _ = f.c.open(.{ .width = .{ .px = side }, .height = .{ .px = side }, .align_items = .center, .justify = .center }, null);
        defer f.c.end();
        const found = self.image() orelse {
            const box = f.current();
            box.radius = theme.radius;
            box.corner_circular = true;
            box.background = f.colors.group;
            return ui.icon(f.c, icons.no_cover, .{ .size = theme.icon_cover * theme.icon_scale, .frame = theme.icon_cover, .color = f.colors.text_dim });
        };
        // Its middle, where it is not square.
        const width: f32 = @floatFromInt(found.w);
        const height: f32 = @floatFromInt(found.h);
        const across = (1 - @min(1, height / width)) / 2;
        const down = (1 - @min(1, width / height)) / 2;
        _ = ui.image(f.c, .{
            .key = f.c.print("cover {d}", .{self.count}),
            .source = .{ .pixels = found.pixels() },
            .box = .{ .w = side, .h = side },
            .part = .{ across, down, 1 - across, 1 - down },
            .radius = theme.radius,
        });
    }
};
