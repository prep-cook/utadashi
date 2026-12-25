//! What the search window asks for, and that it reaches the right song.

const std = @import("std");
const link = @import("link");
const types = @import("types");
const tests = @import("tests.zig");
const Harness = tests.Harness;
const a = tests.a;
const b = tests.b;
const song = tests.song;
const for_settings = tests.for_settings;
const for_search = tests.for_search;

const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;

test "a choice made for A while B plays is A's alone, and shows when A is back" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.play(a);
    var client = try h.connect(for_search);
    defer client.deinit();
    try h.expectSong(&client, "A");
    try h.search(&client, 1, "7");
    try h.play(b);
    try h.expectNone(&client, .song);
    const sequence = h.current.sequence;
    try client.send(.{ .choose = .{ .song = h.song, .lyrics = song } });
    try h.expect(&client, .{ .chosen = .{ .song = h.song } });
    // B is not even looked up again.
    try testing.expectEqual(sequence, h.current.sequence);
    try testing.expectEqual(.missing, std.meta.activeTag(h.current.lyrics));
    h.playing = a;
    try h.awaitInUse(song);
    try testing.expectEqualStrings("chosen", h.current.lyrics.found.lines[0].text);
    try h.expect(&client, .{ .in_use = song });
    try h.play(b);
    try h.expect(&client, .{ .in_use = null });
    try testing.expectEqual(null, h.current.inUse());
}

test "a choice for the song that plays shows at once, and no lyrics takes it away" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.play(a);
    var client = try h.connect(for_search);
    defer client.deinit();
    try h.expectSong(&client, "A");
    try h.search(&client, 1, "7");
    try client.send(.{ .choose = .{ .song = h.song, .lyrics = song } });
    try h.expect(&client, .{ .chosen = .{ .song = h.song } });
    try h.expect(&client, .{ .in_use = song });
    try client.send(.{ .no_lyrics = .{ .song = h.song } });
    try h.expect(&client, .{ .chosen = .{ .song = h.song } });
    try h.expect(&client, .{ .in_use = null });
}

test "a choice is stored under a length told late, and a length that is lost stays known" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    var early = a;
    early.duration = null;
    try h.play(early);
    var client = try h.connect(for_search);
    defer client.deinit();
    try h.expectSong(&client, "A");
    h.playing = a;
    const corrected = try h.await(&client, .song);
    defer corrected.deinit();
    try testing.expectEqual(200_000, corrected.value.song.track.?.duration.?);
    h.playing = early;
    for (0..3) |_| try h.turn();
    // Another recording of the same name is another song.
    var live = a;
    live.duration = 300_000;
    try h.play(live);
    try h.search(&client, 1, "7");
    try client.send(.{ .choose = .{ .song = h.song, .lyrics = song } });
    try h.expect(&client, .{ .chosen = .{ .song = h.song } });
    try testing.expectEqual(null, h.current.inUse());
    h.playing = a;
    try h.awaitInUse(song);
}

test "a choice out of an old search is refused, also when the window is for another song now" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.play(a);
    var client = try h.connect(for_search);
    defer client.deinit();
    try h.expectSong(&client, "A");
    try h.search(&client, 1, "7");
    try h.search(&client, 2, "8");
    try client.send(.{ .choose = .{ .song = h.song, .lyrics = song } });
    try h.expectNone(&client, .chosen);
    try h.play(b);
    // Asked for again, the window is for B, and what was found for A is no choice for B.
    try testing.expect(try h.open(.search, ""));
    try h.expectSong(&client, "B");
    try client.send(.{ .choose = .{ .song = h.song, .lyrics = .{ .provider = .netease, .id = "8" } } });
    try h.expectNone(&client, .chosen);
    // For the same song it stays as it is.
    try testing.expect(try h.open(.search, ""));
    try h.expectNone(&client, .song);
}

test "a file that cannot be used is answered with the reason, and one that can is chosen for its song" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.tmp.dir.writeFile(io, .{ .sub_path = "bad.lrc", .data = "untimed" });
    try h.tmp.dir.writeFile(io, .{ .sub_path = "good.lrc", .data = "mine" });
    const bad = try std.fs.path.join(gpa, &.{ h.directory, "bad.lrc" });
    defer gpa.free(bad);
    const good = try std.fs.path.join(gpa, &.{ h.directory, "good.lrc" });
    defer gpa.free(good);
    try h.play(a);
    var client = try h.connect(for_search);
    var connected = true;
    defer if (connected) client.deinit();
    try h.expectSong(&client, "A");
    try client.send(.{ .choose_file = .{ .song = h.song, .path = "/nonexistent.lrc" } });
    try h.expect(&client, .{ .file_refused = .{ .song = h.song, .path = "/nonexistent.lrc", .reason = .unreadable } });
    try client.send(.{ .choose_file = .{ .song = h.song, .path = bad } });
    try h.expect(&client, .{ .file_refused = .{ .song = h.song, .path = bad, .reason = .no_timed_lines } });
    // The window goes and the song changes before the file has been read.
    try client.send(.{ .choose_file = .{ .song = h.song, .path = good } });
    client.deinit();
    connected = false;
    h.playing = b;
    for (0..100) |_| {
        try h.turn();
        try testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    try testing.expectEqual(null, h.current.inUse());
    h.playing = a;
    try h.awaitInUse(.{ .provider = .local, .id = good });
}

