const std = @import("std");
const testing = std.testing;
const types = @import("types");
const lyrics = @import("lyrics");
const source = @import("source");
const preferences = @import("preferences");
const storage = @import("store");
const Lookup = @import("lookup.zig").Lookup;
const Script = @import("script.zig").Script;

const gpa = testing.allocator;
const io = testing.io;

/// What the services answer to a URL that holds `at`.
pub const Reply = struct { at: []const u8, body: []const u8 = "", fails: ?anyerror = null };

pub const netease_search = "music.163.com/api/search";
pub const netease_lyrics = "music.163.com/api/song/lyric";
pub const kugou_search = "lyrics.kugou.com/search";
pub const kugou_download = "lyrics.kugou.com/download";
pub const lrclib_search = "lrclib.net/api/search";
pub const lrclib_lyrics = "lrclib.net/api/get/";

pub fn neteaseSong(comptime id: []const u8, comptime ms: []const u8) []const u8 {
    return "{\"id\":" ++ id ++ ",\"name\":\"晴天\",\"artists\":[{\"name\":\"周杰伦\"}],\"duration\":" ++ ms ++ "}";
}

pub fn neteaseFound(comptime songs: []const u8) Reply {
    return .{ .at = netease_search, .body = "{\"code\":200,\"result\":{\"songs\":[" ++ songs ++ "]}}" };
}

pub const netease_one = neteaseFound(neteaseSong("1", "270000"));
pub const netease_none: Reply = .{ .at = netease_search, .body = "{\"code\":200,\"result\":{}}" };
pub const netease_line: Reply = .{ .at = netease_lyrics, .body = "{\"code\":200,\"lrc\":{\"lyric\":\"[00:01.00]网易一行\\n\"}}" };
pub const netease_words: Reply = .{ .at = netease_lyrics, .body =
    \\{"code":200,"lrc":{"lyric":"[00:01.00]lines\n"},"yrc":{"lyric":"[1000,1000](1000,500,0)word(1500,500,0)s\n"},"ytlrc":{"lyric":"[00:01.00]译文\n"}}
};
pub const netease_nothing: Reply = .{ .at = netease_lyrics, .body = "{\"code\":200,\"nolyric\":true}" };

pub fn kugouSong(comptime id: []const u8) []const u8 {
    return "{\"id\":\"" ++ id ++ "\",\"accesskey\":\"k\",\"song\":\"晴天\",\"singer\":\"周杰伦\",\"duration\":270000}";
}

pub fn kugouFound(comptime songs: []const u8) Reply {
    return .{ .at = kugou_search, .body = "{\"status\":200,\"candidates\":[" ++ songs ++ "]}" };
}

pub const kugou_one = kugouFound(kugouSong("9"));
pub const kugou_none = kugouFound("");
/// The KRC of 酷狗, word-timed, from 1000 to 2000.
pub const kugou_words: Reply = .{ .at = kugou_download, .body =
    \\{"status":200,"content":"a3JjMTjb6kFqAkSXUCeAG8joyCn2xry8iN9CZ0eyxpG16EF+QITKfcE="}
};
/// LRC: 酷狗一行.
pub const kugou_line: Reply = .{ .at = kugou_download, .body = "{\"status\":200,\"content\":\"WzAwOjAxLjAwXemFt+eLl+S4gOihjAo=\"}" };

pub fn lrclibSong(comptime id: []const u8) []const u8 {
    return "{\"id\":" ++ id ++ ",\"trackName\":\"晴天\",\"artistName\":\"周杰伦\",\"syncedLyrics\":\"[00:01.00]x\"}";
}

pub const lrclib_one: Reply = .{ .at = lrclib_search, .body =
    \\[{"id":5,"trackName":"晴天","artistName":"周杰伦","duration":270,"syncedLyrics":"[00:01.00]x"}]
};
pub const lrclib_none: Reply = .{ .at = lrclib_search, .body = "[]" };
const lrclib_line: Reply = .{ .at = lrclib_lyrics, .body = "{\"syncedLyrics\":\"[00:01.00]lrclib line\"}" };

pub const playing: types.Track = .{ .title = "晴天", .artist = "周杰伦", .duration = 270_000 };
/// Searched for as written and, failing that, in Simplified.
pub const traditional: types.Track = .{ .title = "晴天", .artist = "周杰倫", .duration = 270_000 };
/// NetEase's answer to the Simplified query only.
const netease_simplified: Reply = .{ .at = "%E5%91%A8%E6%9D%B0%E4%BC%A6", .body = netease_one.body };

