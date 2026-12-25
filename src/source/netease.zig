//! NetEase Cloud Music: search and lyrics. The endpoints are unofficial, so
//! every field of a reply may be missing or of another type.

const std = @import("std");
const types = @import("types");
const http = @import("http.zig");
const shared = @import("shared.zig");
const Value = std.json.Value;

/// `InvalidReply`: not the JSON expected. `ServiceRefused`: NetEase answers
/// HTTP 200 and puts its own error, such as a rate limit, in `code`.
pub const Error = error{ InvalidReply, ServiceRefused };

const search_url = "https://music.163.com/api/search/get?type=1&limit=10&s=";
/// `yv` asks for the word-timed text, `tv` for the translation.
const lyric_url = "https://music.163.com/api/song/lyric/v1?lv=1&kv=0&tv=1&yv=1&id=";
const headers: []const [:0]const u8 = &.{ "Referer: https://music.163.com", "User-Agent: Mozilla/5.0" };

/// The caller frees the result with `freeCandidates`.
pub fn search(gpa: std.mem.Allocator, fetcher: http.Fetcher, query: []const u8) ![]types.Candidate {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const reply = try request(scratch.allocator(), fetcher, search_url, query);

    const result = object(reply.get("result")) orelse return error.InvalidReply;
    // With no match NetEase leaves `songs` out.
    const songs: []const Value = switch (result.get("songs") orelse .null) {
        .array => |array| array.items,
        .null => &.{},
        else => return error.InvalidReply,
    };

    var found: std.ArrayList(types.Candidate) = .empty;
    errdefer {
        for (found.items) |item| shared.freeCandidate(gpa, item);
        found.deinit(gpa);
    }
    for (songs) |value| {
        const song = object(value) orelse continue;
        const id = switch (song.get("id") orelse .null) {
            .integer => |id| id,
            else => continue,
        };
        try found.ensureUnusedCapacity(gpa, 1);
        found.appendAssumeCapacity(try candidate(gpa, scratch.allocator(), id, song));
    }
    // Songs without one usable ID mean the reply changed, not that nothing matched.
    if (songs.len > 0 and found.items.len == 0) return error.InvalidReply;
    return found.toOwnedSlice(gpa);
}

pub const freeCandidates = shared.freeCandidates;
pub const freePayload = shared.freePayload;

fn candidate(gpa: std.mem.Allocator, scratch: std.mem.Allocator, id: i64, song: std.json.ObjectMap) !types.Candidate {
    const album = if (object(song.get("album"))) |map| string(map.get("name")) else "";
    const duration: ?types.Ms = switch (song.get("duration") orelse .null) {
        .integer => |ms| if (ms > 0) ms else null,
        else => null,
    };

    const id_text = try gpa.print("{d}", .{id});
    errdefer gpa.free(id_text);
    const title = try gpa.dupe(u8, string(song.get("name")));
    errdefer gpa.free(title);
    const artist = try gpa.dupe(u8, try shared.performers(scratch, song.get("artists")));
    errdefer gpa.free(artist);
    const aliases = try otherTitles(gpa, song);
    errdefer {
        for (aliases) |alias| gpa.free(alias);
        gpa.free(aliases);
    }
    return .{
        .song = .{ .provider = .netease, .id = id_text },
        .title = title,
        .aliases = aliases,
        .artist = artist,
        .album = try gpa.dupe(u8, album),
        .duration = duration,
    };
}

/// `alias` holds other names and subtitles, `transNames` translations of the title.
fn otherTitles(gpa: std.mem.Allocator, song: std.json.ObjectMap) ![]const []const u8 {
    var titles: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (titles.items) |title| gpa.free(title);
        titles.deinit(gpa);
    }
    for ([_][]const u8{ "alias", "transNames" }) |field| {
        const value = song.get(field) orelse continue;
        if (value != .array) continue;
        for (value.array.items) |item| {
            const title = string(item);
            if (title.len == 0) continue;
            try titles.ensureUnusedCapacity(gpa, 1);
            titles.appendAssumeCapacity(try gpa.dupe(u8, title));
        }
    }
    return titles.toOwnedSlice(gpa);
}

