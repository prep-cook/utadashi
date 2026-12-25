//! Kugou: search and lyrics, both at its lyric service. That one has nodes outside
//! China; the song search has none. A search lists lyric files, several of which
//! may be one recording, and a download needs the ID and access key of one, so a
//! result's ID holds both. The endpoints are unofficial, so every field of a
//! reply may be missing or of another type.

const std = @import("std");
const types = @import("types");
const lyrics = @import("lyrics");
const http = @import("http.zig");
const shared = @import("shared.zig");
const Value = std.json.Value;

/// `InvalidReply`: not the JSON expected. `ServiceRefused`: Kugou answers
/// HTTP 200 and puts its own error in `status`.
pub const Error = error{ InvalidReply, ServiceRefused };

const search_url = "https://lyrics.kugou.com/search?ver=1&man=yes&client=pc&hash=&keyword=";
const download_url = "https://lyrics.kugou.com/download?ver=1&client=pc&charset=utf8&fmt=krc";
const headers: []const [:0]const u8 = &.{ "Referer: https://www.kugou.com/", "User-Agent: Mozilla/5.0" };
/// What `status` holds on success.
const ok = 200;
/// `product_from` of the files the service recommends; others are third parties' and users'.
const official = "官方推荐歌词";
/// Between the access key and the ID it belongs to, in a result's ID.
const key_mark = ':';

pub const freeCandidates = shared.freeCandidates;
pub const freePayload = shared.freePayload;

/// The official files first, each kind in the service's order, which the matcher
/// keeps among results it judges alike. The caller frees the result with
/// `freeCandidates`.
pub fn search(gpa: std.mem.Allocator, fetcher: http.Fetcher, query: types.Query) ![]types.Candidate {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const arena = scratch.allocator();
    var url: std.Io.Writer.Allocating = .init(arena);
    try url.writer.print("{s}{s}", .{ search_url, try shared.encode(arena, try keyword(arena, query)) });
    if (query.duration) |ms| try url.writer.print("&duration={d}", .{ms});
    const reply = try request(arena, fetcher, try arena.dupeSentinel(u8, url.written(), 0));

    const entries = try array(reply.get("candidates"));
    var found: std.ArrayList(types.Candidate) = .empty;
    errdefer {
        for (found.items) |item| shared.freeCandidate(gpa, item);
        found.deinit(gpa);
    }
    for ([_]bool{ true, false }) |recommended| {
        for (entries) |value| {
            const entry = shared.object(value) orelse continue;
            if (std.mem.eql(u8, shared.string(entry.get("product_from")), official) != recommended) continue;
            const id = shared.string(entry.get("id"));
            const key = shared.string(entry.get("accesskey"));
            if (id.len == 0 or key.len == 0) continue;
            try found.ensureUnusedCapacity(gpa, 1);
            found.appendAssumeCapacity(try candidate(gpa, id, key, entry));
        }
    }
    // Files without one usable address mean the reply changed, not that nothing matched.
    if (entries.len > 0 and found.items.len == 0) return error.InvalidReply;
    return found.toOwnedSlice(gpa);
}

/// "artist - song", the order the service answers to, with two performers joined as
/// it joins those of a duet. One performer written in Chinese characters and in
/// Latin letters is asked for in the former alone: both together find nothing.
fn keyword(arena: std.mem.Allocator, query: types.Query) ![]const u8 {
    if (query.artists.len == 0) return query.title;
    var chinese = false;
    for (query.artists) |name| chinese = chinese or try holds(name, isHan);
    var names: std.ArrayList(u8) = .empty;
    for (query.artists) |name| {
        var words = std.mem.tokenizeScalar(u8, name, ' ');
        var between: []const u8 = if (names.items.len > 0) "、" else "";
        while (words.next()) |word| {
            if (chinese and !try holds(word, lyrics.match.isCjk)) continue;
            try names.print(arena, "{s}{s}", .{ between, word });
            between = " ";
        }
    }
    return arena.print("{s} - {s}", .{ names.items, query.title });
}

fn holds(text: []const u8, is: *const fn (u21) bool) !bool {
    var points = (try std.unicode.Utf8View.init(text)).iterator();
    while (points.nextCodepoint()) |point| {
        if (is(point)) return true;
    }
    return false;
}

fn isHan(point: u21) bool {
    return switch (point) {
        0x3400...0x9fff, 0xf900...0xfaff, 0x20000...0x3ffff => true,
        else => false,
    };
}