const without_qqmusic: preferences.Sources = .{ .{ .provider = .netease }, .{ .provider = .kugou }, .{ .provider = .qqmusic, .enabled = false }, .{ .provider = .lrclib } };

/// A store, a script and services that answer from `replies`; anything else is offline.
pub const Bench = struct {
    tmp: std.testing.TmpDir,
    directory: [std.Io.Dir.max_path_bytes]u8 = undefined,
    length: usize = 0,
    store: storage.Store = undefined,
    script: Script = .{ .target = null },
    /// Holds what a lookup and the test itself allocate and do not free.
    arena: std.heap.ArenaAllocator = .init(gpa),
    replies: []const Reply = &.{},
    urls: std.ArrayList([]const u8) = .empty,
    /// The requests to AMLL, apart from those to the services.
    amll: @import("lookup_amll_tests.zig").Asked = .{},
    /// Which requests had a limit of their own, and the limits.
    limited: std.ArrayList(bool) = .empty,
    limits: std.ArrayList(c_long) = .empty,
    patience: types.Ms = 3_000,
    rests: Lookup.Rests = .initFill(0),
    /// QQ Music is off, where a test does not turn it on: it would only add a request.
    sources: preferences.Sources = without_qqmusic,
    cancelled: bool = false,
    /// The song changes while the first request is answered.
    change_song: bool = false,

    pub fn init(self: *Bench) !void {
        self.* = .{ .tmp = testing.tmpDir(.{}) };
        self.length = try self.tmp.dir.realPath(io, &self.directory);
        const path = try std.fs.path.joinZ(self.arena.allocator(), &.{ self.directory[0..self.length], "db" });
        self.store = try .open(io, path);
    }

    pub fn deinit(self: *Bench) void {
        self.store.close();
        self.arena.deinit();
        self.tmp.cleanup();
    }

    /// The URL of `name` in the bench's directory.
    fn file(self: *Bench, name: []const u8) ![]const u8 {
        return self.arena.allocator().print("file://{s}/{s}", .{ self.directory[0..self.length], name });
    }

    fn send(context: *anyopaque, allocator: std.mem.Allocator, request: source.http.Request) anyerror![]u8 {
        const self: *Bench = @ptrCast(@alignCast(context));
        if (std.mem.find(u8, request.url, "amll-ttml-db") != null) return @import("lookup_amll_tests.zig").send(self, allocator, request);
        try self.urls.append(self.arena.allocator(), try self.arena.allocator().dupe(u8, request.url));
        try self.limited.append(self.arena.allocator(), request.timeout_ms != null);
        if (request.timeout_ms) |limit| try self.limits.append(self.arena.allocator(), limit);
        if (self.change_song) self.cancelled = true;
        return self.reply(allocator, request.url, error.Offline);
    }

    pub fn reply(self: *Bench, allocator: std.mem.Allocator, url: []const u8, otherwise: anyerror) anyerror![]u8 {
        for (self.replies) |one| {
            if (std.mem.find(u8, url, one.at) == null) continue;
            if (one.fails) |err| return err;
            return allocator.dupe(u8, one.body);
        }
        return otherwise;
    }

    fn isCancelled(context: *const anyopaque) bool {
        const self: *const Bench = @ptrCast(@alignCast(context));
        return self.cancelled;
    }

    pub fn lookUp(self: *Bench, track: types.Track) !types.Answer {
        self.urls.clearRetainingCapacity();
        self.amll = .{ .rests = self.amll.rests };
        self.limited.clearRetainingCapacity();
        self.limits.clearRetainingCapacity();
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        var one: Lookup = .{
            .gpa = gpa,
            .arena = scratch.allocator(),
            .io = io,
            .store = &self.store,
            .reader = .init(lyrics.lrc.parse),
            .network = .{ .context = self, .send = send },
            .cancelled = .{ .context = self, .check = isCancelled },
            .script = &self.script,
            .amll_rests = &self.amll.rests,
            .rests = &self.rests,
            .sources = self.sources,
            .track = track,
            .patience = self.patience,
        };
        return one.run(Lookup.search);
    }

    /// Looks `track` up and expects the first line, from `provider`, after `requests`.
    pub fn expect(self: *Bench, track: types.Track, provider: types.Provider, line: []const u8, requests: usize) !void {
        var answer = try self.lookUp(track);
        try testing.expect(answer == .lyrics);
        defer answer.lyrics.deinit(gpa);
        try testing.expectEqualStrings(line, answer.lyrics.lines[0].text);
        try testing.expectEqual(provider, answer.lyrics.song.?.provider);
        try testing.expectEqual(requests, self.urls.items.len);
    }

    pub fn expectNone(self: *Bench, track: types.Track, kind: std.meta.Tag(types.Answer), requests: usize) !void {
        var answer = try self.lookUp(track);
        defer if (answer == .lyrics) answer.lyrics.deinit(gpa);
        try testing.expectEqual(kind, std.meta.activeTag(answer));
        try testing.expectEqual(requests, self.urls.items.len);
    }

    fn shiftOf(self: *Bench, track: types.Track) !types.Ms {
        var answer = try self.lookUp(track);
        defer answer.lyrics.deinit(gpa);
        return answer.lyrics.adjustment;
    }
};

