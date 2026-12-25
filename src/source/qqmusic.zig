//! QQ Music: search and lyrics. Its two real searches are of no use: the newer refused most
//! requests without an account (code 2001) and the older failed them all with status 500, both
//! seen on 2026-12-25. So the songs are those its search field suggests, up to four, and
//! a second request tells their lengths. The endpoints are unofficial, so every field of a reply
//! may be missing or of another type.

const std = @import("std");
const types = @import("types");
const lyrics = @import("lyrics");
const http = @import("http.zig");
const shared = @import("shared.zig");
const Value = std.json.Value;

/// `InvalidReply`: not the JSON expected. `ServiceRefused`: QQ Music answers
/// HTTP 200 and puts its own error in `code`.
pub const Error = error{ InvalidReply, ServiceRefused };

const search_url = "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?format=json&key=";
const songs_url = lyric_url ++ "?data=";
/// Asks for the songs of some IDs; `types` has a zero for each.
const songs_query = "{{\"songs\":{{\"module\":\"music.trackInfo.UniformRuleCtrl\",\"method\":\"CgiGetTrackInfo\"," ++
    "\"param\":{{\"ids\":[{s}],\"types\":[{s}]}}}}}}";
/// More than it suggests.
const max_songs = 10;
const lyric_url = "https://u.y.qq.com/cgi-bin/musicu.fcg";
/// Asks for the word-timed text of a song, or its LRC when it has none, and the
/// translation, all under the cipher.
const lyric_body = "{{\"lyric\":{{\"module\":\"music.musichallSong.PlayLyricInfo\",\"method\":\"GetPlayLyricInfo\"," ++
    "\"param\":{{\"songID\":{d},\"qrc\":1,\"trans\":1,\"crypt\":1}}}}}}";
const headers: []const [:0]const u8 = &.{ "Referer: https://y.qq.com/", "User-Agent: Mozilla/5.0" };
/// What stands in place of the lyrics of a song without words.
const instrumental = "此歌曲为没有填词的纯音乐";
/// What a translation has for a line that needs none, and its first line in some songs.
const untranslated = [_][]const u8{ "//", "QQ音乐享有本翻译作品的著作权" };

pub const freeCandidates = shared.freeCandidates;
pub const freePayload = shared.freePayload;

/// The caller frees the result with `freeCandidates`.
pub fn search(gpa: std.mem.Allocator, fetcher: http.Fetcher, query: []const u8) ![]types.Candidate {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    const url = try arena.printSentinel("{s}{s}", .{ search_url, try shared.encode(arena, query) }, 0);
    const reply = try accepted(try shared.getJson(arena, fetcher, .{ .url = url, .headers = headers }));
    const data = shared.object(reply.get("data")) orelse return error.InvalidReply;
    const result = shared.object(data.get("song")) orelse return error.InvalidReply;
    const list = result.get("itemlist") orelse return error.InvalidReply;
    if (list != .array) return error.InvalidReply;
    if (list.array.items.len == 0) return &.{};
    const songs = try details(arena, fetcher, list.array.items);

    var found: std.ArrayList(types.Candidate) = .empty;
    errdefer {
        for (found.items) |item| shared.freeCandidate(gpa, item);
        found.deinit(gpa);
    }
    for (songs) |value| {
        const song = shared.object(value) orelse continue;
        const id = positive(song.get("id")) orelse continue;
        try found.ensureUnusedCapacity(gpa, 1);
        found.appendAssumeCapacity(try candidate(gpa, arena, id, song));
    }
    // Songs without one usable ID mean the reply changed, not that nothing matched.
    if (songs.len > 0 and found.items.len == 0) return error.InvalidReply;
    return found.toOwnedSlice(gpa);
}