fn candidate(gpa: std.mem.Allocator, id: []const u8, key: []const u8, entry: std.json.ObjectMap) !types.Candidate {
    // In milliseconds, some entries in seconds: no song is 10 s long or 10000 s.
    const duration: ?types.Ms = switch (entry.get("duration") orelse .null) {
        .integer => |length| if (length <= 0) null else if (length < 10_000) length * std.time.ms_per_s else length,
        else => null,
    };
    const address = try gpa.print("{s}{c}{s}", .{ id, key_mark, key });
    errdefer gpa.free(address);
    const title = try gpa.dupe(u8, shared.string(entry.get("song")));
    errdefer gpa.free(title);
    return .{
        .song = .{ .provider = .kugou, .id = address },
        .title = title,
        .artist = try gpa.dupe(u8, shared.string(entry.get("singer"))),
        .duration = duration,
    };
}

/// The word-timed text when it has lines to sing, else LRC. Null when the file has
/// neither, or `id` holds no access key: the file hash of the former song search,
/// which names nothing to download. The caller frees it with `freePayload`.
pub fn fetch(gpa: std.mem.Allocator, fetcher: http.Fetcher, id: []const u8) !?types.Payload {
    const mark = std.mem.findScalar(u8, id, key_mark) orelse return null;
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const bytes = try download(scratch.allocator(), fetcher, id[0..mark], id[mark + 1 ..]);
    // Some entries have only LRC, which then comes back although KRC was asked for.
    return if (std.mem.startsWith(u8, bytes, lyrics.krc.magic))
        wordTimed(gpa, bytes)
    else
        lineTimed(gpa, bytes);
}

/// Null for a KRC file that has nothing to sing.
fn wordTimed(gpa: std.mem.Allocator, packed_bytes: []const u8) !?types.Payload {
    const text = lyrics.krc.decode(gpa, packed_bytes) catch |err| switch (err) {
        // A download cut off on its way is no answer: the next lookup asks again.
        error.Damaged, error.TooLarge => return error.InvalidReply,
        error.OutOfMemory => return error.OutOfMemory,
    };
    errdefer gpa.free(text);
    if (!try shared.singable(gpa, .{ .format = .krc, .text = text })) {
        gpa.free(text);
        return null;
    }
    return .{ .format = .krc, .text = text, .translation = try lyrics.krc.translation(gpa, text) };
}

fn lineTimed(gpa: std.mem.Allocator, text: []const u8) !?types.Payload {
    if (!try shared.singable(gpa, .{ .format = .lrc, .text = text })) return null;
    const owned = try gpa.dupe(u8, text);
    errdefer gpa.free(owned);
    return .{ .format = .lrc, .text = owned, .translation = try gpa.dupe(u8, "") };
}

/// The file with base64 removed; empty when the reply holds none.
fn download(arena: std.mem.Allocator, fetcher: http.Fetcher, id: []const u8, key: []const u8) ![]const u8 {
    const url = try arena.printSentinel("{s}&id={s}&accesskey={s}", .{
        download_url,
        try shared.encode(arena, id),
        try shared.encode(arena, key),
    }, 0);
    const reply = try request(arena, fetcher, url);
    const content = switch (reply.get("content") orelse .null) {
        .string => |content| content,
        .null => return "",
        else => return error.InvalidReply,
    };
    const decoder = std.base64.standard.Decoder;
    const bytes = try arena.alloc(u8, decoder.calcSizeForSlice(content) catch return error.InvalidReply);
    decoder.decode(bytes, content) catch return error.InvalidReply;
    return bytes;
}

fn request(arena: std.mem.Allocator, fetcher: http.Fetcher, url: [:0]const u8) !std.json.ObjectMap {
    const reply = try shared.getObject(arena, fetcher, .{ .url = url, .headers = headers });
    switch (reply.get("status") orelse .null) {
        .integer => |status| if (status != ok) return error.ServiceRefused,
        else => return error.InvalidReply,
    }
    return reply;
}

fn array(value: ?Value) Error![]const Value {
    const found = value orelse return error.InvalidReply;
    return if (found == .array) found.array.items else error.InvalidReply;
}

const testing = std.testing;

/// Answers requests with `replies` in turn and keeps what was asked.
const Recorded = struct {
    replies: []const []const u8,
    sent: usize = 0,
    urls: std.ArrayList(u8) = .empty,
    referer: bool = false,

    fn fetcher(self: *Recorded) http.Fetcher {
        return .{ .context = self, .send = send };
    }

    fn send(context: *anyopaque, gpa: std.mem.Allocator, request_sent: http.Request) anyerror![]u8 {
        const self: *Recorded = @ptrCast(@alignCast(context));
        try self.urls.print(testing.allocator, "{s}\n", .{request_sent.url});
        for (request_sent.headers) |header| {
            if (std.mem.eql(u8, header, "Referer: https://www.kugou.com/")) self.referer = true;
        }
        defer self.sent += 1;
        return gpa.dupe(u8, self.replies[self.sent]);
    }

    fn deinit(self: *Recorded) void {
        self.urls.deinit(testing.allocator);
    }
};

