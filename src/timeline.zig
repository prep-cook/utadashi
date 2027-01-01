//! The current line and how much of it has been sung, from a playback position.

const std = @import("std");
const types = @import("types");
const Ms = types.Ms;

/// The shortest wait for a line that takes the line before off and is counted down.
/// In a shorter one that line stays, as does the last line after its end.
const counted_gap_ms = 5000;

pub const Cue = struct {
    /// The line to show. Null before the first line and in a counted wait.
    line: ?usize = null,
    /// The fill is moving when `from < to` and `fraction < 1`.
    sung: types.Sung = .{},
    /// Seconds until the next line, rounded up, through a wait long enough to count.
    countdown: ?u32 = null,
    /// The next time a line or a word starts or ends, or the countdown steps. Null
    /// when nothing more will.
    next: ?Ms = null,
};

/// How many lines have started, the one shown and those before it.
pub fn startedBy(lyrics: types.Lyrics, position: Ms) usize {
    return std.sort.partitionPoint(types.Line, lyrics.lines, position, hasStarted);
}

pub fn at(lyrics: types.Lyrics, position: Ms) Cue {
    const started = startedBy(lyrics, position);
    var cue: Cue = .{ .next = if (started < lyrics.lines.len) lyrics.lines[started].start else null };
    if (started == 0) return counting(cue, 0, position);

    const line = lyrics.lines[started - 1];
    // Some services stretch a line with word times over the wait, to where the next starts.
    const end = if (line.words.len > 0) @min(line.end, line.words[line.words.len - 1].end) else line.end;
    if (cue.next) |start| {
        if (position >= end and start - end >= counted_gap_ms) return counting(cue, end, position);
    }
    cue.line = started - 1;
    if (position < end) cue.next = earlier(cue.next, end);

    if (line.words.len == 0) {
        cue.sung = .{ .to = line.text.len, .fraction = elapsed(line.start, line.end, position) };
        return cue;
    }
    for (line.words) |word| {
        if (word.start > position) {
            cue.next = earlier(cue.next, word.start);
            continue;
        }
        if (word.end > position) cue.next = earlier(cue.next, word.end);
        // Through a pause the last word stays, fully sung.
        cue.sung = .{ .from = word.from, .to = word.to, .fraction = elapsed(word.start, word.end, position) };
    }
    return cue;
}

/// `cue` in a wait that began at `since`; its `next` is the start of the line waited for.
fn counting(cue: Cue, since: Ms, position: Ms) Cue {
    const start = cue.next orelse return cue;
    if (start - since < counted_gap_ms) return cue;
    const left = @divFloor(start - position - 1, 1000) + 1;
    var result = cue;
    result.countdown = @intCast(left);
    result.next = start - (left - 1) * 1000;
    return result;
}

fn hasStarted(position: Ms, line: types.Line) bool {
    return line.start <= position;
}

fn earlier(a: ?Ms, b: Ms) Ms {
    return if (a) |time| @min(time, b) else b;
}

/// The part of `start..end` that lies before `position`, which is not before `start`.
fn elapsed(start: Ms, end: Ms, position: Ms) f32 {
    if (position >= end) return 1;
    return @as(f32, @floatFromInt(position - start)) / @as(f32, @floatFromInt(end - start));
}

const testing = std.testing;

const sample: types.Lyrics = .{ .arena = .{}, .lines = &.{
    .{ .start = 1000, .end = 3000, .text = "plain" },
    .{ .start = 5000, .end = 9000, .text = "ab c", .words = &.{
        .{ .start = 5500, .end = 6500, .from = 0, .to = 2 },
        .{ .start = 7000, .end = 7000, .from = 2, .to = 3 },
        .{ .start = 7500, .end = 8500, .from = 3, .to = 4 },
    } },
    .{ .start = 9000, .end = 10000, .text = "end" },
} };

fn expectCue(position: Ms, expected: Cue) !void {
    try testing.expectEqual(expected, at(sample, position));
}