/// The songs that `suggested` names, with their lengths.
fn details(arena: std.mem.Allocator, fetcher: http.Fetcher, suggested: []const Value) ![]const Value {
    var ids: std.ArrayList(u8) = .empty;
    var zeros: std.ArrayList(u8) = .empty;
    for (suggested[0..@min(suggested.len, max_songs)]) |value| {
        const song = shared.object(value) orelse continue;
        const id = std.fmt.parseInt(u63, shared.string(song.get("id")), 10) catch continue;
        const comma = if (ids.items.len > 0) "," else "";
        try ids.print(arena, "{s}{d}", .{ comma, id });
        try zeros.print(arena, "{s}0", .{comma});
    }
    // Songs without one usable ID mean the reply changed, not that nothing matched.
    if (ids.items.len == 0) return error.InvalidReply;
    const query = try arena.print(songs_query, .{ ids.items, zeros.items });
    const url = try arena.printSentinel("{s}{s}", .{ songs_url, try shared.encode(arena, query) }, 0);
    const reply = try accepted(try shared.getJson(arena, fetcher, .{ .url = url, .headers = headers }));
    const answer = try accepted(reply.get("songs") orelse return error.InvalidReply);
    const data = shared.object(answer.get("data")) orelse return error.InvalidReply;
    const tracks = data.get("tracks") orelse return error.InvalidReply;
    return if (tracks == .array) tracks.array.items else error.InvalidReply;
}

fn candidate(gpa: std.mem.Allocator, scratch: std.mem.Allocator, id: i64, song: std.json.ObjectMap) !types.Candidate {
    const id_text = try gpa.print("{d}", .{id});
    errdefer gpa.free(id_text);
    const title = try gpa.dupe(u8, shared.string(song.get("name")));
    errdefer gpa.free(title);
    const artist = try gpa.dupe(u8, try shared.performers(scratch, song.get("singer")));
    errdefer gpa.free(artist);
    const album = shared.object(song.get("album"));
    return .{
        .song = .{ .provider = .qqmusic, .id = id_text },
        .title = title,
        .artist = artist,
        .album = try gpa.dupe(u8, if (album) |named| shared.string(named.get("name")) else ""),
        .duration = if (positive(song.get("interval"))) |seconds| seconds *| std.time.ms_per_s else null,
    };
}

/// The word-timed text when the song has one, else LRC. Null when it has neither,
/// `error.Instrumental` when it has no words. The caller frees it with `freePayload`.
pub fn fetch(gpa: std.mem.Allocator, fetcher: http.Fetcher, id: []const u8) !?types.Payload {
    const number = std.fmt.parseInt(u63, id, 10) catch return null;
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    const reply = try accepted(try shared.getJson(arena, fetcher, .{
        .url = lyric_url,
        .body = try arena.print(lyric_body, .{number}),
        .headers = headers,
    }));
    // The outer code is about the call, this one about the song.
    const answer = try accepted(reply.get("lyric") orelse return error.InvalidReply);
    const data = shared.object(answer.get("data")) orelse return error.InvalidReply;
    const packed_text = data.get("lyric") orelse return error.InvalidReply;
    if (packed_text != .string) return error.InvalidReply;

    if (packed_text.string.len == 0) return null;
    // A download cut off on its way is no answer: the next lookup asks again.
    const file = lyrics.qrc.decode(arena, packed_text.string) catch |err| switch (err) {
        error.Damaged, error.TooLarge => return error.InvalidReply,
        error.OutOfMemory => return error.OutOfMemory,
    };
    if (std.mem.find(u8, file, instrumental) != null) return error.Instrumental;
    const words = lyrics.qrc.content(file);
    const format: types.Payload.Format = if (words == null) .lrc else .qrc;
    const text = words orelse file;
    if (!try shared.singable(gpa, .{ .format = format, .text = text })) return null;
    const translation = try translated(arena, try unpacked(arena, shared.string(data.get("trans"))));
    const owned = try gpa.dupe(u8, text);
    errdefer gpa.free(owned);
    return .{ .format = format, .text = owned, .translation = try gpa.dupe(u8, translation) };
}

/// Empty for a text that is not there or does not unpack.
fn unpacked(arena: std.mem.Allocator, digits: []const u8) ![]const u8 {
    return lyrics.qrc.decode(arena, digits) catch |err| switch (err) {
        error.Damaged, error.TooLarge => "",
        error.OutOfMemory => return error.OutOfMemory,
    };
}