/// Entries of replies recorded on 2026-12-24, cut to the fields that are read. The last
/// gives its length in seconds, as some do. Between them, two that name no file.
const recorded_search =
    \\{"status":200,"candidates":[
    \\{"id":"34988004","accesskey":"383D2983B550D9A0AAB8FD92EE4E2286","song":"晴天","singer":"周杰伦","duration":269000,"krctype":2,"product_from":"第三方歌词"},
    \\{"id":"260678224","accesskey":"89B238079E1E52965F6F94872BD1D88E","song":"夜に駆ける","singer":"YOASOBI","duration":261041,"krctype":2,"product_from":"ugc"},
    \\{"id":"461810354","accesskey":"621CD430CAA35D1D7F0BB61E1EAA9C96","song":"晴天","singer":"周杰伦","duration":265072,"krctype":2,"product_from":"官方推荐歌词"},
    \\{"id":"9"},null,
    \\{"id":"91144002","accesskey":"A46FA00A690E0C49E2F004AC8AD53ACB","song":"夏日回音","singer":"柳爽","duration":242,"krctype":2,"product_from":"第三方歌词"},
    \\{"id":"1","accesskey":"A","song":null,"duration":0}]}
;

test "search reads each file, the official ones first, the rest in the service's order" {
    var recorded: Recorded = .{ .replies = &.{recorded_search} };
    defer recorded.deinit();
    const found = try search(testing.allocator, recorded.fetcher(), .{ .text = "", .title = "晴 a&b", .duration = 269_000 });
    defer freeCandidates(testing.allocator, found);

    try testing.expectEqualStrings(search_url ++ "%E6%99%B4%20a%26b&duration=269000\n", recorded.urls.items);
    try testing.expect(recorded.referer);
    try testing.expectEqual(5, found.len);
    const ids = [_][]const u8{
        "461810354:621CD430CAA35D1D7F0BB61E1EAA9C96",
        "34988004:383D2983B550D9A0AAB8FD92EE4E2286",
        "260678224:89B238079E1E52965F6F94872BD1D88E",
        "91144002:A46FA00A690E0C49E2F004AC8AD53ACB",
        "1:A",
    };
    for (ids, found) |id, item| try testing.expectEqualStrings(id, item.song.id);
    try testing.expectEqual(.kugou, found[0].song.provider);
    try testing.expectEqualStrings("晴天", found[0].title);
    try testing.expectEqualStrings("周杰伦", found[0].artist);
    try testing.expectEqual(265072, found[0].duration);
    try testing.expectEqual(242_000, found[3].duration);
    try testing.expectEqualStrings("", found[4].title);
    try testing.expectEqualStrings("", found[4].artist);
    try testing.expectEqual(null, found[4].duration);
}

/// The keyword sent for `track`, as the matcher takes it apart. Each query in turn.
fn expectKeywords(track: types.Track, want: []const []const u8) !void {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const queries = try lyrics.match.queries(state.allocator(), track);
    try testing.expectEqual(want.len, queries.len);
    for (queries, want) |query, expected| {
        var recorded: Recorded = .{ .replies = &.{"{\"status\":200,\"candidates\":[]}"} };
        defer recorded.deinit();
        const found = try search(testing.allocator, recorded.fetcher(), query);
        defer freeCandidates(testing.allocator, found);
        const sent = try state.allocator().dupe(u8, recorded.urls.items[search_url.len .. recorded.urls.items.len - 1]);
        try testing.expectEqualStrings(expected, std.Uri.percentDecodeInPlace(sent));
    }
}

test "the keyword is the artist, then the song" {
    try expectKeywords(.{ .title = "晴天", .artist = "周杰倫", .duration = 269_000 }, &.{ "周杰倫 - 晴天&duration=269000", "周杰伦 - 晴天&duration=269000" });
    try expectKeywords(.{ .title = "Shape of You", .artist = "Ed Sheeran" }, &.{"Ed Sheeran - Shape of You"});
    // Two performers as the service writes a duet.
    try expectKeywords(.{ .title = "千里之外", .artist = "周杰伦/费玉清" }, &.{"周杰伦、费玉清 - 千里之外"});
    try expectKeywords(.{ .title = "YOASOBI「夜に駆ける」 Official Music Video", .artist = "Ayase / YOASOBI" }, &.{"Ayase、YOASOBI - 夜に駆ける"});
}

test "a performer also written in Latin letters is asked for in Chinese alone" {
    try expectKeywords(.{ .title = "晴天", .artist = "周杰伦 / Jay Chou" }, &.{"周杰伦 - 晴天"});
    try expectKeywords(.{ .title = "爱人错过", .artist = "告五人 Accusefive" }, &.{"告五人 - 爱人错过"});
    // Kana beside Latin letters may be two performers.
    try expectKeywords(.{ .title = "a", .artist = "ヨルシカ / suis" }, &.{"ヨルシカ、suis - a"});
}

