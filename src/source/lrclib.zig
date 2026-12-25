//! LRCLIB: search and lyrics. A public database that anyone can submit to, so
//! every field of a reply may be missing or of another type.

const std = @import("std");
const types = @import("types");
const http = @import("http.zig");
const shared = @import("shared.zig");
const Value = std.json.Value;

/// `InvalidReply`: not the JSON expected.
pub const Error = error{InvalidReply};

const search_url = "https://lrclib.net/api/search?q=";
/// A song by its ID.
const lyric_url = "https://lrclib.net/api/get/";
/// LRCLIB asks clients to name themselves.
const headers: []const [:0]const u8 = &.{"User-Agent: utadashi"};

pub const freeCandidates = shared.freeCandidates;
pub const freePayload = shared.freePayload;

/// Only songs with synced lyrics. The caller frees the result with `freeCandidates`.
pub fn search(gpa: std.mem.Allocator, fetcher: http.Fetcher, query: []const u8) ![]types.Candidate {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const root = try request(scratch.allocator(), fetcher, search_url, query);
    if (root != .array) return error.InvalidReply;

    var found: std.ArrayList(types.Candidate) = .empty;
    errdefer {
        for (found.items) |item| shared.freeCandidate(gpa, item);
        found.deinit(gpa);
    }
    var identified: usize = 0;
    for (root.array.items) |value| {
        const song = object(value) orelse continue;
        const id = switch (song.get("id") orelse .null) {
            .integer => |id| id,
            else => continue,
        };
        identified += 1;
        if (instrumental(song) or std.mem.trim(u8, string(song.get("syncedLyrics")), " \t\r\n").len == 0) continue;
        try found.ensureUnusedCapacity(gpa, 1);
        found.appendAssumeCapacity(try candidate(gpa, id, song));
    }
    // Songs without one usable ID mean the reply changed, not that nothing matched.
    if (root.array.items.len > 0 and identified == 0) return error.InvalidReply;
    return found.toOwnedSlice(gpa);
}

fn candidate(gpa: std.mem.Allocator, id: i64, song: std.json.ObjectMap) !types.Candidate {
    const id_text = try gpa.print("{d}", .{id});
    errdefer gpa.free(id_text);
    const title = try gpa.dupe(u8, string(song.get("trackName")));
    errdefer gpa.free(title);
    const artist = try gpa.dupe(u8, string(song.get("artistName")));
    errdefer gpa.free(artist);
    return .{
        .song = .{ .provider = .lrclib, .id = id_text },
        .title = title,
        .artist = artist,
        .album = try gpa.dupe(u8, string(song.get("albumName"))),
        .duration = duration(song.get("duration")),
    };
}

/// LRCLIB counts in seconds, with or without a fraction, and 0 means unknown.
fn duration(value: ?Value) ?types.Ms {
    const seconds: f64 = switch (value orelse .null) {
        .integer => |whole| @floatFromInt(whole),
        .float => |part| part,
        else => return null,
    };
    // Saturates, so an absurd number cannot trap the conversion.
    const ms = std.math.lossyCast(types.Ms, @round(seconds * std.time.ms_per_s));
    return if (ms > 0) ms else null;
}

/// The synced LRC. Null when the ID is unknown, the song is instrumental or it
/// has no line to follow. The caller frees it with `freePayload`.
pub fn fetch(gpa: std.mem.Allocator, fetcher: http.Fetcher, id: []const u8) !?types.Payload {
    var scratch: std.heap.ArenaAllocator = .init(gpa);
    defer scratch.deinit();
    const reply = request(scratch.allocator(), fetcher, lyric_url, id) catch |err| switch (err) {
        error.NotFound => return null,
        else => return err,
    };
    const song = object(reply) orelse return error.InvalidReply;

    if (instrumental(song)) return null;
    const text = switch (song.get("syncedLyrics") orelse .null) {
        .string => |text| text,
        .null => return null,
        else => return error.InvalidReply,
    };
    if (!try shared.singable(gpa, .{ .format = .lrc, .text = text })) return null;

    const owned = try gpa.dupe(u8, text);
    errdefer gpa.free(owned);
    return .{ .format = .lrc, .text = owned, .translation = try gpa.dupe(u8, "") };
}

fn instrumental(song: std.json.ObjectMap) bool {
    const value = song.get("instrumental") orelse return false;
    return value == .bool and value.bool;
}

/// GETs `base` with `argument` percent-encoded after it and returns the reply's JSON.
fn request(scratch: std.mem.Allocator, fetcher: http.Fetcher, base: []const u8, argument: []const u8) !Value {
    const url = try scratch.printSentinel("{s}{s}", .{ base, try shared.encode(scratch, argument) }, 0);
    return shared.getJson(scratch, fetcher, .{ .url = url, .headers = headers });
}

const object = shared.object;
const string = shared.string;

const testing = std.testing;

/// Answers every request with one reply and keeps what was asked.
const Recorded = struct {
    reply: anyerror![]const u8,
    url: std.ArrayList(u8) = .empty,
    named: bool = false,

    fn fetcher(self: *Recorded) http.Fetcher {
        return .{ .context = self, .send = send };
    }

    fn send(context: *anyopaque, gpa: std.mem.Allocator, sent: http.Request) anyerror![]u8 {
        const self: *Recorded = @ptrCast(@alignCast(context));
        self.url.clearRetainingCapacity();
        try self.url.appendSlice(testing.allocator, sent.url);
        self.named = sent.headers.len == 1 and std.mem.eql(u8, sent.headers[0], "User-Agent: utadashi");
        return gpa.dupe(u8, try self.reply);
    }

    fn deinit(self: *Recorded) void {
        self.url.deinit(testing.allocator);
    }
};

