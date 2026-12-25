//! Puts a provider's translation beside the lines. The services give it as
//! LRC on the line times; NetEase's for word-timed lyrics may be on the LRC's
//! times, which differ a little from the word-timed ones.

const std = @import("std");
const types = @import("types");
const lyrics = @import("lyrics");

/// How far a translated line may be from the line it belongs to.
const tolerance_ms = 400;

/// Gives each line of `found` a translated line within the tolerance, and each
/// translated line to one of them only: those on the same time first, then ever
/// further apart. A translation without timed lines changes nothing.
pub fn attach(gpa: std.mem.Allocator, found: *types.Lyrics, text: []const u8) error{OutOfMemory}!void {
    var translated = lyrics.lrc.parse(gpa, text) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoTimedLines, error.InvalidUtf8 => return,
    };
    defer translated.deinit(gpa);

    var arena = found.arena.promote(gpa);
    defer found.arena = arena.state;
    // The credits take their own translations, which then go to no sung line.
    const lines = try std.mem.concat(arena.allocator(), types.Line, &.{ found.before, found.lines, found.after });
    const given = try gpa.alloc(bool, lines.len);
    defer gpa.free(given);
    @memset(given, false);
    const taken = try gpa.alloc(bool, translated.lines.len);
    defer gpa.free(taken);
    @memset(taken, false);

    var apart: types.Ms = 0;
    while (apart <= tolerance_ms) : (apart += 1) {
        for ([_]types.Ms{ -apart, apart }) |offset| {
            // Both are in time order, so one pass finds every pair this far apart.
            var next: usize = 0;
            for (lines, given) |*line, *done| {
                if (done.*) continue;
                const at = line.start + offset;
                while (next < taken.len and (translated.lines[next].start < at or taken[next])) next += 1;
                if (next == taken.len) break;
                if (translated.lines[next].start != at) continue;
                line.translation = try arena.allocator().dupe(u8, translated.lines[next].text);
                done.* = true;
                taken[next] = true;
            }
        }
    }
    found.lines = lines[found.before.len..][0..found.lines.len];
}

const testing = std.testing;

const spread = "[00:01.00]a\n[00:05.00]b\n[00:09.00]c\n";
const close = "[00:01.00]a\n[00:01.30]b\n[00:02.00]c\n";

fn expectTranslations(original: []const u8, translation: []const u8, expected: []const ?[]const u8) !void {
    var found = try lyrics.lrc.parse(testing.allocator, original);
    defer found.deinit(testing.allocator);
    try attach(testing.allocator, &found, translation);
    for (expected, found.lines) |want, line| {
        if (want) |words| try testing.expectEqualStrings(words, line.translation.?) else try testing.expectEqual(null, line.translation);
    }
}

test "each line takes the nearest translation, and none from further than the tolerance" {
    try expectTranslations(spread, "[00:01.00]one\n[00:05.00]two\n[00:09.00]three\n", &.{ "one", "two", "three" });
    try expectTranslations(spread, "[00:01.40]late\n[00:04.60]early\n[00:09.41]far\n", &.{ "late", "early", null });
    try expectTranslations(spread, "[00:04.70]first\n[00:05.10]nearer\n", &.{ null, "nearer", null });
}

test "a translation without timed lines changes nothing" {
    try expectTranslations(spread, "", &.{ null, null, null });
    try expectTranslations(spread, "by someone\n", &.{ null, null, null });
    try expectTranslations(spread, "\xff", &.{ null, null, null });
}

test "one translated line goes to one line, and to the one on its time first" {
    // The first line has no translation and must not borrow the second's.
    try expectTranslations(close, "[00:01.30]B\n[00:02.00]C\n", &.{ null, "B", "C" });
    try expectTranslations(close, "[00:01.25]B\n", &.{ null, "B", null });
    try expectTranslations(close, "[00:01.20]A\n[00:01.35]B\n", &.{ "A", "B", null });
}

test "the translation of a credit left out goes to no other line" {
    var found = try lyrics.payload.parse(testing.allocator, .{ .format = .lrc, .text = "[00:01.00]词：阿岚\n[00:01.30]a\n[00:05.00]b\n[00:05.20]曲：小舟\n" });
    defer found.deinit(testing.allocator);
    try attach(testing.allocator, &found, "[00:01.00]Words: Alan\n[00:05.00]B\n[00:05.20]Music: Zhou\n");
    try testing.expectEqual(2, found.lines.len);
    try testing.expectEqual(null, found.lines[0].translation);
    try testing.expectEqualStrings("B", found.lines[1].translation.?);
}
