//! The behaviour of the session.

const std = @import("std");
const types = @import("types");
const sessions = @import("session.zig");

const Session = sessions.Session;
const View = sessions.View;
const Frame = sessions.Frame;
const Notice = sessions.Notice;
const until = sessions.until;
const notice_ms = sessions.notice_ms;
const Said = sessions.Said;
const Ms = types.Ms;
const Track = types.Track;
const testing = std.testing;

/// Lyrics with one line sung from 1000 to 3000.
pub fn oneLine(text: []const u8) !types.Lyrics {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    errdefer arena.deinit();
    const lines = try arena.allocator().alloc(types.Line, 1);
    lines[0] = .{ .start = 1000, .end = 3000, .text = try arena.allocator().dupe(u8, text) };
    return .{ .arena = arena.state, .lines = lines };
}

const Step = union(enum) {
    /// The title now playing, null for no playback, and the lookup it should ask for.
    follow: struct { ?[]const u8, ?u64 },
    /// An answer under a sequence number, null for no lyrics, and whether it is taken.
    deliver: struct { u64, ?[]const u8, bool },
    /// The view at a position: its tag, what it says, and the next change.
    view: struct { ?Ms, std.meta.Tag(View), []const u8, ?Ms },
};

fn run(steps: []const Step) !void {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    for (steps) |step| switch (step) {
        .follow => |case| {
            const track: ?Track = if (case[0]) |title| .{ .title = title, .artist = "x" } else null;
            try testing.expectEqual(case[1], try session.follow(track));
        },
        .deliver => |case| {
            const answer: types.Answer = if (case[1]) |text| .{ .lyrics = try oneLine(text) } else .missing;
            try testing.expectEqual(case[2], session.deliver(case[0], answer));
        },
        .view => |case| {
            const frame = session.at(case[0]);
            try testing.expectEqual(case[1], std.meta.activeTag(frame.view));
            try testing.expectEqualStrings(case[2], switch (frame.view) {
                .waiting => "",
                .song, .searching, .no_lyrics, .offline => |song| song.title,
                .lyric => |lyric| lyric.text,
            });
            try testing.expectEqual(case[3], frame.next);
        },
    };
}

test "waiting at first, and again once playback has ended" {
    try run(&.{
        .{ .view = .{ null, .waiting, "", null } },
        .{ .follow = .{ null, null } },
        .{ .view = .{ null, .waiting, "", null } },
        .{ .follow = .{ "a", 1 } },
        .{ .follow = .{ null, null } },
        .{ .view = .{ 0, .waiting, "", null } },
    });
}

test "a song is named until its first line, and its last line stays" {
    try run(&.{
        .{ .follow = .{ "a", 1 } },
        .{ .view = .{ 1500, .searching, "a", null } },
        .{ .deliver = .{ 1, "la", true } },
        .{ .follow = .{ "a", null } },
        .{ .view = .{ null, .song, "a", null } },
        .{ .view = .{ 0, .song, "a", 1000 } },
        .{ .view = .{ 1500, .lyric, "la", 3000 } },
        .{ .view = .{ 3000, .lyric, "la", null } },
    });
}

test "a track without lyrics says so, and the next track starts over" {
    try run(&.{
        .{ .follow = .{ "a", 1 } },
        .{ .deliver = .{ 1, null, true } },
        .{ .view = .{ 1500, .no_lyrics, "a", null } },
        .{ .follow = .{ "b", 2 } },
        .{ .view = .{ 1500, .searching, "b", null } },
    });
}

test "from A to B to A, the first A's late answer is dropped" {
    try run(&.{
        .{ .follow = .{ "a", 1 } },
        .{ .follow = .{ "b", 2 } },
        .{ .follow = .{ "a", 3 } },
        .{ .deliver = .{ 1, "old", false } },
        .{ .view = .{ 1500, .searching, "a", null } },
        .{ .deliver = .{ 3, "new", true } },
        .{ .deliver = .{ 1, "old", false } },
        .{ .view = .{ 1500, .lyric, "new", 3000 } },
    });
}