test "with nothing playing the window is told so, and nothing can be chosen" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    var client = try h.connect(for_search);
    defer client.deinit();
    try h.expectSong(&client, null);
    try client.send(.{ .no_lyrics = .{ .song = h.song } });
    try h.expectNone(&client, .chosen);
    // The window turns to the first song, and keeps that one.
    try h.play(a);
    try h.expectSong(&client, "A");
    try h.play(b);
    try h.expectNone(&client, .song);
}

test "search started again is for the song that plays now" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.play(a);
    var client = try h.connect(for_search);
    defer client.deinit();
    try h.expectSong(&client, "A");
    try h.play(b);
    try h.expectNone(&client, .song);
    var second = try h.connect(for_search);
    defer second.deinit();
    try h.expectSong(&client, "B");
}

test "the hello of a window that is shown again keeps the song it was asked for" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.play(a);
    var client = try h.connect(for_search);
    defer client.deinit();
    try h.expectSong(&client, "A");
    try client.send(.{ .closed = .search });
    for (0..3) |_| try h.turn();
    try testing.expect(try h.open(.search, ""));
    // The song changes while the window is made.
    try h.play(b);
    try client.send(for_search);
    try h.expectSong(&client, "A");
    try h.expectNone(&client, .song);
}

test "the cover follows the song, also when the player names it late" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.tmp.dir.writeFile(io, .{ .sub_path = "cover.png", .data = "picture" });
    const path = try std.fs.path.join(gpa, &.{ h.directory, "cover.png" });
    defer gpa.free(path);
    const url = try std.fmt.allocPrint(gpa, "file://{s}", .{path});
    defer gpa.free(url);
    try h.play(a);
    var client = try h.connect(for_search);
    defer client.deinit();
    try h.expect(&client, .{ .song = .{ .number = 1, .track = a, .cover = null } });
    h.cover = url;
    try h.expect(&client, .{ .song = .{ .number = 1, .track = a, .cover = path } });
    // Another that cannot be had does not leave this one standing.
    h.cover = "file:///nonexistent.png";
    try h.expect(&client, .{ .song = .{ .number = 1, .track = a, .cover = null } });
    h.cover = url;
    try h.expect(&client, .{ .song = .{ .number = 1, .track = a, .cover = path } });
    // That of the next song is not the window's.
    const other = try std.fmt.allocPrint(gpa, "file://{s}/../{s}/cover.png", .{ h.directory, h.tmp.sub_path });
    defer gpa.free(other);
    h.cover = other;
    try h.play(b);
    try h.expectNone(&client, .song);
}

/// The path of a file with lyrics, which the caller frees.
fn writeFile(h: *Harness) ![]const u8 {
    try h.tmp.dir.writeFile(io, .{ .sub_path = "mine.lrc", .data = "mine" });
    return std.fs.path.join(gpa, &.{ h.directory, "mine.lrc" });
}

/// Chooses `path`, whose check the worker then has done with its answer not taken.
fn chooseHeld(h: *Harness, client: *link.Client, path: []const u8) !void {
    h.held = true;
    try client.send(.{ .choose_file = .{ .song = h.song, .path = path } });
    for (0..3) |_| try h.turn();
    try testing.expect(h.windows.file != null);
    var fds = [_]std.posix.pollfd{.{ .fd = h.jobs.fd(), .events = std.posix.POLL.IN, .revents = 0 }};
    try testing.expectEqual(1, try std.posix.poll(&fds, 5000));
}

test "what was asked for the song before is dropped once the window is for another" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    const path = try writeFile(&h);
    defer gpa.free(path);
    try h.play(a);
    var client = try h.connect(for_search);
    defer client.deinit();
    try h.expectSong(&client, "A");
    try h.play(b);
    // Sent before the window has heard of B.
    try testing.expect(try h.open(.search, ""));
    const sequence = h.current.sequence;
    try client.send(.{ .no_lyrics = .{ .song = h.song } });
    try client.send(.{ .choose_file = .{ .song = h.song, .path = path } });
    try client.send(.{ .search = .{ .song = h.song, .number = 1, .title = "t", .artist = "" } });
    const old = h.song;
    try h.expectSong(&client, "B");
    try testing.expect(h.song != old);
    for ([_]std.meta.Tag(link.ToWindow){ .chosen, .searched }) |kind| {
        try h.expectNone(&client, kind);
    }
    try testing.expectEqual(sequence, h.current.sequence);
}