/// The word-timed text when it has lines to sing, else the LRC. Null when the
/// song has neither, `error.Instrumental` when it has no words to sing. The caller frees
/// it with `freePayload`.
pub fn fetch(gpa: std.mem.Allocator, fetcher: http.Fetcher, id: []const u8) !?types.Payload {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const reply = try request(scratch.allocator(), fetcher, lyric_url, id);

    if (isTrue(reply.get("pureMusic"))) return error.Instrumental;
    if (isTrue(reply.get("nolyric"))) return null;
    const format: types.Payload.Format, const text: []const u8 = for ([_]types.Payload.Format{ .yrc, .lrc }) |format| {
        const text = try lyricText(reply, @tagName(format));
        if (try shared.singable(gpa, .{ .format = format, .text = text })) break .{ format, text };
    } else return null;

    // `ytlrc` carries the word-timed line times, `tlyric` those of the LRC.
    var translation = if (format == .yrc) try lyricText(reply, "ytlrc") else "";
    if (translation.len == 0) translation = try lyricText(reply, "tlyric");

    const owned = try gpa.dupe(u8, text);
    errdefer gpa.free(owned);
    return .{ .format = format, .text = owned, .translation = try gpa.dupe(u8, translation) };
}

fn isTrue(value: ?std.json.Value) bool {
    const found = value orelse return false;
    return found == .bool and found.bool;
}

/// The text of `{"lyric": "..."}` under `key`, empty when the reply has none.
fn lyricText(reply: std.json.ObjectMap, key: []const u8) Error![]const u8 {
    const block = switch (reply.get(key) orelse .null) {
        .object => |map| map,
        .null => return "",
        else => return error.InvalidReply,
    };
    return switch (block.get("lyric") orelse .null) {
        .string => |text| text,
        .null => "",
        else => error.InvalidReply,
    };
}

/// GETs `base` with `argument` percent-encoded after it and returns the reply's object.
fn request(scratch: std.mem.Allocator, fetcher: http.Fetcher, base: []const u8, argument: []const u8) !std.json.ObjectMap {
    const url = try scratch.printSentinel("{s}{s}", .{ base, try shared.encode(scratch, argument) }, 0);
    const reply = try shared.getObject(scratch, fetcher, .{ .url = url, .headers = headers });
    switch (reply.get("code") orelse .null) {
        .integer => |code| if (code != 200) return error.ServiceRefused,
        else => return error.InvalidReply,
    }
    return reply;
}

const object = shared.object;
const string = shared.string;

const testing = std.testing;

/// Answers every request with one reply and keeps what was asked.
const Recorded = struct {
    reply: []const u8,
    url: std.ArrayList(u8) = .empty,
    referer: bool = false,

    fn fetcher(self: *Recorded) http.Fetcher {
        return .{ .context = self, .send = send };
    }

    fn send(context: *anyopaque, gpa: std.mem.Allocator, sent: http.Request) anyerror![]u8 {
        const self: *Recorded = @ptrCast(@alignCast(context));
        self.url.clearRetainingCapacity();
        try self.url.appendSlice(testing.allocator, sent.url);
        for (sent.headers) |header| {
            if (std.mem.eql(u8, header, "Referer: https://music.163.com")) self.referer = true;
        }
        return gpa.dupe(u8, self.reply);
    }

    fn deinit(self: *Recorded) void {
        self.url.deinit(testing.allocator);
    }
};

test "search encodes the query and reads each song" {
    var recorded: Recorded = .{ .reply =
        \\{"code":200,"result":{"songCount":3,"songs":[
        \\{"id":3440441479,"name":"Song","alias":["Other",3,""],"transNames":["歌"],"duration":270738,"album":{"name":"Album"},
        \\ "artists":[{"name":"One"},{"name":""},null,{"name":"Two"}]},
        \\{"id":7,"name":null,"duration":"long","album":null,"artists":{}},{"id":8,"duration":0}]}}
    };
    defer recorded.deinit();
    const found = try search(testing.allocator, recorded.fetcher(), "海 a&b#-._~");
    defer freeCandidates(testing.allocator, found);

    try testing.expectEqualStrings(search_url ++ "%E6%B5%B7%20a%26b%23-._~", recorded.url.items);
    try testing.expect(recorded.referer);
    try testing.expectEqual(3, found.len);
    try testing.expectEqualStrings("3440441479", found[0].song.id);
    try testing.expectEqualStrings("Song", found[0].title);
    try testing.expectEqualStrings("One / Two", found[0].artist);
    try testing.expectEqual(2, found[0].aliases.len);
    try testing.expectEqualStrings("Other", found[0].aliases[0]);
    try testing.expectEqualStrings("歌", found[0].aliases[1]);
    try testing.expectEqualStrings("Album", found[0].album);
    try testing.expectEqual(270738, found[0].duration);
    try testing.expectEqualStrings("", found[1].title);
    try testing.expectEqualStrings("", found[1].artist);
    try testing.expectEqualStrings("", found[1].album);
    try testing.expectEqual(null, found[1].duration);
    try testing.expectEqual(null, found[2].duration);
}