test "a second answer replaces the first, and an answer after playback ended is dropped" {
    try run(&.{
        .{ .follow = .{ "a", 1 } },
        .{ .deliver = .{ 1, "first", true } },
        .{ .deliver = .{ 1, "second", true } },
        .{ .view = .{ 1500, .lyric, "second", 3000 } },
        .{ .follow = .{ null, null } },
        .{ .deliver = .{ 1, "late", false } },
    });
}

test "any field of a track makes it another track" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    var track: Track = .{ .title = "t" };
    try testing.expectEqual(1, try session.follow(track));
    try testing.expectEqual(null, try session.follow(track));
    track.artist = "artist";
    try testing.expectEqual(2, try session.follow(track));
    track.album = "album";
    try testing.expectEqual(3, try session.follow(track));
    track.url = "file:///a";
    try testing.expectEqual(4, try session.follow(track));
    track.duration = 1;
    try testing.expectEqual(5, try session.follow(track));
}

test "a length corrected within the tolerance is kept without another lookup" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    var track: Track = .{ .title = "a", .duration = 270_000 };
    try testing.expectEqual(1, try session.follow(track));
    try testing.expect(session.deliver(1, .missing));
    for ([_]Ms{ 270_001, 278_000, 262_000 }) |length| {
        track.duration = length;
        try testing.expectEqual(null, try session.follow(track));
        try testing.expectEqual(length, session.track.?.duration.?);
        try testing.expectEqual(.no_lyrics, std.meta.activeTag(session.at(0).view));
    }
    // Small steps do not carry the lookup's length along.
    track.duration = 278_001;
    try testing.expectEqual(2, try session.follow(track));
}

/// A session showing a line from 1000 to 3000 of the song `netease` `7`.
fn shown(session: *Session) !void {
    _ = try session.follow(.{ .title = "a" });
    var lyrics = try oneLine("la");
    lyrics.song = .{ .provider = .netease, .id = "7" };
    _ = session.deliver(1, .{ .lyrics = lyrics });
}

test "the countdown goes by playback time, at its speed and with the shift of the lyrics" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try shown(&session);
    session.lyrics.found.lines = &.{.{ .start = 20_000, .end = 21_000, .text = "la" }};

    // 9500 ms of the song to go, at double speed: 9 comes after 250 ms.
    const double = session.show(.{ .now = 100, .position = 10_500, .rate = 2 });
    try testing.expectEqual(10, double.view.song.countdown.?);
    try testing.expectEqual(350, double.due.?);
    // Paused, the number is shown and nothing wakes.
    const still = session.show(.{ .now = 100, .position = 10_500, .rate = null });
    try testing.expectEqual(10, still.view.song.countdown.?);
    try testing.expectEqual(null, still.due);

    // Earlier by a step, the line starts at 19 900.
    _ = session.adjust(.earlier, 0).?;
    try testing.expectEqual(10, session.at(9950).view.song.countdown.?);
    try testing.expectEqual(10_900, session.at(9950).next.?);
}

test "the overall shift moves every song besides its own shift, which it leaves" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try shown(&session);
    session.overall = 300;
    // The line from 1000 to 3000 starts at 700.
    try testing.expect(session.at(699).view == .song);
    try testing.expectEqual(700, session.at(699).next.?);
    try testing.expect(session.at(700).view == .lyric);
    try testing.expectEqual(2700, session.at(700).next.?);
    try testing.expectEqual(0, session.adjustment());
    try testing.expectEqual(null, session.notice(0));
    try testing.expectEqual(100, session.adjust(.earlier, 0).?.adjustment);
    try testing.expectEqual(600, session.at(599).next.?);
    session.overall = -300;
    try testing.expectEqual(1200, session.at(599).next.?);
    try testing.expectEqual(100, session.adjustment());
}

test "the fill moves on within a millisecond, at the speed of playback" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try shown(&session);
    const still = session.show(.{ .now = 0, .position = 2000, .rate = null, .part = 0.5 });
    try testing.expectEqual(0.5, still.view.lyric.sung.fraction);
    // Half a millisecond at double speed is one of the line's 2000.
    const moving = session.show(.{ .now = 0, .position = 2000, .rate = 2, .part = 0.5 });
    try testing.expectApproxEqAbs(@as(f32, 0.5005), moving.view.lyric.sung.fraction, 1e-6);
}

