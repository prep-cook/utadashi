//! What the worker reads and writes for the settings: the settings file, the autostart
//! file and KWin's blur strength.

const std = @import("std");
const storage = @import("store");

/// The two settings that are kept outside the program, as they are now. Null where
/// one cannot be had.
pub const System = struct { autostart: ?bool = null, blur: ?u8 = null };

pub const Files = struct {
    /// Both paths are owned.
    config: storage.config.ConfigFile,
    autostart: []const u8,
    /// What autostart runs; owned.
    program: []const u8,
    /// Borrowed for as long as the worker runs.
    kwin: storage.kwin.Tools,

    pub fn init(gpa: std.mem.Allocator, config_home: []const u8, program: []const u8, kwin: storage.kwin.Tools) !Files {
        const config = try std.fs.path.join(gpa, &.{ config_home, "utadashi", "config.json" });
        errdefer gpa.free(config);
        const autostart = try std.fs.path.join(gpa, &.{ config_home, storage.autostart.file });
        errdefer gpa.free(autostart);
        return .{ .config = .{ .path = config }, .autostart = autostart, .program = try gpa.dupe(u8, program), .kwin = kwin };
    }

    pub fn deinit(self: *Files, gpa: std.mem.Allocator) void {
        gpa.free(self.config.path);
        gpa.free(self.autostart);
        gpa.free(self.program);
    }

    pub fn adoptAutostart(self: *const Files, gpa: std.mem.Allocator, io: std.Io) void {
        storage.autostart.adopt(gpa, io, self.autostart, self.program) catch |err| std.log.warn("autostart not updated: {t}", .{err});
    }

    pub fn autostartOn(self: *const Files, io: std.Io) ?bool {
        return storage.autostart.enabled(io, self.autostart) catch |err| {
            std.log.warn("autostart not read: {t}", .{err});
            return null;
        };
    }

    pub fn system(self: *const Files, gpa: std.mem.Allocator, io: std.Io) System {
        return .{
            .autostart = self.autostartOn(io),
            .blur = storage.kwin.read(gpa, io, self.kwin) catch |err| unavailable: {
                std.log.warn("blur strength not read: {t}", .{err});
                break :unavailable null;
            },
        };
    }
};