test "a search with no match is empty and unusable songs are skipped" {
    const cases = [_]struct { reply: []const u8, len: usize }{
        .{ .reply = "{\"code\":200,\"result\":{\"songCount\":0}}", .len = 0 },
        .{ .reply = "{\"code\":200,\"result\":{\"songs\":null}}", .len = 0 },
        .{ .reply = "{\"code\":200,\"result\":{\"songs\":[1,{},{\"id\":\"x\"},{\"id\":1}]}}", .len = 1 },
    };
    for (cases) |case| {
        var recorded: Recorded = .{ .reply = case.reply };
        defer recorded.deinit();
        const found = try search(testing.allocator, recorded.fetcher(), "q");
        defer freeCandidates(testing.allocator, found);
        try testing.expectEqual(case.len, found.len);
    }
}

test "a broken or refusing reply is a named error" {
    const cases = [_]struct { reply: []const u8, err: anyerror }{
        .{ .reply = "<html>", .err = error.InvalidReply },
        .{ .reply = "[]", .err = error.InvalidReply },
        .{ .reply = "{\"result\":{}}", .err = error.InvalidReply },
        .{ .reply = "{\"code\":\"200\",\"result\":{}}", .err = error.InvalidReply },
        .{ .reply = "{\"code\":405,\"msg\":\"busy\"}", .err = error.ServiceRefused },
        .{ .reply = "{\"code\":200}", .err = error.InvalidReply },
        .{ .reply = "{\"code\":200,\"result\":{\"songs\":{}}}", .err = error.InvalidReply },
        .{ .reply = "{\"code\":200,\"result\":{\"songs\":[{\"songId\":1}]}}", .err = error.InvalidReply },
    };
    for (cases) |case| {
        var recorded: Recorded = .{ .reply = case.reply };
        defer recorded.deinit();
        try testing.expectError(case.err, search(testing.allocator, recorded.fetcher(), "q"));
    }
}

fn expectPayload(reply: []const u8, expected: ?types.Payload) !void {
    var recorded: Recorded = .{ .reply = reply };
    defer recorded.deinit();
    const got = try fetch(testing.allocator, recorded.fetcher(), "42");
    defer if (got) |payload| freePayload(testing.allocator, payload);
    try testing.expectEqualStrings(lyric_url ++ "42", recorded.url.items);
    const want = expected orelse return testing.expectEqual(null, got);
    try testing.expectEqual(want.format, got.?.format);
    try testing.expectEqualStrings(want.text, got.?.text);
    try testing.expectEqualStrings(want.translation, got.?.translation);
}

test "word-timed text comes with the translation on its times" {
    try expectPayload(
        \\{"code":200,"yrc":{"lyric":"[0,1](0,1,0)a"},"lrc":{"lyric":"[00:00.00]a"},
        \\"ytlrc":{"lyric":"yt"},"tlyric":{"lyric":"t"}}
    , .{ .format = .yrc, .text = "[0,1](0,1,0)a", .translation = "yt" });
    try expectPayload(
        \\{"code":200,"yrc":{"lyric":"[0,1](0,1,0)a"},"tlyric":{"lyric":"t"}}
    , .{ .format = .yrc, .text = "[0,1](0,1,0)a", .translation = "t" });
}

test "LRC serves when the word-timed text is missing or unreadable" {
    try expectPayload(
        \\{"code":200,"pureMusic":false,"lrc":{"lyric":"[00:00.00]a"},"ytlrc":{"lyric":"yt"},"tlyric":{"lyric":"t"}}
    , .{ .format = .lrc, .text = "[00:00.00]a", .translation = "t" });
    try expectPayload(
        \\{"code":200,"yrc":{"lyric":"changed"},"lrc":{"lyric":"[00:00.00]a"},"tlyric":null}
    , .{ .format = .lrc, .text = "[00:00.00]a" });
}

test "a song without lyrics is null, and one without words says so" {
    try expectPayload("{\"code\":200,\"uncollected\":true}", null);
    try expectPayload("{\"code\":200,\"lrc\":{\"lyric\":null},\"yrc\":{}}", null);
    try expectPayload("{\"code\":200,\"lrc\":{\"lyric\":\"{\\\"t\\\":0}\\nuntimed\"}}", null);
    try expectPayload("{\"code\":200,\"nolyric\":true,\"lrc\":{\"lyric\":\"[00:00.00]a\"}}", null);
    try testing.expectError(error.Instrumental, expectPayload("{\"code\":200,\"pureMusic\":true,\"lrc\":{\"lyric\":\"[00:00.00]a\"}}", null));
}

test "a lyric field of another type is a named error" {
    for ([_][]const u8{ "{\"code\":200,\"lrc\":\"a\"}", "{\"code\":200,\"lrc\":{\"lyric\":1}}" }) |reply| {
        var recorded: Recorded = .{ .reply = reply };
        defer recorded.deinit();
        try testing.expectError(error.InvalidReply, fetch(testing.allocator, recorded.fetcher(), "42"));
    }
}