test "a word-timed match of high confidence is taken at once, translated and cached" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ netease_one, netease_words };
    var answer = try bench.lookUp(playing);
    defer answer.lyrics.deinit(gpa);
    try testing.expectEqual(2, bench.urls.items.len);
    const line = answer.lyrics.lines[0];
    try testing.expectEqualStrings("words", line.text);
    try testing.expectEqual(2, line.words.len);
    try testing.expectEqualStrings("译文", line.translation.?);
    try testing.expectEqualStrings("1", answer.lyrics.song.?.id);
    // Offline now: the cache answers.
    bench.replies = &.{};
    try bench.expect(playing, .netease, "words", 0);
}

test "word times are preferred over line times, and LRCLIB is not asked for the latter" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ netease_one, netease_line, kugou_one, kugou_words, lrclib_one, lrclib_line };
    try bench.expect(playing, .kugou, "酷狗", 4);
}

test "line times of the first source are kept when no source has word times" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ netease_one, netease_line, kugou_one, kugou_line, lrclib_one, lrclib_line };
    try bench.expect(playing, .netease, "网易一行", 4);
}

const lrclib_between: preferences.Sources = .{ .{ .provider = .netease }, .{ .provider = .lrclib }, .{ .provider = .kugou }, .{ .provider = .qqmusic, .enabled = false } };

test "with LRCLIB second, held line times still give way to word times at the third source" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.sources = lrclib_between;
    bench.replies = &.{ netease_one, netease_line, kugou_one, kugou_words, lrclib_one, lrclib_line };
    // LRCLIB is not asked: it cannot better line times.
    try bench.expect(playing, .kugou, "酷狗", 4);
}

test "the sources are asked in the chosen order, and a disabled one is not asked" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.sources = .{ .{ .provider = .lrclib }, .{ .provider = .kugou }, .{ .provider = .qqmusic, .enabled = false }, .{ .provider = .netease, .enabled = false } };
    bench.replies = &.{ netease_one, netease_words, kugou_one, kugou_line, lrclib_one, lrclib_line };
    try bench.expect(playing, .lrclib, "lrclib line", 4);
    for (bench.urls.items) |url| try testing.expect(std.mem.find(u8, url, "163.com") == null);
    try testing.expect(std.mem.find(u8, bench.urls.items[0], lrclib_search) != null);

    // The song a URL names is not asked for at a disabled source either.
    var named = traditional;
    named.url = "https://music.163.com/#/song?id=7";
    var answer = try bench.lookUp(named);
    defer if (answer == .lyrics) answer.lyrics.deinit(gpa);
    for (bench.urls.items) |url| try testing.expect(std.mem.find(u8, url, "163.com") == null);
}

test "a low match is asked for only when no source has a high one" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    // It says more about the version than the player does.
    const doubtful = neteaseFound("{\"id\":1,\"name\":\"晴天 (2004 Live)\",\"artists\":[{\"name\":\"周杰伦\"}],\"duration\":265500}");
    const lrclib_live: Reply = .{ .at = lrclib_search, .body =
        \\[{"id":5,"trackName":"晴天 (Live)","artistName":"周杰伦","duration":270,"syncedLyrics":"[00:01.00]x"}]
    };
    var track = playing;
    track.title = "晴天 (Live)";
    bench.replies = &.{ doubtful, netease_line, kugou_none, lrclib_live, lrclib_line };
    // Two searches at NetEase and Kugou, then LRCLIB's search and lyrics.
    try bench.expect(track, .lrclib, "lrclib line", 4);

    // A length of its own, so that nothing was decided about it yet.
    var other = track;
    other.duration = 261_000;
    bench.replies = &.{ doubtful, netease_line, kugou_none, lrclib_none };
    bench.store.cache_limit = 0;
    try bench.expect(other, .netease, "网易一行", 4);
}

