//! Picks the parser for the lyric text a provider gave.

const std = @import("std");
const types = @import("types");
const lrc = @import("lrc.zig");
const yrc = @import("yrc.zig");
const krc = @import("krc.zig");
const qrc = @import("qrc.zig");
const ttml = @import("ttml.zig");
const credits = @import("credits.zig");

/// Joining the translation to the lines is the worker's job.
pub fn parse(gpa: std.mem.Allocator, payload: types.Payload) !types.Lyrics {
    var found = try switch (payload.format) {
        .lrc => lrc.parse(gpa, payload.text),
        .yrc => yrc.parse(gpa, payload.text),
        .krc => krc.parse(gpa, payload.text),
        .qrc => qrc.parse(gpa, payload.text),
        .ttml => ttml.parse(gpa, payload.text),
    };
    errdefer found.deinit(gpa);
    try credits.leaveOut(&found);
    return found;
}

/// The text of an `.lrc` file.
pub fn parseLrc(gpa: std.mem.Allocator, text: []const u8) !types.Lyrics {
    return parse(gpa, .{ .format = .lrc, .text = text });
}

/// The text of a `.ttml` file.
pub fn parseTtml(gpa: std.mem.Allocator, text: []const u8) !types.Lyrics {
    return parse(gpa, .{ .format = .ttml, .text = text });
}

const testing = std.testing;

test "the format picks the parser" {
    const cases = [_]types.Payload{
        .{ .format = .lrc, .text = "[00:01.00]a" },
        .{ .format = .yrc, .text = "[1000,500](1000,500,0)a" },
        .{ .format = .krc, .text = "[1000,500]<0,500,0>a" },
        .{ .format = .qrc, .text = "[1000,500]a(1000,500)" },
        .{ .format = .ttml, .text = "<tt><body><p begin=\"1\" end=\"2\">a</p></body></tt>" },
    };
    for (cases) |case| {
        var lyrics = try parse(testing.allocator, case);
        defer lyrics.deinit(testing.allocator);
        try testing.expectEqualStrings("a", lyrics.lines[0].text);
    }
}