test "starting from a line shifts the lyrics so that it begins now, to a step" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try testing.expectEqual(null, session.startFrom(0, 0, 0));
    try shown(&session);
    session.lyrics.found.lines = &.{ .{ .start = 1000, .end = 2000, .text = "la" }, .{ .start = 30_000, .end = 31_000, .text = "li" } };
    // Without a position nothing changes.
    try testing.expectEqual(null, session.startFrom(1, null, 0));
    try testing.expectEqual(0, session.adjustment());
    try testing.expectEqual(null, session.notice(0));

    session.overall = 300;
    // 30 000 - 300 - 12 345 = 17 355, to the nearest 100.
    const adjusted = session.startFrom(1, 12_345, 10).?;
    try testing.expectEqual(17_400, adjusted.adjustment);
    try testing.expectEqualStrings("7", adjusted.song.id);
    try testing.expectEqual(1, session.at(12_345).view.lyric.line);
    try testing.expectEqualDeep(Notice{ .said = .{ .adjustment = 17_400 }, .left = notice_ms }, session.notice(10).?);
    // 12 345 + 17 400 + 300 is past the start of both.
    try testing.expectEqual(2, session.started(12_345));
    try testing.expectEqual(0, session.started(null));
    // An earlier line makes it later.
    try testing.expectEqual(-11_600, session.startFrom(0, 12_345, 20).?.adjustment);
}

test "earlier and later shift the lyrics at once and say so for a moment" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try testing.expectEqual(null, session.adjust(.earlier, 0));
    try shown(&session);
    try testing.expectEqual(null, session.notice(0));

    _ = session.adjust(.earlier, 10).?;
    const twice = session.adjust(.earlier, 20).?;
    try testing.expectEqual(200, twice.adjustment);
    try testing.expectEqualStrings("7", twice.song.id);
    // The line from 1000 now starts at 800, and changes again at 2800.
    try testing.expectEqualDeep(Frame{ .view = .{ .song = .{ .title = "a", .artist = "", .single = true } }, .next = 800 }, session.at(799));
    try testing.expectEqual(2800, session.at(800).next.?);
    try testing.expect(session.at(800).view == .lyric);
    try testing.expectEqualDeep(Notice{ .said = .{ .adjustment = 200 }, .left = 1 }, session.notice(20 + notice_ms - 1).?);
    try testing.expectEqual(null, session.notice(20 + notice_ms));

    try testing.expectEqual(100, session.adjust(.later, 0).?.adjustment);
    try testing.expectEqual(100, session.adjustment());
    try testing.expectEqual(0, session.adjust(.reset, 0).?.adjustment);
    try testing.expectEqual(1000, session.at(999).next.?);
    try testing.expectEqualDeep(Notice{ .said = .{ .adjustment = 0 }, .left = notice_ms }, session.notice(0).?);
    _ = try session.follow(.{ .title = "b" });
    try testing.expectEqual(null, session.notice(0));
}

test "refused lyrics are dropped at once and an answer from before is stale" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try testing.expectEqual(null, try session.refuse());
    try shown(&session);
    const refused = (try session.refuse()).?;
    try testing.expectEqual(2, refused.sequence);
    try testing.expectEqualStrings("7", refused.song.id);
    try testing.expect(session.at(1500).view == .searching);
    try testing.expect(!session.deliver(1, .{ .lyrics = try oneLine("old") }));
    try testing.expect(session.deliver(2, .offline));
    try testing.expect(session.at(1500).view == .offline);
    try testing.expectEqual(null, try session.refuse());
}

test "another song, refused lyrics and an answer that is taken are changes, a stale one is not" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try shown(&session);
    var seen = session.sequence + session.answers;
    _ = (try session.refuse()).?;
    try testing.expect(session.sequence + session.answers != seen);
    seen = session.sequence + session.answers;
    try testing.expectEqual(null, try session.follow(session.track.?));
    try testing.expect(!session.deliver(0, .offline));
    try testing.expectEqual(seen, session.sequence + session.answers);
    try testing.expect(session.deliver(2, .{ .lyrics = try oneLine("again") }));
    try testing.expect(session.sequence + session.answers != seen);
    seen = session.sequence + session.answers;
    _ = try session.follow(.{ .title = "other" });
    try testing.expect(session.sequence + session.answers != seen);
}