test "the second query is sent when the first turns up nothing that fits" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ netease_simplified, netease_none, netease_words, kugou_none, lrclib_none };
    // Three searches, then NetEase's search and lyrics.
    try bench.expect(traditional, .netease, "words", 5);
}

test "the second query is not sent after lyrics that fit, nor when nobody answers" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    try bench.expectNone(traditional, .offline, 3);
    bench.replies = &.{ netease_one, netease_words };
    try bench.expect(traditional, .netease, "words", 2);
}

test "a source that fails or times out does not stop the others" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ .{ .at = netease_search, .fails = error.Timeout }, kugou_none, lrclib_one, lrclib_line };
    try bench.expect(playing, .lrclib, "lrclib line", 4);
}

test "a failed request answers offline and is not remembered as no lyrics" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    try bench.expectNone(playing, .offline, 3);
    // The search answers and the lyrics do not.
    bench.replies = &.{ netease_one, kugou_none, lrclib_none };
    try bench.expectNone(playing, .offline, 4);
    bench.replies = &.{ netease_one, netease_words };
    try bench.expect(playing, .netease, "words", 2);
}

test "a song nobody has is missing, and a confirmed none is not asked for again" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ netease_one, netease_nothing, kugou_none, lrclib_none };
    try bench.expectNone(playing, .missing, 4);
    try bench.expectNone(playing, .missing, 3);
}

test "a person's no-lyrics mark stops the search, whatever file is there" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    try bench.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "[00:01.00]file" });
    var track = playing;
    track.url = try bench.file("a.flac");
    try bench.store.markNoLyrics(gpa, track);
    bench.replies = &.{ netease_one, netease_words };
    try bench.expectNone(track, .missing, 0);
}

test "a person's choice wins over the file, the file over the matcher's" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    try bench.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "[00:01.00]file" });
    var track = playing;
    track.url = try bench.file("a.flac");
    const song: types.SongId = .{ .provider = .netease, .id = "7" };
    bench.replies = &.{netease_words};
    _ = try bench.store.choose(gpa, track, song, .matcher);
    try bench.store.saveLyrics(song, .{ .format = .lrc, .text = "[00:01.00]cached" }, 0);
    try bench.expect(track, .local, "file", 0);
    _ = try bench.store.choose(gpa, track, song, .person);
    try bench.expect(track, .netease, "cached", 0);
    // Chosen and not cached: asked for by its ID.
    bench.store.cache_limit = 0;
    const other: types.SongId = .{ .provider = .netease, .id = "8" };
    _ = try bench.store.choose(gpa, track, other, .person);
    try bench.expect(track, .netease, "words", 1);
}

test "a file hash of the former search shows from the cache, and else is looked up anew" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const hash: types.SongId = .{ .provider = .kugou, .id = "8800bedbc05e" };
    _ = try bench.store.choose(gpa, playing, hash, .matcher);
    try bench.store.saveLyrics(hash, .{ .format = .lrc, .text = "[00:01.00]cached" }, 0);
    try bench.expect(playing, .kugou, "cached", 0);

    var other = playing;
    other.duration = 271_000;
    _ = try bench.store.choose(gpa, other, .{ .provider = .kugou, .id = "ab12" }, .matcher);
    bench.replies = &.{ netease_none, kugou_one, kugou_words };
    try bench.expect(other, .kugou, "酷狗", 3);
}

test "showing a file keeps the online match for when the file is gone" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    var track = playing;
    track.url = try bench.file("a.flac");
    bench.replies = &.{ netease_one, netease_words };
    try bench.expect(track, .netease, "words", 2);
    try bench.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "[00:01.00]file" });
    try bench.expect(track, .local, "file", 0);

    try bench.tmp.dir.deleteFile(io, "a.lrc");
    bench.replies = &.{};
    try bench.expect(track, .netease, "words", 0);
}

test "a lyric file that cannot be read gives way to the services" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    try bench.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "no time tags" });
    var track = playing;
    track.url = try bench.file("a.flac");
    bench.replies = &.{ netease_one, netease_words };
    try bench.expect(track, .netease, "words", 2);
}

