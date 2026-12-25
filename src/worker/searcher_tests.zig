const std = @import("std");
const linux = std.os.linux;
const testing = std.testing;
const types = @import("types");
const preferences = @import("preferences");
const source = @import("source");
const services = @import("lookup_tests.zig");
const qqmusic = @import("lookup_qqmusic_tests.zig");
const tests = @import("tests.zig");
const searcher = @import("searcher.zig");
const Searcher = searcher.Searcher;
const Answer = searcher.Answer;

const gpa = testing.allocator;
const io = testing.io;

/// What the services answer. A URL that holds `stalled` goes to `tests.Stalling`
/// instead. Set before the thread that reads them is asked for anything.
var replies: []const services.Reply = &.{};
var stalled: []const []const u8 = &.{};
/// How many requests were sent, stalled ones too.
var requests: std.atomic.Value(usize) = .init(0);

var underneath: source.http.Fetcher = undefined;

fn standIn(network: source.http.Fetcher) source.http.Fetcher {
    underneath = network;
    return .{ .context = &underneath, .send = serve };
}

fn serve(context: *anyopaque, allocator: std.mem.Allocator, request: source.http.Request) anyerror![]u8 {
    const network: *source.http.Fetcher = @ptrCast(@alignCast(context));
    _ = requests.fetchAdd(1, .monotonic);
    for (stalled) |part| {
        if (std.mem.find(u8, request.url, part) == null) break;
    } else if (stalled.len > 0) {
        var routed = request;
        routed.url = tests.server_url;
        return network.fetch(allocator, routed);
    }
    for (replies) |reply| {
        if (std.mem.find(u8, request.url, reply.at) == null) continue;
        if (reply.fails) |err| return err;
        return allocator.dupe(u8, reply.body);
    }
    return error.Offline;
}

fn start(options: Searcher.Options) !*Searcher {
    replies = &.{};
    stalled = &.{};
    requests.store(0, .monotonic);
    var used = options;
    used.stand_in = standIn;
    used.network = .{ .plain_http = .request };
    return Searcher.start(gpa, io, used);
}

fn find(self: *Searcher, number: u32, title: []const u8, settings: preferences.Search) !void {
    try self.find(number, title, "周杰伦", services.playing, settings);
}

fn await(self: *Searcher) !Answer {
    var fds = [_]std.posix.pollfd{.{ .fd = self.fd(), .events = std.posix.POLL.IN, .revents = 0 }};
    if (try std.posix.poll(&fds, tests.deadline_ms) != 1) return error.NoAnswerInTime;
    return self.next().?;
}

/// The next answer is the results of one source for `number`, with these song IDs.
fn expectSongs(self: *Searcher, number: u32, ids: []const []const u8) !void {
    var answer = try await(self);
    defer answer.deinit(gpa);
    try testing.expectEqual(number, answer.results.search);
    try testing.expectEqual(ids.len, answer.results.songs.len);
    for (ids, answer.results.songs) |id, found| try testing.expectEqualStrings(id, found.song.id);
}

fn expectSearched(self: *Searcher, number: u32, incomplete: bool) !void {
    var answer = try await(self);
    defer answer.deinit(gpa);
    try testing.expectEqual(number, answer.searched.search);
    try testing.expectEqual(incomplete, answer.searched.incomplete);
}

/// NetEase's lyrics for one song only.
fn neteaseLyrics(comptime id: []const u8, comptime body: []const u8) services.Reply {
    return .{ .at = "&id=" ++ id, .body = body };
}

const only_netease: preferences.Search = .{ .sources = .{
    .{ .provider = .netease }, .{ .provider = .kugou, .enabled = false }, .{ .provider = .qqmusic, .enabled = false }, .{ .provider = .lrclib, .enabled = false },
} };

test "each source answers in the chosen order, and a dead one is given only its own time" {
    var service: tests.Stalling = undefined;
    try service.init();
    defer service.listener.deinit(io);
    const self = try start(.{ .patience = 300 });
    defer self.stop();
    replies = &.{ services.kugou_one, services.kugou_words, services.lrclib_one, .{ .at = services.lrclib_lyrics, .body = "{\"syncedLyrics\":\"[00:01.00]x\"}" } };
    stalled = &.{"music.163.com"};
    try find(self, 4, "晴天", .{ .sources = .{ .{ .provider = .lrclib }, .{ .provider = .netease }, .{ .provider = .kugou }, .{ .provider = .qqmusic, .enabled = false } } });
    try expectSongs(self, 4, &.{"5"});
    try expectSongs(self, 4, &.{});
    try expectSongs(self, 4, &.{"9:k"});
    try expectSearched(self, 4, true);
}