test "a file being checked is chosen for the recording whose length is told meanwhile" {
    // Told before the answer is taken, and in the same turn.
    for ([_]bool{ true, false }) |before| {
        var h: Harness = undefined;
        try h.start();
        defer h.stop();
        const path = try writeFile(&h);
        defer gpa.free(path);
        var early = a;
        early.duration = null;
        try h.play(early);
        var client = try h.connect(for_search);
        defer client.deinit();
        try h.expectSong(&client, "A");
        try chooseHeld(&h, &client, path);
        h.playing = a;
        if (before) try h.turn() else {
            // The song changes again before it was looked up, which would tell the store.
            _ = try h.current.follow(a);
            _ = try h.windows.checked(h.parts(), path, .usable);
        }
        var live = a;
        live.duration = 300_000;
        h.playing = live;
        h.held = false;
        try h.expect(&client, .{ .chosen = .{ .song = h.song } });
        try h.play(live);
        try testing.expectEqual(null, h.current.inUse());
        h.playing = a;
        try h.awaitInUse(.{ .provider = .local, .id = path });
    }
}

test "a file being checked gives way to a newer decision for the same song, and to no other" {
    for ([_]types.Track{ a, b }) |decided_for| {
        var h: Harness = undefined;
        try h.start();
        defer h.stop();
        const path = try writeFile(&h);
        defer gpa.free(path);
        try h.play(a);
        var client = try h.connect(for_search);
        defer client.deinit();
        try h.expectSong(&client, "A");
        try chooseHeld(&h, &client, path);
        // The window is opened anew, so that the same song has another number.
        try client.send(.{ .closed = .search });
        h.playing = decided_for;
        for (0..3) |_| try h.turn();
        try testing.expect(try h.open(.search, ""));
        try h.expectSong(&client, decided_for.title);
        try client.send(.{ .no_lyrics = .{ .song = h.song } });
        for (0..3) |_| try h.turn();
        h.held = false;
        if (decided_for.title[0] == 'B') {
            try h.expect(&client, .{ .chosen = .{ .song = 2 } });
            try h.expect(&client, .{ .chosen = .{ .song = 1 } });
            h.playing = a;
            try h.awaitInUse(.{ .provider = .local, .id = path });
            continue;
        }
        try h.expect(&client, .{ .chosen = .{ .song = 2 } });
        try h.expectNone(&client, .chosen);
        try h.play(b);
        try h.play(a);
        try testing.expectEqual(null, h.current.inUse());
    }
}

test "a choice that cannot be saved is told as such" {
    var h: Harness = undefined;
    try h.startWith("blocked/db");
    defer h.stop();
    try h.play(a);
    var client = try h.connect(for_search);
    defer client.deinit();
    try h.expectSong(&client, "A");
    try h.search(&client, 1, "7");
    try client.send(.{ .choose = .{ .song = h.song, .lyrics = song } });
    const message = while (true) {
        const event = try h.receive(&client);
        if (event == .message and (event.message.value == .chosen or event.message.value == .not_saved)) break event.message;
        if (event == .message) event.message.deinit();
    };
    defer message.deinit();
    try testing.expectEqualDeep(link.ToWindow{ .not_saved = .{ .song = h.song } }, message.value);
}

test "a search window that was closed is for nothing, and for what plays when it is shown again" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.play(a);
    var client = try h.connect(for_search);
    defer client.deinit();
    try h.expectSong(&client, "A");
    try h.search(&client, 1, "7");
    // The person asks for it again before the program has heard that it was closed.
    try client.send(.{ .closed = .search });
    try testing.expect(try h.open(.search, "t"));
    try client.send(.{ .choose = .{ .song = h.song, .lyrics = song } });
    try h.expect(&client, .{ .show = .{ .window = .search, .token = "t" } });
    try h.expectNone(&client, .chosen);
    try h.play(b);
    try client.send(for_search);
    try h.expectSong(&client, "B");
    try testing.expectEqual(2, h.song);
}

test "lyrics chosen for from the menu are for the song of then, when the window opens later" {
    var h: Harness = undefined;
    try h.start();
    defer h.stop();
    try h.play(a);
    var client = try h.connect(for_settings);
    defer client.deinit();
    (try h.await(&client, .state)).deinit();
    // The token is still to come when the song changes, so the song is told before the `show`.
    try h.windows.aim(&h.current);
    try h.play(b);
    try h.expectSong(&client, "A");
    try testing.expect(try h.windows.open(.search, "t", h.now));
    try h.expect(&client, .{ .show = .{ .window = .search, .token = "t" } });
    try client.send(for_search);
    try h.expectNone(&client, .song);
    // Opened anew, it is for what plays.
    try client.send(.{ .closed = .search });
    try client.send(for_search);
    try h.expectSong(&client, "B");
}