test "search encodes the query and reads each song" {
    var recorded: Recorded = .{ .reply =
        \\[{"id":32555359,"name":"Song","trackName":"Song","artistName":"歌手","albumName":"Album",
        \\  "duration":214.6,"instrumental":false,"plainLyrics":"a","syncedLyrics":"[00:00.00]a"},
        \\ {"id":7,"trackName":null,"artistName":3,"duration":200,"syncedLyrics":"[00:00.00]a"},
        \\ {"id":8,"duration":0,"syncedLyrics":"[00:00.00]a"},
        \\ {"id":9,"duration":"long","syncedLyrics":"[00:00.00]a"},
        \\ {"id":10,"duration":1e300,"syncedLyrics":"[00:00.00]a"},
        \\ {"id":11,"duration":-1,"syncedLyrics":"[00:00.00]a"}]
    };
    defer recorded.deinit();
    const found = try search(testing.allocator, recorded.fetcher(), "海 a&b#-._~");
    defer freeCandidates(testing.allocator, found);

    try testing.expectEqualStrings(search_url ++ "%E6%B5%B7%20a%26b%23-._~", recorded.url.items);
    try testing.expect(recorded.named);
    try testing.expectEqual(6, found.len);
    try testing.expectEqual(.lrclib, found[0].song.provider);
    try testing.expectEqualStrings("32555359", found[0].song.id);
    try testing.expectEqualStrings("Song", found[0].title);
    try testing.expectEqualStrings("歌手", found[0].artist);
    try testing.expectEqualStrings("Album", found[0].album);
    try testing.expectEqual(214600, found[0].duration);
    try testing.expectEqualStrings("", found[1].title);
    try testing.expectEqualStrings("", found[1].artist);
    try testing.expectEqualStrings("", found[1].album);
    try testing.expectEqual(200000, found[1].duration);
    try testing.expectEqual(null, found[2].duration);
    try testing.expectEqual(null, found[3].duration);
    try testing.expectEqual(std.math.maxInt(types.Ms), found[4].duration);
    try testing.expectEqual(null, found[5].duration);
}

test "search leaves out what has no synced lyrics and unusable songs" {
    const cases = [_]struct { reply: []const u8, len: usize }{
        .{ .reply = "[]", .len = 0 },
        .{ .reply = "[{\"id\":1,\"plainLyrics\":\"a\",\"syncedLyrics\":null},{\"id\":2,\"syncedLyrics\":\" \\n\"},{\"id\":3}]", .len = 0 },
        .{ .reply = "[{\"id\":1,\"instrumental\":true,\"syncedLyrics\":\"[00:00.00]a\"}]", .len = 0 },
        .{ .reply = "[1,{},{\"id\":\"x\",\"syncedLyrics\":\"[00:00.00]a\"},{\"id\":1,\"syncedLyrics\":\"[00:00.00]a\"}]", .len = 1 },
    };
    for (cases) |case| {
        var recorded: Recorded = .{ .reply = case.reply };
        defer recorded.deinit();
        const found = try search(testing.allocator, recorded.fetcher(), "q");
        defer freeCandidates(testing.allocator, found);
        try testing.expectEqual(case.len, found.len);
    }
}

test "a broken reply is a named error" {
    for ([_][]const u8{ "<html>", "{}", "[{\"songId\":1}]" }) |reply| {
        var recorded: Recorded = .{ .reply = reply };
        defer recorded.deinit();
        try testing.expectError(error.InvalidReply, search(testing.allocator, recorded.fetcher(), "q"));
    }
    for ([_][]const u8{ "<html>", "[]", "{\"syncedLyrics\":1}" }) |reply| {
        var recorded: Recorded = .{ .reply = reply };
        defer recorded.deinit();
        try testing.expectError(error.InvalidReply, fetch(testing.allocator, recorded.fetcher(), "42"));
    }
}

test "a refused request is not taken for missing lyrics" {
    var recorded: Recorded = .{ .reply = error.Refused };
    defer recorded.deinit();
    try testing.expectError(error.Refused, fetch(testing.allocator, recorded.fetcher(), "42"));
    recorded.reply = error.NotFound;
    try testing.expectEqual(null, try fetch(testing.allocator, recorded.fetcher(), "42"));
}

fn expectText(reply: []const u8, expected: ?[]const u8) !void {
    var recorded: Recorded = .{ .reply = reply };
    defer recorded.deinit();
    const got = try fetch(testing.allocator, recorded.fetcher(), "4/2");
    defer if (got) |payload| freePayload(testing.allocator, payload);
    try testing.expectEqualStrings(lyric_url ++ "4%2F2", recorded.url.items);
    try testing.expect(recorded.named);
    const want = expected orelse return testing.expectEqual(null, got);
    try testing.expectEqual(.lrc, got.?.format);
    try testing.expectEqualStrings(want, got.?.text);
    try testing.expectEqualStrings("", got.?.translation);
}

test "fetch gives the synced lyrics" {
    try expectText("{\"id\":42,\"instrumental\":false,\"syncedLyrics\":\"[00:00.00]a\"}", "[00:00.00]a");
}

test "instrumental and unsynced songs are null" {
    try expectText("{\"instrumental\":true,\"syncedLyrics\":\"[00:00.00]a\"}", null);
    try expectText("{\"plainLyrics\":\"a\",\"syncedLyrics\":null}", null);
    try expectText("{\"syncedLyrics\":\"untimed\"}", null);
}