/// The LRC without the lines that translate nothing.
fn translated(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var kept: std.ArrayList(u8) = .empty;
    var rows = std.mem.tokenizeAny(u8, text, "\r\n");
    rows: while (rows.next()) |row| {
        const line = std.mem.trim(u8, row[if (std.mem.findScalar(u8, row, ']')) |end| end + 1 else 0..], " \t");
        for (untranslated) |mark| {
            if (std.mem.eql(u8, line, mark)) continue :rows;
        }
        try kept.print(arena, "{s}\n", .{row});
    }
    return kept.items;
}

/// The object `value` when its `code` says success.
fn accepted(value: Value) Error!std.json.ObjectMap {
    const reply = shared.object(value) orelse return error.InvalidReply;
    switch (reply.get("code") orelse .null) {
        .integer => |code| if (code != 0) return error.ServiceRefused,
        else => return error.InvalidReply,
    }
    return reply;
}

fn positive(value: ?Value) ?i64 {
    return switch (value orelse .null) {
        .integer => |number| if (number > 0) number else null,
        else => null,
    };
}

const testing = std.testing;

/// Answers with `reply`, the second request with `then`, and keeps what was asked.
const Recorded = struct {
    reply: []const u8,
    then: ?[]const u8 = null,
    asked: std.ArrayList(u8) = .empty,

    fn fetcher(self: *Recorded) http.Fetcher {
        return .{ .context = self, .send = send };
    }

    fn send(context: *anyopaque, gpa: std.mem.Allocator, request: http.Request) anyerror![]u8 {
        const self: *Recorded = @ptrCast(@alignCast(context));
        try self.asked.print(testing.allocator, "{s}\n{s}\n", .{ request.url, request.body orelse "" });
        for (request.headers) |header| try self.asked.print(testing.allocator, "{s}\n", .{header});
        defer if (self.then) |next| {
            self.reply = next;
        };
        return gpa.dupe(u8, self.reply);
    }

    fn deinit(self: *Recorded) void {
        self.asked.deinit(testing.allocator);
    }
};

/// Entries of replies recorded on 2026-12-25, cut to the fields that are read and a few
/// others. Then one that names no song, and one with nothing else.
const recorded_search =
    \\{"code":0,"data":{"album":{"count":0,"itemlist":[]},"song":{"count":3,"itemlist":[
    \\{"docid":"97773","id":"97773","mid":"0039MnYb0qxYhV","name":"晴天","singer":"周杰伦"},
    \\{"id":"238194620","name":"Shape Of You (Elephante Remix)"},{"id":5},{"id":"x"},7
    \\],"name":"单曲"}},"subcode":0}
;
const recorded_songs =
    \\{"code":0,"ts":1798172483286,"songs":{"code":0,"data":{"tracks":[
    \\{"id":97773,"name":"晴天","interval":269,"singer":[{"id":4558,"name":"周杰伦"}],"album":{"id":8220,"name":"叶惠美"}},
    \\{"id":238194620,"name":"Shape Of You (Elephante Remix)","interval":201,"singer":[{"name":"Elephante"},{"id":1},{"name":"Ed Sheeran"}]},
    \\{"id":0,"name":"b","interval":1,"singer":[]},
    \\{"id":5,"interval":"9","singer":{},"name":7,"album":3}
    \\]}}}
;

test "search asks for the songs suggested, with every performer and the length in milliseconds" {
    var recorded: Recorded = .{ .reply = recorded_search, .then = recorded_songs };
    defer recorded.deinit();
    const found = try search(testing.allocator, recorded.fetcher(), "晴 a&b");
    defer freeCandidates(testing.allocator, found);

    // Nothing but the words of the search leaves the computer, and then the songs' IDs.
    const asked_by = "\n\nReferer: https://y.qq.com/\nUser-Agent: Mozilla/5.0\n";
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const wanted = try shared.encode(arena.allocator(), "{\"songs\":{\"module\":\"music.trackInfo.UniformRuleCtrl\",\"method\":\"CgiGetTrackInfo\",\"param\":{\"ids\":[97773,238194620],\"types\":[0,0]}}}");
    const expected = try arena.allocator().print("{s}%E6%99%B4%20a%26b{s}{s}{s}{s}", .{ search_url, asked_by, songs_url, wanted, asked_by });
    try testing.expectEqualStrings(expected, recorded.asked.items);
    try testing.expectEqual(3, found.len);
    try testing.expectEqualDeep(types.Candidate{
        .song = .{ .provider = .qqmusic, .id = "97773" },
        .title = "晴天",
        .artist = "周杰伦",
        .album = "叶惠美",
        .duration = 269_000,
    }, found[0]);
    try testing.expectEqualStrings("Elephante / Ed Sheeran", found[1].artist);
    try testing.expectEqualDeep(types.Candidate{ .song = .{ .provider = .qqmusic, .id = "5" }, .title = "" }, found[2]);
}