test "a line stays through a short gap and after the end, fully sung" {
    try expectCue(0, .{ .next = 1000 });
    try expectCue(3000, .{ .line = 0, .sung = .{ .to = 5, .fraction = 1 }, .next = 5000 });
    try expectCue(10000, .{ .line = 2, .sung = .{ .to = 3, .fraction = 1 } });
    try testing.expectEqual(Cue{}, at(.{ .arena = .{}, .lines = &.{} }, 0));
}

test "a wait of five seconds or more is counted down in whole seconds, rounded up" {
    const lyrics: types.Lyrics = .{ .arena = .{}, .lines = &.{
        .{ .start = 5000, .end = 6000, .text = "a" },
        .{ .start = 10_900, .end = 12_000, .text = "4.9 s later" },
        .{ .start = 17_000, .end = 18_000, .text = "5 s later" },
    } };
    const cases = [_]struct { Ms, ?u32, ?Ms }{
        // Before the first line, counted from 0.
        .{ 0, 5, 1000 },
        .{ 1999, 4, 2000 },
        .{ 2000, 3, 3000 },
        .{ 2999, 3, 3000 },
        .{ 3000, 2, 4000 },
        .{ 4999, 1, 5000 },
        // 4.9 s: the line before stays.
        .{ 6000, null, 10_900 },
        .{ 12_000, 5, 13_000 },
        // After the last line.
        .{ 18_000, null, null },
    };
    for (cases) |case| {
        const cue = at(lyrics, case[0]);
        try testing.expectEqual(case[1], cue.countdown);
        try testing.expectEqual(case[2], cue.next);
    }
}

test "a wait starts after the last word, though the line lasts until the next" {
    const lyrics: types.Lyrics = .{ .arena = .{}, .lines = &.{
        .{ .start = 1000, .end = 20_000, .text = "a", .words = &.{.{ .start = 1000, .end = 3000, .from = 0, .to = 1 }} },
        .{ .start = 20_000, .end = 24_000, .text = "b", .words = &.{.{ .start = 20_000, .end = 21_000, .from = 0, .to = 1 }} },
        .{ .start = 24_000, .end = 25_000, .text = "c" },
    } };
    try testing.expectEqual(Cue{ .line = 0, .sung = .{ .to = 1, .fraction = 0.5 }, .next = 3000 }, at(lyrics, 2000));
    try testing.expectEqual(Cue{ .countdown = 17, .next = 4000 }, at(lyrics, 3000));
    // 3 s: the line stays.
    try testing.expectEqual(Cue{ .line = 1, .sung = .{ .to = 1, .fraction = 1 }, .next = 24_000 }, at(lyrics, 21_000));
}

test "a line without word times fills by elapsed time" {
    try expectCue(1000, .{ .line = 0, .sung = .{ .to = 5 }, .next = 3000 });
    try expectCue(2500, .{ .line = 0, .sung = .{ .to = 5, .fraction = 0.75 }, .next = 3000 });
    try expectCue(9500, .{ .line = 2, .sung = .{ .to = 3, .fraction = 0.5 }, .next = 10000 });
}

test "word times drive the fill, pauses included" {
    try expectCue(5000, .{ .line = 1, .next = 5500 });
    try expectCue(5750, .{ .line = 1, .sung = .{ .to = 2, .fraction = 0.25 }, .next = 6500 });
    try expectCue(6700, .{ .line = 1, .sung = .{ .to = 2, .fraction = 1 }, .next = 7000 });
    try expectCue(7000, .{ .line = 1, .sung = .{ .from = 2, .to = 3, .fraction = 1 }, .next = 7500 });
    try expectCue(8000, .{ .line = 1, .sung = .{ .from = 3, .to = 4, .fraction = 0.5 }, .next = 8500 });
    try expectCue(8700, .{ .line = 1, .sung = .{ .from = 3, .to = 4, .fraction = 1 }, .next = 9000 });
}
