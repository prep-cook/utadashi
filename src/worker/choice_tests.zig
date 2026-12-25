//! What a person decides about a track in the window for choosing lyrics.

const std = @import("std");
const testing = std.testing;
const types = @import("types");
const storage = @import("store");
const lookup_tests = @import("lookup_tests.zig");
const tests = @import("tests.zig");
const Worker = @import("worker.zig").Worker;
const FileState = @import("worker.zig").FileState;
const Result = @import("worker.zig").Result;

const gpa = testing.allocator;
const io = testing.io;

const a: types.Track = .{ .title = "A", .artist = "x", .duration = 200_000 };
const b: types.Track = .{ .title = "B", .artist = "x", .duration = 200_000 };
// Not a source that AMLL is asked about: these lookups have the real network.
const song: types.SongId = .{ .provider = .kugou, .id = "7" };
const payload: types.Payload = .{ .format = .lrc, .text = "[00:01.00]chosen", .translation = "[00:01.00]translated" };

/// The next answer to a lookup, those to decisions being passed over.
fn awaitLyrics(worker: *Worker) !Result {
    while (true) {
        const result = try tests.await(worker);
        if (result != .decided) return result;
        try testing.expectEqual(null, result.decided.failure);
    }
}

fn expectLine(worker: *Worker, track: types.Track, expected: ?[]const u8) !void {
    try worker.findLyrics(1, track, .{});
    var result = try awaitLyrics(worker);
    defer result.deinit(gpa);
    const answer = try result.lyrics.found;
    const line = expected orelse return testing.expectEqual(.missing, answer);
    try testing.expectEqualStrings(line, answer.lyrics.lines[0].text);
}

test "a choice for A made while B plays leaves B alone and shows when A is back, without a request" {
    var directory: tests.Directory = try .init();
    defer directory.tmp.cleanup();
    const worker = try directory.start("db", tests.wholeFile);
    defer worker.stop();
    try expectLine(worker, a, null);
    try expectLine(worker, b, null);
    try worker.choose(1, a, song, payload);
    try expectLine(worker, b, null);
    try worker.findLyrics(2, a, .{});
    var result = try awaitLyrics(worker);
    defer result.deinit(gpa);
    const found = (try result.lyrics.found).lyrics;
    try testing.expectEqualStrings("chosen", found.lines[0].text);
    try testing.expectEqualStrings("translated", found.lines[0].translation.?);
    try testing.expectEqualDeep(song, found.song.?);
}

test "a choice and a no-lyrics mark queued at shutdown are kept" {
    var directory: tests.Directory = try .init();
    defer directory.tmp.cleanup();
    {
        const worker = try tests.startGated(&directory, "db");
        const helper = helper: {
            errdefer worker.stop();
            try worker.choose(1, a, song, payload);
            try worker.choose(1, b, song, payload);
            try worker.markNoLyrics(1, b);
            break :helper try std.Thread.spawn(.{}, tests.releaseOnStop, .{worker});
        };
        worker.stop();
        helper.join();
    }
    const again = try directory.start("db", tests.wholeFile);
    defer again.stop();
    try expectLine(again, a, "chosen");
    try expectLine(again, b, null);
}

test "no lyrics hides the file beside the audio, and a choice lifts it and a refusal of that song" {
    var directory: tests.Directory = try .init();
    defer directory.tmp.cleanup();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "beside" });
    const url = try directory.join("file://", "a.flac");
    defer gpa.free(url);
    var track = a;
    track.url = url;
    const worker = try directory.start("db", tests.wholeFile);
    defer worker.stop();
    try expectLine(worker, track, "beside");
    try worker.refuse(track, song);
    try worker.markNoLyrics(1, track);
    try expectLine(worker, track, null);
    try worker.choose(1, track, song, payload);
    try expectLine(worker, track, "chosen");

    const path = try directory.join("", "db");
    defer gpa.free(path);
    var store: storage.Store = try .open(io, path);
    defer store.close();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try testing.expectEqual(0, (try store.loadTrack(arena.allocator(), track)).refused.len);
}