test "a search without a match finds nothing" {
    var recorded: Recorded = .{ .reply = "{\"code\":0,\"data\":{\"song\":{\"count\":0,\"itemlist\":[]}},\"subcode\":0}", .then = "" };
    defer recorded.deinit();
    const found = try search(testing.allocator, recorded.fetcher(), "x");
    defer freeCandidates(testing.allocator, found);
    try testing.expectEqual(0, found.len);
}

test "a broken or refusing reply to a search is a named error" {
    const cases = [_]struct { reply: []const u8 = recorded_search, then: []const u8 = "", err: anyerror = error.InvalidReply }{
        .{ .reply = "<html>" },
        .{ .reply = recorded_search[0 .. recorded_search.len / 2] },
        .{ .reply = "[]" },
        .{ .reply = "{\"data\":{\"song\":{\"itemlist\":[]}}}" },
        .{ .reply = "{\"code\":2001,\"data\":{\"song\":{\"itemlist\":[]}}}", .err = error.ServiceRefused },
        .{ .reply = "{\"code\":0}" },
        .{ .reply = "{\"code\":0,\"data\":{\"song\":[]}}" },
        .{ .reply = "{\"code\":0,\"data\":{\"song\":{}}}" },
        .{ .reply = "{\"code\":0,\"data\":{\"song\":{\"itemlist\":{}}}}" },
        .{ .reply = "{\"code\":0,\"data\":{\"song\":{\"itemlist\":[{\"id\":1},{\"id\":\"-1\"},3]}}}" },
        .{ .then = "<html>" },
        .{ .then = "{\"code\":0}" },
        .{ .then = "{\"code\":0,\"songs\":{\"code\":2001}}", .err = error.ServiceRefused },
        .{ .then = "{\"code\":0,\"songs\":{\"code\":0,\"data\":{\"tracks\":3}}}" },
        .{ .then = "{\"code\":0,\"songs\":{\"code\":0,\"data\":{\"tracks\":[{\"id\":\"1\"},{\"id\":-1},3]}}}" },
    };
    for (cases) |case| {
        var recorded: Recorded = .{ .reply = case.reply, .then = case.then };
        defer recorded.deinit();
        try testing.expectError(case.err, search(testing.allocator, recorded.fetcher(), "q"));
    }
}

/// A file as the service sends it, around lines of our own.
fn wordFile(comptime lines: []const u8) []const u8 {
    return "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<QrcInfos>\n<QrcHeadInfo SaveTime=\"269\" Version=\"100\"/>\n<LyricInfo LyricCount=\"1\">\n" ++
        "<Lyric_1 LyricType=\"1\" LyricContent=\"" ++ lines ++ "\"/>\n</LyricInfo>\n</QrcInfos>";
}

/// Fetches song 97773, whose texts are `lyric` and `trans` before they are packed; an
/// empty one is sent as the empty string, as the service does.
fn expectFetch(lyric: []const u8, trans: []const u8, expected: ?types.Payload) !void {
    const gpa = testing.allocator;
    const texts = [_][]u8{
        if (lyric.len > 0) try lyrics.qrc.encode(gpa, lyric) else try gpa.dupe(u8, ""),
        if (trans.len > 0) try lyrics.qrc.encode(gpa, trans) else try gpa.dupe(u8, ""),
    };
    defer for (texts) |text| gpa.free(text);
    try expectPacked(texts[0], texts[1], expected);
}

