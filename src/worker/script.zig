//! The reader's script. The converter is opened on the worker thread for each song and
//! closed again: its dictionaries take 50 MB, and a song is converted once.

const std = @import("std");
const types = @import("types");
const lyrics = @import("lyrics");
const preferences = @import("preferences");

const Converter = lyrics.script.Converter;
const Target = lyrics.script.Target;

pub const Script = struct {
    /// Null to leave lyrics as they are, or once the dictionaries did not open.
    target: ?Target,
    /// Tests stand in for a system without the dictionaries.
    open: *const fn (target: Target) error{OpenccDataMissing}!Converter = Converter.open,

    /// What `setting` asks for from a reader whose locale is `locale`.
    pub fn targetOf(setting: preferences.Script, locale: []const u8) ?Target {
        return switch (setting) {
            .system => Target.fromLocale(locale),
            // Hong Kong writes some characters its own way.
            .traditional => if (Target.fromLocale(locale) == .hong_kong) .hong_kong else .taiwan,
            .simplified => .simplified,
            .as_is => null,
        };
    }

    /// Replaces `found` by its conversion. Without the dictionaries, or for text
    /// OpenCC cannot take, the original stays.
    pub fn apply(self: *Script, gpa: std.mem.Allocator, found: *types.Lyrics) error{OutOfMemory}!void {
        const target = self.target orelse return;
        var converter = self.open(target) catch |err| {
            std.log.warn("lyrics stay in their own script: {t}", .{err});
            self.target = null;
            return;
        };
        defer converter.close();
        const converted = converter.lyrics(gpa, found.*) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // The text is a provider's, so it may not be UTF-8.
            else => {
                std.log.warn("lyrics not converted: {t}", .{err});
                return;
            },
        };
        found.deinit(gpa);
        found.* = converted;
    }
};

test "each setting names its script, the reader's own deciding where it is left open" {
    const expect = std.testing.expectEqual;
    try expect(.simplified, Script.targetOf(.system, "zh_CN.UTF-8"));
    try expect(null, Script.targetOf(.system, "en_US.UTF-8"));
    try expect(.taiwan, Script.targetOf(.traditional, "zh_CN.UTF-8"));
    try expect(.hong_kong, Script.targetOf(.traditional, "zh_HK.UTF-8"));
    try expect(.simplified, Script.targetOf(.simplified, "zh_TW.UTF-8"));
    try expect(null, Script.targetOf(.as_is, "zh_TW.UTF-8"));
}