test "refused lyrics are passed over, the file beside the audio too, until none is left" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    try bench.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "[00:01.00]file" });
    var track = playing;
    track.url = try bench.file("a.flac");
    const two = comptime neteaseSong("1", "270000") ++ "," ++ neteaseSong("2", "270000");
    const second: Reply = .{ .at = "yv=1&id=2", .body = "{\"code\":200,\"lrc\":{\"lyric\":\"[00:01.00]another\\n\"}}" };
    bench.replies = &.{ neteaseFound(two), second, netease_line, kugou_none, lrclib_none };
    try bench.expect(track, .local, "file", 0);
    try bench.store.refuse(gpa, track, .{ .provider = .local, .id = "" });
    // Both results fit and the first has line times only, so the second is asked too.
    try bench.expect(track, .netease, "网易一行", 4);
    try bench.store.refuse(gpa, track, .{ .provider = .netease, .id = "1" });
    var answer = try bench.lookUp(track);
    defer answer.lyrics.deinit(gpa);
    try testing.expectEqualStrings("2", answer.lyrics.song.?.id);
    try bench.store.refuse(gpa, track, .{ .provider = .netease, .id = "2" });
    try bench.expectNone(track, .missing, 3);
}

test "a song page names its lyrics; without any there, the search runs" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    var track = playing;
    track.url = "https://music.163.com/#/song?id=7";
    bench.replies = &.{netease_words};
    try bench.expect(track, .netease, "words", 1);

    try bench.store.refuse(gpa, track, .{ .provider = .netease, .id = "7" });
    track.url = "https://music.163.com/#/song?id=8";
    // The search's result has other lyrics than the refused page's.
    bench.replies = &.{ .{ .at = "yv=1&id=8", .body = netease_nothing.body }, netease_one, .{ .at = "yv=1&id=1", .body = "{\"code\":200,\"yrc\":{\"lyric\":\"[1000,1000](1000,1000,0)other\\n\"}}" } };
    try bench.expect(track, .netease, "other", 3);
}

test "a change of song stops the lookup before its next request" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ netease_one, netease_words };
    bench.change_song = true;
    try testing.expectError(error.Cancelled, bench.lookUp(playing));
    try testing.expectEqual(1, bench.urls.items.len);
}

test "a person's song that cannot be had gives way to the file, and stays chosen" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const song: types.SongId = .{ .provider = .netease, .id = "7" };
    var track = playing;
    track.url = try bench.file("a.flac");
    _ = try bench.store.choose(gpa, track, song, .person);
    // Without a file, no other online song stands in.
    bench.replies = &.{netease_one};
    try testing.expectEqual(.offline, std.meta.activeTag(try bench.lookUp(track)));
    try testing.expectEqual(1, bench.urls.items.len);
    try bench.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "[00:01.00]file" });
    var answer = try bench.lookUp(track);
    defer answer.lyrics.deinit(gpa);
    try testing.expectEqualStrings("file", answer.lyrics.lines[0].text);
    const state = try bench.store.loadTrack(bench.arena.allocator(), track);
    try testing.expectEqualStrings("7", state.choice.?.song.id);
    try testing.expectEqual(.person, state.choice.?.by);
}

test "cached lyrics are shown when the database cannot be written" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const song: types.SongId = .{ .provider = .netease, .id = "7" };
    _ = try bench.store.choose(gpa, playing, song, .matcher);
    try bench.store.saveLyrics(song, .{ .format = .lrc, .text = "[00:01.00]cached" }, 0);
    try bench.store.db.exec("PRAGMA query_only=ON");
    try bench.expect(playing, .netease, "cached", 0);
}

test "lyrics and translation are shown in the reader's script and cached as they came" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.script.target = .taiwan;
    bench.replies = &.{ netease_one, .{ .at = netease_lyrics, .body = "{\"code\":200,\"lrc\":{\"lyric\":\"[00:01.00]听见你的声音\\n\"}," ++
        "\"tlyric\":{\"lyric\":\"[00:01.00]说过的话\\n\"}}" }, kugou_none };
    var answer = try bench.lookUp(playing);
    defer answer.lyrics.deinit(gpa);
    try testing.expectEqualStrings("聽見你的聲音", answer.lyrics.lines[0].text);
    try testing.expectEqualStrings("說過的話", answer.lyrics.lines[0].translation.?);
    try testing.expectEqualStrings("1", answer.lyrics.song.?.id);
    const cached = try bench.store.loadLyrics(bench.arena.allocator(), .{ .provider = .netease, .id = "1" }, 0);
    try testing.expectEqualStrings("[00:01.00]听见你的声音\n", cached.?.lyrics.text);
}