fn expectPacked(lyric: []const u8, trans: []const u8, expected: ?types.Payload) !void {
    const gpa = testing.allocator;
    const reply = try gpa.print(
        \\{{"code":0,"ts":1798137492,"lyric":{{"code":0,"data":{{"songID":97773,"songName":"","qrc":1,"crypt":1,"lyric":"{s}","trans":"{s}","roma":""}}}}}}
    , .{ lyric, trans });
    defer gpa.free(reply);
    var recorded: Recorded = .{ .reply = reply };
    defer recorded.deinit();
    const got = try fetch(gpa, recorded.fetcher(), "97773");
    defer if (got) |payload| freePayload(gpa, payload);
    try testing.expectEqualDeep(expected, got);
    try testing.expectEqualStrings(lyric_url ++ "\n" ++
        "{\"lyric\":{\"module\":\"music.musichallSong.PlayLyricInfo\",\"method\":\"GetPlayLyricInfo\"," ++
        "\"param\":{\"songID\":97773,\"qrc\":1,\"trans\":1,\"crypt\":1}}}\n" ++
        "Referer: https://y.qq.com/\nUser-Agent: Mozilla/5.0\n", recorded.asked.items);
}

test "word-timed lyrics come with their translation, without what translates nothing" {
    const lines = "[ti:x]\n[0,900]Title(0,400) - (400,100)me(500,400)\n[1000,500]say(1000,200) (1200,0)\"hi\"(1200,300)\n";
    try expectFetch(
        wordFile(lines),
        "[ti:x]\r\n[00:00.00]QQ音乐享有本翻译作品的著作权\r\n[00:00.50]//\r\n[00:01.00]說「嗨」\r\n[00:02.00]a//\r\n",
        .{ .format = .qrc, .text = lines, .translation = "[ti:x]\n[00:01.00]說「嗨」\n[00:02.00]a//\n" },
    );
}

test "a song without word times gives its LRC" {
    try expectFetch("[00:01.00]a", "", .{ .format = .lrc, .text = "[00:01.00]a" });
}

test "a song without lyrics or with nothing timed has none, and one without words says so" {
    try expectFetch("", "", null);
    try expectFetch(wordFile("[ti:x]\n"), "", null);
    try expectFetch("<?xml version=\"1.0\"?><QrcInfos/>", "", null);
    try testing.expectError(error.Instrumental, expectFetch("[00:00:00]此歌曲为没有填词的纯音乐，请您欣赏", "", null));
}

test "lyrics that do not unpack are an error, and a translation that does not is left out" {
    const digits = try lyrics.qrc.encode(testing.allocator, "[00:01.00]a");
    defer testing.allocator.free(digits);
    try testing.expectError(error.InvalidReply, expectPacked(digits[0..16], "", null));
    try testing.expectError(error.InvalidReply, expectPacked("not hexadecimal", "", null));
    try expectPacked("", "", null);
    try expectPacked(digits, digits[0..16], .{ .format = .lrc, .text = "[00:01.00]a" });
}

test "a broken or refusing reply to a fetch is a named error, and an ID of another kind is none" {
    const cases = [_]struct { reply: []const u8, err: anyerror }{
        .{ .reply = "<html>", .err = error.InvalidReply },
        .{ .reply = "{\"code\":500001}", .err = error.ServiceRefused },
        .{ .reply = "{\"code\":0}", .err = error.InvalidReply },
        .{ .reply = "{\"code\":0,\"lyric\":{\"code\":10006}}", .err = error.ServiceRefused },
        .{ .reply = "{\"code\":0,\"lyric\":{\"code\":0}}", .err = error.InvalidReply },
        .{ .reply = "{\"code\":0,\"lyric\":{\"code\":0,\"data\":{}}}", .err = error.InvalidReply },
        .{ .reply = "{\"code\":0,\"lyric\":{\"code\":0,\"data\":{\"lyric\":1}}}", .err = error.InvalidReply },
    };
    for (cases) |case| {
        var recorded: Recorded = .{ .reply = case.reply };
        defer recorded.deinit();
        try testing.expectError(case.err, fetch(testing.allocator, recorded.fetcher(), "1"));
    }
    var unasked: Recorded = .{ .reply = "" };
    try testing.expectEqual(null, try fetch(testing.allocator, unasked.fetcher(), "1,\"x\":2"));
    try testing.expectEqual(0, unasked.asked.items.len);
}