test "a version keeps its brackets, and a title that names the artist is sent alone" {
    try expectKeywords(.{ .title = "海阔天空 (Live)", .artist = "Beyond" }, &.{"Beyond - 海阔天空 (Live)"});
    try expectKeywords(.{ .title = "周杰伦晴天", .artist = "周杰伦" }, &.{"周杰伦晴天"});
}

test "a broken or refusing reply is a named error" {
    const cases = [_]struct { reply: []const u8, err: anyerror }{
        .{ .reply = "<html>", .err = error.InvalidReply },
        .{ .reply = "[]", .err = error.InvalidReply },
        .{ .reply = "{\"candidates\":[]}", .err = error.InvalidReply },
        .{ .reply = "{\"status\":404,\"candidates\":[]}", .err = error.ServiceRefused },
        .{ .reply = "{\"status\":200}", .err = error.InvalidReply },
        .{ .reply = "{\"status\":200,\"candidates\":{}}", .err = error.InvalidReply },
        .{ .reply = "{\"status\":200,\"candidates\":[{\"id\":\"1\"},{\"accesskey\":\"A\"}]}", .err = error.InvalidReply },
    };
    for (cases) |case| {
        var recorded: Recorded = .{ .replies = &.{case.reply} };
        defer recorded.deinit();
        try testing.expectError(case.err, search(testing.allocator, recorded.fetcher(), .{ .text = "", .title = "q" }));
    }
}

test "a download that cannot be read is a named error" {
    for ([_][]const u8{ "{\"status\":200,\"content\":1}", "{\"status\":200,\"content\":\"!!\"}" }) |reply| {
        var recorded: Recorded = .{ .replies = &.{reply} };
        defer recorded.deinit();
        try testing.expectError(error.InvalidReply, fetch(testing.allocator, recorded.fetcher(), "1:A"));
    }
}

test "a damaged packed file is a named error, so that nothing is remembered of it" {
    // Not zlib after "krc1".
    try testing.expectError(error.InvalidReply, expectFetch(answer("a3JjMWJhZA=="), null));
}

/// `[language:...]` with the translation "t", then `[0,9]<0,9,0>a`.
const packed_krc = "a3JjMTjb6rkX/j9oHHp+mIR/mqMKdVNC1jhDcqH6G2XMIGM7Y9sTS+3AXzvNi7t+7W5kS027q+WssAbVozQC0L2Y/FXBMyXv/1cww9BbHXp6U+AM7Erxp2+CP0NRRwAw8g==";
/// A KRC file whose only row is `[ti:x]`.
const untimed_krc = "a3JjMTjb6lmXht7PVDY5Jsya";
/// `[00:00.00]a`
const plain_lrc = "WzAwOjAwLjAwXWE=";

fn answer(comptime content: []const u8) []const u8 {
    return "{\"status\":200,\"content\":\"" ++ content ++ "\"}";
}

/// Fetches the result "1:B&C" with `reply` as its download.
fn expectFetch(reply: []const u8, expected: ?types.Payload) !void {
    var recorded: Recorded = .{ .replies = &.{reply} };
    defer recorded.deinit();
    const got = try fetch(testing.allocator, recorded.fetcher(), "1:B&C");
    defer if (got) |payload| freePayload(testing.allocator, payload);
    try testing.expectEqualStrings(download_url ++ "&id=1&accesskey=B%26C\n", recorded.urls.items);
    const want = expected orelse return testing.expectEqual(null, got);
    try testing.expectEqual(want.format, got.?.format);
    try testing.expectEqualStrings(want.text, got.?.text);
    try testing.expectEqualStrings(want.translation, got.?.translation);
}

test "the packed file arrives decoded, with its translation" {
    try expectFetch(answer(packed_krc), .{
        .format = .krc,
        .text = "[language:eyJjb250ZW50IjpbeyJ0eXBlIjoxLCJseXJpY0NvbnRlbnQiOltbInQiXV19XX0=]\n[0,9]<0,9,0>a",
        .translation = "[00:00.000]t\n",
    });
    try expectFetch(answer(plain_lrc), .{ .format = .lrc, .text = "[00:00.00]a" });
}

test "a file with nothing to sing is null" {
    // Empty, untimed, neither KRC nor LRC, and no file at all.
    for ([_][]const u8{ answer(""), answer(untimed_krc), answer("/w=="), "{\"status\":200}", "{\"status\":200,\"content\":null}" }) |reply| {
        try expectFetch(reply, null);
    }
}

test "a file hash of the former search names nothing, and nothing is asked" {
    var none: Recorded = .{ .replies = &.{} };
    defer none.deinit();
    try testing.expectEqual(null, try fetch(testing.allocator, none.fetcher(), "8800bedbc05e0d1c3b4a5f6e7d8c9b0a"));
    try testing.expectEqual(0, none.sent);
}