fn noDictionaries(_: lyrics.script.Target) error{OpenccDataMissing}!lyrics.script.Converter {
    return error.OpenccDataMissing;
}

test "without the dictionaries the original is shown" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.script = .{ .target = .taiwan, .open = noDictionaries };
    bench.replies = &.{ netease_one, netease_line, kugou_none };
    try bench.expect(playing, .netease, "网易一行", 3);
}

test "the shift kept for a song comes with its lyrics, a file's too" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ netease_one, netease_words };
    try testing.expectEqual(0, try bench.shiftOf(playing));
    try bench.store.adjust(gpa, playing, .{ .provider = .netease, .id = "1" }, 300);
    try testing.expectEqual(300, try bench.shiftOf(playing));

    try bench.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "[00:01.00]file" });
    var track = playing;
    track.url = try bench.file("a.flac");
    try bench.store.adjust(gpa, track, .{ .provider = .local, .id = "" }, -100);
    try testing.expectEqual(-100, try bench.shiftOf(track));
}

test "a cancelled lookup records nothing" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    var track = playing;
    track.url = "https://music.163.com/#/song?id=7";
    bench.replies = &.{netease_words};
    bench.change_song = true;
    try testing.expectError(error.Cancelled, bench.lookUp(track));
    const arena = bench.arena.allocator();
    try testing.expectEqual(null, (try bench.store.loadTrack(arena, track)).choice);
    try testing.expectEqual(null, try bench.store.loadLyrics(arena, .{ .provider = .netease, .id = "7" }, 0));

    // Nothing to fetch: the file beside the audio.
    try bench.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "[00:01.00]file" });
    track.url = try bench.file("a.flac");
    try testing.expectError(error.Cancelled, bench.lookUp(track));
    try testing.expectEqual(null, (try bench.store.loadTrack(arena, track)).choice);
}

test "the id in the URL goes before an earlier match, after a person's decision and the file" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    var track = playing;
    bench.replies = &.{ netease_one, netease_words };
    try bench.expect(track, .netease, "words", 2);
    track.url = "https://music.163.com/#/song?id=8";
    bench.replies = &.{netease_line};
    var answer = try bench.lookUp(track);
    defer answer.lyrics.deinit(gpa);
    try testing.expectEqualStrings("8", answer.lyrics.song.?.id);
    try testing.expectEqual(1, bench.urls.items.len);

    // Without lyrics under that id, the earlier match stays.
    track.url = "https://music.163.com/#/song?id=9";
    bench.replies = &.{netease_nothing};
    try bench.expect(track, .netease, "网易一行", 1);

    _ = try bench.store.choose(gpa, track, .{ .provider = .netease, .id = "1" }, .person);
    try bench.expect(track, .netease, "words", 0);
}

test "among equally good results of one source the word-timed one is taken" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const two = comptime neteaseSong("1", "270000") ++ "," ++ neteaseSong("2", "270000");
    bench.replies = &.{ neteaseFound(two), .{ .at = "yv=1&id=1", .body = netease_line.body }, netease_words, kugou_none, lrclib_none };
    var answer = try bench.lookUp(playing);
    defer answer.lyrics.deinit(gpa);
    try testing.expectEqualStrings("2", answer.lyrics.song.?.id);
}

test "a result further from the length is not asked for after line times" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    const two = comptime neteaseSong("1", "270000") ++ "," ++ neteaseSong("2", "275000");
    bench.replies = &.{ neteaseFound(two), .{ .at = "yv=1&id=1", .body = netease_line.body }, netease_words, kugou_none, lrclib_none };
    try bench.expect(playing, .netease, "网易一行", 3);
}

test "the shift comes from the lyrics shown, also when their choice is not saved" {
    var bench: Bench = undefined;
    try bench.init();
    defer bench.deinit();
    bench.replies = &.{ netease_one, netease_words };
    try testing.expectEqual(0, try bench.shiftOf(playing));
    try bench.store.adjust(gpa, playing, .{ .provider = .netease, .id = "1" }, 700);
    try bench.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "[00:01.00]file" });
    var track = playing;
    track.url = try bench.file("a.flac");
    try bench.store.db.exec("PRAGMA query_only = ON");
    try testing.expectEqual(0, try bench.shiftOf(track));
}