test "a source that has nothing leaves the search complete" {
    const self = try start(.{});
    defer self.stop();
    replies = &.{ services.netease_none, services.kugou_none, qqmusic.found(""), services.lrclib_none };
    try find(self, 1, "晴天", .{});
    for (0..4) |_| try expectSongs(self, 1, &.{});
    try expectSearched(self, 1, false);
}

test "a new search ends the one before, of which no answer follows" {
    var service: tests.Stalling = undefined;
    try service.init();
    defer service.listener.deinit(io);
    const self = try start(.{});
    defer self.stop();
    replies = &.{ services.netease_one, services.netease_line, services.kugou_none, qqmusic.found(""), services.lrclib_none };
    stalled = &.{ "kugou.com", "first" };
    try find(self, 1, "first", .{});
    const connection = try service.accept();
    defer _ = linux.close(connection);
    // NetEase's answer to the first search waits unread, and Kugou's is under way.
    try find(self, 2, "second", .{});
    try expectSongs(self, 2, &.{"1"});
    for (0..3) |_| try expectSongs(self, 2, &.{});
    try expectSearched(self, 2, false);
}

test "the lyrics of a new song arrive while a search hangs, and do not end it" {
    var service: tests.Stalling = undefined;
    try service.init();
    defer service.listener.deinit(io);
    const self = try start(.{});
    defer self.stop();
    stalled = &.{"music.163.com"};
    try find(self, 1, "晴天", only_netease);
    const connection = try service.accept();
    {
        defer _ = linux.close(connection);
        var directory: tests.Directory = try .init();
        defer directory.tmp.cleanup();
        try directory.tmp.dir.writeFile(io, .{ .sub_path = "b.lrc", .data = "next" });
        const worker = try directory.start("db", tests.wholeFile);
        defer worker.stop();
        try directory.find(worker, 1, "b.flac");
        try tests.expectLyrics(worker, 1, "next");
        try testing.expectEqual(null, self.next());
    }
    // The service hangs up, and the search goes on to its end.
    try expectSongs(self, 1, &.{});
    try expectSearched(self, 1, true);
}

test "the best three are asked for, one without lyrics is left out, and a source that is off is not asked" {
    const self = try start(.{});
    defer self.stop();
    const other = "{\"id\":8,\"name\":\"別的歌\",\"artists\":[{\"name\":\"別人\"}],\"duration\":1000}";
    replies = &.{
        services.neteaseFound(other ++ "," ++ services.neteaseSong("1", "270000") ++ "," ++ services.neteaseSong("2", "270000") ++ "," ++ services.neteaseSong("3", "270000")),
        neteaseLyrics("2", services.netease_nothing.body),
        services.netease_line,
    };
    try find(self, 1, "晴天", only_netease);
    try expectSongs(self, 1, &.{ "1", "3" });
    try expectSearched(self, 1, false);
    try testing.expectEqual(4, requests.load(.monotonic));

    // What was typed need not fit: the person judges.
    replies = &.{ services.neteaseFound(other), services.netease_line };
    try find(self, 2, "晴天", only_netease);
    try expectSongs(self, 2, &.{"8"});
    try expectSearched(self, 2, false);
}

test "a result tells its first lines in the reader's script, its word times, and the text as it came" {
    const self = try start(.{ .locale = "zh_TW.UTF-8" });
    defer self.stop();
    const lines = "[00:01.00]头发\\n[00:02.00]b\\n[00:03.00]c\\n[00:04.00]d\\n[00:05.00]e\\n[00:06.00]f\\n[00:07.00]g\\n";
    replies = &.{
        services.neteaseFound(services.neteaseSong("1", "270000") ++ "," ++ services.neteaseSong("2", "270000")),
        neteaseLyrics("1", "{\"code\":200,\"lrc\":{\"lyric\":\"" ++ lines ++ "\"}}"),
        services.netease_words,
    };
    try find(self, 1, "晴天", only_netease);
    var answer = try await(self);
    defer answer.deinit(gpa);
    const lined, const worded = answer.results.songs[0..2].*;
    try testing.expectEqualStrings("晴天", lined.title);
    try testing.expectEqualStrings("周杰伦", lined.artist);
    try testing.expectEqual(270_000, lined.duration);
    try testing.expectEqual(6, lined.lines.len);
    try testing.expectEqual(1000, lined.lines[0].start);
    try testing.expectEqualStrings("頭髮", lined.lines[0].text);
    try testing.expect(std.mem.startsWith(u8, lined.payload.text, "[00:01.00]头发"));
    try testing.expect(!lined.words);
    try testing.expect(worded.words);
    try testing.expectEqualStrings("[00:01.00]译文\n", worded.payload.translation);
}