test "a chosen file goes before the one beside the audio, is read anew, and stays chosen while it is gone" {
    var directory: tests.Directory = try .init();
    defer directory.tmp.cleanup();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "beside" });
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "mine.lrc", .data = "mine" });
    const url = try directory.join("file://", "a.flac");
    defer gpa.free(url);
    const path = try directory.join("", "mine.lrc");
    defer gpa.free(path);
    var track = a;
    track.url = url;
    const file: types.SongId = .{ .provider = .local, .id = path };
    {
        const worker = try directory.start("db", tests.wholeFile);
        defer worker.stop();
        try worker.choose(1, track, file, null);
        try expectLine(worker, track, "mine");
    }
    const worker = try directory.start("db", tests.wholeFile);
    defer worker.stop();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "mine.lrc", .data = "changed" });
    try worker.adjust(track, file, 300);
    try worker.findLyrics(1, track, .{});
    {
        var result = try tests.await(worker);
        defer result.deinit(gpa);
        const found = (try result.lyrics.found).lyrics;
        try testing.expectEqualStrings("changed", found.lines[0].text);
        try testing.expectEqualDeep(file, found.song.?);
        try testing.expectEqual(300, found.adjustment);
    }
    try directory.tmp.dir.deleteFile(io, "mine.lrc");
    try expectLine(worker, track, "beside");
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "mine.lrc", .data = "back" });
    try expectLine(worker, track, "back");
    // As any other lyrics, it can be the wrong one.
    try worker.refuse(track, file);
    try expectLine(worker, track, "beside");
}

test "a chosen file that is also beside the audio is refused with one press" {
    var directory: tests.Directory = try .init();
    defer directory.tmp.cleanup();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "lines" });
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "a.ttml", .data = "<tt><body><p begin=\"1\" end=\"2\">words</p></body></tt>" });
    const url = try directory.join("file://", "a.flac");
    defer gpa.free(url);
    var track = a;
    track.url = url;
    const worker = try directory.start("db", tests.wholeFile);
    defer worker.stop();
    // The other file beside the audio stands in for the first, and nothing for both.
    for ([_][]const u8{ "a.ttml", "a.lrc" }, [_]?[]const u8{ "lines", null }) |name, next| {
        const path = try directory.join("", name);
        defer gpa.free(path);
        const file: types.SongId = .{ .provider = .local, .id = path };
        try worker.choose(1, track, file, null);
        try worker.refuse(track, file);
        try expectLine(worker, track, next);
    }
}

test "with the chosen file gone the services are asked, and what they have does not replace it" {
    var bench: lookup_tests.Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const path = try std.fs.path.join(bench.arena.allocator(), &.{ bench.directory[0..bench.length], "mine.lrc" });
    const track = lookup_tests.playing;
    _ = try bench.store.choose(gpa, track, .{ .provider = .local, .id = path }, .person);
    bench.replies = &.{ lookup_tests.netease_one, lookup_tests.netease_words };
    try bench.expect(track, .netease, "words", 2);
    try bench.tmp.dir.writeFile(io, .{ .sub_path = "mine.lrc", .data = "[00:01.00]mine" });
    try bench.expect(track, .local, "mine", 0);
}

test "a lookup goes before a check of a file" {
    var directory: tests.Directory = try .init();
    defer directory.tmp.cleanup();
    const worker = try tests.startGated(&directory, "db");
    defer worker.stop();
    // Runs before `stop`, which would otherwise wait for a held worker after a failure.
    defer tests.release.set(io);
    try worker.checkFile("/missing");
    try directory.find(worker, 2, "a.flac");
    tests.release.set(io);
    for ([_]std.meta.Tag(Result){ .lyrics, .lyrics, .file }) |expected| {
        var result = try tests.await(worker);
        defer result.deinit(gpa);
        try testing.expectEqual(expected, std.meta.activeTag(result));
    }
}

test "a file is checked before it is chosen" {
    var directory: tests.Directory = try .init();
    defer directory.tmp.cleanup();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "a" });
    const worker = try directory.start("db", tests.wholeFile);
    defer worker.stop();
    for ([_][]const u8{ "a.lrc", "missing" }, [_]FileState{ .usable, .unreadable }) |name, state| {
        const path = try directory.join("", name);
        defer gpa.free(path);
        try worker.checkFile(path);
        var result = try tests.await(worker);
        defer result.deinit(gpa);
        try testing.expectEqualStrings(path, result.file.path);
        try testing.expectEqual(state, result.file.state);
    }
}

test "a decision is answered under its number once it is written, or with why it was not" {
    var directory: tests.Directory = try .init();
    defer directory.tmp.cleanup();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "blocked", .data = "" });
    for ([_][]const u8{ "db", "blocked/db" }, [_]?anyerror{ null, error.DatabaseUnwritable }) |database, failure| {
        const worker = try directory.start(database, tests.wholeFile);
        defer worker.stop();
        try worker.choose(7, a, song, payload);
        try worker.markNoLyrics(8, a);
        for ([_]u32{ 7, 8 }) |number| {
            var result = try tests.await(worker);
            defer result.deinit(gpa);
            try testing.expectEqual(number, result.decided.number);
            try testing.expectEqual(failure, result.decided.failure);
        }
    }
}