test "word times that follow an answer take over the shift made since, which is to be saved" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try shown(&session);
    var words = try oneLine("words");
    words.song = .{ .provider = .kugou, .id = "9" };
    try testing.expectEqual(null, session.improve(0, try oneLine("old")));
    try testing.expectEqualStrings("7", session.inUse().?.id);
    _ = session.adjust(.later, 0).?;
    const shift = session.adjustment();
    const shifted = session.improve(1, words).?;
    try testing.expectEqualStrings("9", shifted.song.id);
    try testing.expectEqual(shift, shifted.adjustment);
    try testing.expectEqual(shift, session.adjustment());
    // Without a shift there is nothing to save.
    _ = session.adjust(.reset, 0).?;
    try testing.expectEqual(null, session.improve(1, try oneLine("more")));
    try testing.expectEqual(0, session.adjustment());
}

test "a translated song keeps a translation for every line, others have none" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    const lines = try arena.allocator().alloc(types.Line, 2);
    lines[0] = .{ .start = 0, .end = 1000, .text = "a", .translation = "first" };
    lines[1] = .{ .start = 1000, .end = 2000, .text = "b" };
    _ = try session.follow(.{ .title = "t" });
    try testing.expect(session.deliver(1, .{ .lyrics = .{ .arena = arena.state, .lines = lines } }));
    try testing.expectEqualStrings("first", session.at(500).view.lyric.translation.?);
    // The name takes as many rows as the lines do.
    try testing.expect(!session.at(null).view.song.single);
    try testing.expectEqualStrings("", session.at(1500).view.lyric.translation.?);

    _ = try session.follow(.{ .title = "u" });
    try testing.expect(session.deliver(2, .{ .lyrics = try oneLine("plain") }));
    try testing.expectEqual(null, session.at(1500).view.lyric.translation);
    try testing.expect(session.at(null).view.song.single);

    // Empty rows alone are no translation.
    var other: std.heap.ArenaAllocator = .init(testing.allocator);
    const empty = try other.allocator().alloc(types.Line, 1);
    empty[0] = .{ .start = 0, .end = 2000, .text = "c", .translation = "" };
    _ = try session.follow(.{ .title = "v" });
    try testing.expect(session.deliver(3, .{ .lyrics = .{ .arena = other.state, .lines = empty } }));
    try testing.expectEqual(null, session.at(1500).view.lyric.translation);
}

test "a change that is due between the picture and the wait is not slept past" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try testing.expectEqual(1, try session.follow(.{ .title = "a", .artist = "x" }));
    try testing.expect(session.deliver(1, .{ .lyrics = try oneLine("line") }));

    // Paused before the line: nothing changes by itself.
    try testing.expectEqual(null, session.show(.{ .now = 5000, .position = 400, .rate = null }).due);
    // Playing at double speed: the line comes 300 ms after the sample, and a wait that
    // starts later than that does not sleep.
    const coming = session.show(.{ .now = 5000, .position = 400, .rate = 2 });
    try testing.expectEqual(5300, coming.due);
    try testing.expectEqual(100, until(coming.due, 5200));
    try testing.expectEqual(0, until(coming.due, 5301));
    try testing.expectEqual(null, until(null, 5301));

    // The notice of a shift ends on a paused track too, and before a later line.
    session.lyrics.found.song = .{ .provider = .netease, .id = "1" };
    try testing.expect(session.adjust(.later, 1000) != null);
    const noticed = session.show(.{ .now = 2499, .position = 400, .rate = null });
    try testing.expectEqualDeep(Said{ .adjustment = -100 }, noticed.notice.?);
    try testing.expectEqual(2500, noticed.due);
    try testing.expectEqual(0, until(noticed.due, 2501));
    try testing.expectEqual(2500, session.show(.{ .now = 2000, .position = 400, .rate = 0.1 }).due);
}

test "a step of the wheel changes the size by two, within 16 and 96" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try testing.expectEqual(34, session.resize(32, 1, false, 0).?);
    try testing.expectEqual(26, session.resize(32, -3, false, 0).?);
    try testing.expectEqual(96, session.resize(94, 3, false, 0).?);
    try testing.expectEqual(16, session.resize(18, -3, false, 0).?);
}