test "a preview is in the script the whole song gets" {
    const self = try start(.{ .locale = "zh_TW.UTF-8" });
    defer self.stop();
    // Japanese, though the lines shown have no kana.
    const lines = "[00:01.00]恋爱万国\\n[00:02.00]b\\n[00:03.00]c\\n[00:04.00]d\\n[00:05.00]e\\n[00:06.00]f\\n[00:07.00]また会えるまで\\n";
    replies = &.{
        services.neteaseFound(services.neteaseSong("1", "270000")),
        neteaseLyrics("1", "{\"code\":200,\"lrc\":{\"lyric\":\"" ++ lines ++ "\"}}"),
    };
    try find(self, 1, "晴天", only_netease);
    var answer = try await(self);
    defer answer.deinit(gpa);
    try testing.expectEqualStrings("恋爱万国", answer.results.songs[0].lines[0].text);
}

test "Kugou is asked for the names as typed, and not for the length of the track" {
    const self = try start(.{});
    defer self.stop();
    // "周杰伦 Jay Chou - 晴天"
    const keyword = "keyword=%E5%91%A8%E6%9D%B0%E4%BC%A6%20Jay%20Chou%20-%20%E6%99%B4%E5%A4%A9";
    replies = &.{
        .{ .at = "&duration=", .fails = error.LengthAsked },
        .{ .at = keyword, .body = services.kugou_one.body },
        services.kugou_words,
    };
    try self.find(1, "晴天", "周杰伦 Jay Chou", services.playing, .{ .sources = .{
        .{ .provider = .kugou }, .{ .provider = .netease, .enabled = false }, .{ .provider = .qqmusic, .enabled = false }, .{ .provider = .lrclib, .enabled = false },
    } });
    try expectSongs(self, 1, &.{"9:k"});
    try expectSearched(self, 1, false);
}

const picture = "data:image/png;base64,cGljdHVyZQ==";

test "a cover is a file until the next or the end, and one that cannot be had is none" {
    var directory: tests.Directory = try .init();
    defer directory.tmp.cleanup();
    const runtime_dir = directory.buffer[0..directory.length];
    const self = try start(.{ .runtime_dir = runtime_dir });
    var path: []const u8 = "";
    defer gpa.free(path);
    {
        defer self.stop();
        try self.getCover(picture);
        path = (try await(self)).cover.?;
        try std.Io.Dir.cwd().access(io, path, .{});
        try self.getCover("data:image/png;base64,*");
        try testing.expectEqual(null, (try await(self)).cover);
        try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, path, .{}));
        try self.getCover(picture);
        gpa.free(path);
        path = "";
        path = (try await(self)).cover.?;
    }
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, path, .{}));
}

test "a search does not end a cover, and once the window closed neither is answered" {
    var service: tests.Stalling = undefined;
    try service.init();
    defer service.listener.deinit(io);
    var directory: tests.Directory = try .init();
    defer directory.tmp.cleanup();
    const self = try start(.{ .runtime_dir = directory.buffer[0..directory.length] });
    defer self.stop();
    replies = &.{services.netease_none};
    stalled = &.{"example.org"};
    try self.getCover("http://example.org/a.png");
    const connection = try service.accept();
    {
        defer _ = linux.close(connection);
        try find(self, 1, "晴天", only_netease);
        // The rest of the 100 bytes promised.
        const rest: [96]u8 = @splat('.');
        try testing.expectEqual(rest.len, linux.write(connection, &rest, rest.len));
        var answer = try await(self);
        defer answer.deinit(gpa);
        try testing.expect(answer.cover != null);
    }

    try self.getCover("http://example.org/b.png");
    const second = try service.accept();
    defer _ = linux.close(second);
    try find(self, 2, "晴天", only_netease);
    self.abandon();
    try testing.expectEqual(null, self.next());
    try find(self, 3, "晴天", only_netease);
    try expectSongs(self, 3, &.{});
    try expectSearched(self, 3, false);
}