test "a locked panel keeps its size and tells nothing" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try testing.expectEqual(null, session.resize(32, 1, true, 0));
    try testing.expectEqual(null, session.notice(0));
    try testing.expect(!session.takeSave(10_000));
}

test "a size is told without lyrics, and each step starts its time again" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    _ = session.resize(32, 1, false, 0);
    _ = session.resize(34, 1, false, 1000);
    const told = session.show(.{ .now = 2000, .position = null, .rate = null });
    try testing.expectEqualDeep(Said{ .size = 36 }, told.notice.?);
    try testing.expectEqual(1000 + notice_ms, told.due.?);
    // A song that comes meanwhile leaves it.
    _ = try session.follow(.{ .title = "other" });
    try testing.expect(session.notice(1000 + notice_ms - 1) != null);
    try testing.expectEqual(null, session.notice(1000 + notice_ms));
}

test "a size set elsewhere ends the wheel's notice of another, not its save" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    _ = session.resize(50, 1, false, 1000);
    session.sized(52);
    try testing.expectEqualDeep(Said{ .size = 52 }, session.notice(1100).?.said);
    session.sized(40);
    try testing.expectEqual(null, session.notice(1100));
    try testing.expect(session.takeSave(1000 + notice_ms));
}

test "a size is saved once, when the wheel has rested" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    for ([_]Ms{ 0, 100, 200 }, [_]f32{ 32, 34, 36 }) |now, size| {
        _ = session.resize(size, 1, false, now);
        try testing.expect(!session.takeSave(now));
    }
    try testing.expect(!session.takeSave(200 + notice_ms - 1));
    try testing.expect(session.takeSave(200 + notice_ms));
    try testing.expect(!session.takeSave(200 + notice_ms + 1));
}

test "at an end the size is told and there is nothing to save" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try testing.expectEqual(96, session.resize(96, 1, false, 0).?);
    try testing.expectEqualDeep(Said{ .size = 96 }, session.notice(0).?.said);
    try testing.expectEqual(null, session.save_due);
}

test "with translations off a translated song has one row, and comes back with them" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    const lines = try arena.allocator().alloc(types.Line, 1);
    lines[0] = .{ .start = 0, .end = 1000, .text = "a", .translation = "first" };
    _ = try session.follow(.{ .title = "t" });
    try testing.expect(session.deliver(1, .{ .lyrics = .{ .arena = arena.state, .lines = lines } }));
    session.translation = false;
    try testing.expectEqual(null, session.at(500).view.lyric.translation);
    try testing.expect(session.at(null).view.song.single);
    session.translation = true;
    try testing.expectEqualStrings("first", session.at(500).view.lyric.translation.?);
}

test "looking the song up again keeps its lyrics until the new answer, and drops the old one" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    try testing.expectEqual(null, session.again());
    _ = try session.follow(.{ .title = "a" });
    try testing.expect(session.deliver(1, .{ .lyrics = try oneLine("line") }));
    try testing.expectEqual(2, session.again());
    try testing.expectEqualStrings("line", session.at(1500).view.lyric.text);
    // The same track asks for nothing more.
    try testing.expectEqual(null, try session.follow(.{ .title = "a" }));
    try testing.expect(!session.deliver(1, .missing));
    try testing.expect(session.deliver(2, .{ .lyrics = try oneLine("converted") }));
    try testing.expectEqualStrings("converted", session.at(1500).view.lyric.text);
}

test "a decision about a track has its lyrics looked up again only while that track plays" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    const a: Track = .{ .title = "A", .artist = "x", .duration = 200_000 };
    var b = a;
    b.title = "B";
    try testing.expectEqual(null, session.decided(a));
    _ = try session.follow(a);
    _ = try session.follow(b);
    const at_b = session.sequence;
    try testing.expectEqual(null, session.decided(a));
    try testing.expectEqual(at_b, session.sequence);

    // Back at A, whose player tells more by now. The answer from before is stale.
    var again = a;
    again.album = "told late";
    again.url = "https://example.org/a";
    again.duration = 201_000;
    const before = (try session.follow(again)).?;
    const sequence = session.decided(a).?;
    try testing.expect(!session.deliver(before, .missing));
    try testing.expect(session.deliver(sequence, .missing));

    // Another recording, and another performer, of the same title.
    again.duration = 300_000;
    _ = try session.follow(again);
    try testing.expectEqual(null, session.decided(a));
    again.duration = null;
    again.artist = "y";
    _ = try session.follow(again);
    try testing.expectEqual(null, session.decided(a));
}

test "a decision's lookup is for the length known then" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    var a: types.Track = .{ .title = "t", .duration = 200_000 };
    _ = try session.follow(a);
    a.duration = 208_000;
    try testing.expectEqual(null, try session.follow(a));
    _ = session.decided(a).?;
    // Near the length of the first lookup, too far from that of this one.
    a.duration = 199_000;
    try testing.expect(try session.follow(a) != null);
}

test "a line comes with the nearest lines that have text before and after it" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    const lines = try arena.allocator().alloc(types.Line, 5);
    for (lines, [_][]const u8{ "a", "", "c", "\u{3000}\u{a0}", "e" }, 0..) |*line, words, i| {
        const start: types.Ms = @intCast(i * 1000);
        line.* = .{ .start = start, .end = start + 1000, .text = words };
    }
    _ = try session.follow(.{ .title = "t" });
    try testing.expect(session.deliver(1, .{ .lyrics = .{ .arena = arena.state, .lines = lines } }));
    for ([_]struct { types.Ms, []const u8, []const u8 }{
        .{ 500, "", "c" },
        .{ 2500, "a", "e" },
        .{ 4500, "c", "" },
    }) |case| {
        const lyric = session.at(case[0]).view.lyric;
        try testing.expectEqualStrings(case[1], lyric.previous);
        try testing.expectEqualStrings(case[2], lyric.next);
    }
}

test "a song no source could be asked for is looked up again, four times and no more" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    var sequence = (try session.follow(.{ .title = "Song" })).?;
    var now: types.Ms = 1000;
    for ([_]types.Ms{ 10_000, 30_000, 60_000, 120_000 }) |wait| {
        try testing.expect(session.deliver(sequence, .offline));
        session.retryLater(now);
        try testing.expectEqual(now + wait, session.retry_due.?);
        try testing.expectEqual(null, session.takeRetry(now + wait - 1));
        now += wait;
        sequence = session.takeRetry(now).?;
        // Once, and the panel says the same until the answer comes.
        try testing.expectEqual(null, session.takeRetry(now));
        try testing.expect(session.at(null).view == .offline);
    }
    try testing.expect(session.deliver(sequence, .offline));
    session.retryLater(now);
    try testing.expectEqual(null, session.retry_due);
    // Another song has all four again.
    sequence = (try session.follow(.{ .title = "Other" })).?;
    try testing.expect(session.deliver(sequence, .offline));
    session.retryLater(now);
    try testing.expectEqual(now + 10_000, session.retry_due.?);
}

test "an answer, another song, silence and a decision drop the next try" {
    var session: Session = .init(testing.allocator);
    defer session.deinit();
    for ([_]bool{ false, true }) |found| {
        const sequence = (try session.follow(.{ .title = if (found) "Sung" else "Unsung" })).?;
        try testing.expect(session.deliver(sequence, .offline));
        session.retryLater(0);
        const retried = session.takeRetry(10_000).?;
        try testing.expect(session.deliver(retried, if (found) .{ .lyrics = try oneLine("la") } else .missing));
        session.retryLater(10_000);
        try testing.expectEqual(null, session.retry_due);
    }
    const drops = [_]?Track{ .{ .title = "Next" }, null };
    for (drops) |next| {
        const sequence = (try session.follow(.{ .title = "Song" })).?;
        try testing.expect(session.deliver(sequence, .offline));
        session.retryLater(0);
        _ = try session.follow(next);
        try testing.expectEqual(null, session.takeRetry(1_000_000));
    }
    const sequence = (try session.follow(.{ .title = "Song" })).?;
    try testing.expect(session.deliver(sequence, .offline));
    session.retryLater(0);
    // A decision about another song leaves it.
    try testing.expectEqual(null, session.decided(.{ .title = "Other" }));
    try testing.expectEqual(10_000, session.retry_due.?);
    try testing.expect(session.decided(.{ .title = "Song" }) != null);
    try testing.expectEqual(null, session.takeRetry(1_000_000));
}
