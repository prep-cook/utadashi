//! AMLL TTML DB (github.com/amll-dev/amll-ttml-db, CC0): hand-timed lyrics by NetEase's and
//! QQ Music's own song numbers. A file it does not have answers 404.

const std = @import("std");
const types = @import("types");
const lyrics = @import("lyrics");
const http = @import("http.zig");

/// The repository, and a mirror of it for where the first cannot be reached.
pub const Base = enum {
    github,
    jsdelivr,

    fn url(base: Base) []const u8 {
        return switch (base) {
            .github => "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main",
            .jsdelivr => "https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main",
        };
    }
};

/// Longer than any number or songmid of either service.
const max_id = 32;

/// Whether the request failed on the way, so that another base may still answer.
pub fn unreachableBy(err: anyerror) bool {
    return switch (err) {
        error.Offline, error.Timeout, error.TransferFailed => true,
        else => false,
    };
}

/// The TTML of a NetEase or QQ Music song. Null when AMLL has confirmed that it has none
/// with word times. An error is no answer. The caller frees the result.
pub fn fetch(gpa: std.mem.Allocator, fetcher: http.Fetcher, base: Base, song: types.SongId) !?[]u8 {
    const folder, const digits_only = switch (song.provider) {
        .netease => .{ "ncm-lyrics", true },
        // A number or a songmid.
        .qqmusic => .{ "qq-lyrics", false },
        .kugou, .lrclib, .local => return null,
    };
    // It goes into the address.
    if (song.id.len == 0 or song.id.len > max_id) return null;
    for (song.id) |char| {
        if (!std.ascii.isDigit(char) and (digits_only or !std.ascii.isAlphabetic(char))) return null;
    }
    const url = try gpa.printSentinel("{s}/{s}/{s}.ttml", .{ base.url(), folder, song.id }, 0);
    defer gpa.free(url);
    const body = fetcher.fetch(gpa, .{ .url = url }) catch |err| switch (err) {
        error.NotFound => return null,
        else => return err,
    };
    errdefer gpa.free(body);
    if (try timesWords(gpa, body)) return body;
    gpa.free(body);
    return null;
}

/// A reply that is not TTML is an error, such as the page of a network that wants a login.
fn timesWords(gpa: std.mem.Allocator, body: []const u8) !bool {
    var parsed = lyrics.payload.parse(gpa, .{ .format = .ttml, .text = body }) catch |err| switch (err) {
        error.NoTimedLines => return false,
        else => return err,
    };
    defer parsed.deinit(gpa);
    for (parsed.lines) |line| {
        if (line.words.len > 0) return true;
    }
    return false;
}

const testing = std.testing;

/// Answers every request with `reply` and keeps the addresses.
const Recorded = struct {
    reply: []const u8 = "",
    fails: ?anyerror = null,
    asked: std.ArrayList(u8) = .empty,

    fn fetcher(self: *Recorded) http.Fetcher {
        return .{ .context = self, .send = send };
    }

    fn send(context: *anyopaque, gpa: std.mem.Allocator, request: http.Request) anyerror![]u8 {
        const self: *Recorded = @ptrCast(@alignCast(context));
        try self.asked.appendSlice(testing.allocator, request.url);
        try self.asked.append(testing.allocator, '\n');
        if (self.fails) |err| return err;
        return gpa.dupe(u8, self.reply);
    }
};

const timed = "<tt><body><p begin=\"1\" end=\"2\"><span begin=\"1\" end=\"2\">made up</span></p></body></tt>";

fn expectFetch(recorded: *Recorded, base: Base, song: types.SongId, expected: ?[]const u8, asked: []const u8) !void {
    defer recorded.asked.clearAndFree(testing.allocator);
    const got = try fetch(testing.allocator, recorded.fetcher(), base, song);
    defer if (got) |body| testing.allocator.free(body);
    if (expected) |body| try testing.expectEqualStrings(body, got.?) else try testing.expectEqual(null, got);
    try testing.expectEqualStrings(asked, recorded.asked.items);
}

test "a song is asked for by its service's folder and number, at either base" {
    var recorded: Recorded = .{ .reply = timed };
    try expectFetch(&recorded, .github, .{ .provider = .netease, .id = "27646205" }, timed, "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/ncm-lyrics/27646205.ttml\n");
    try expectFetch(&recorded, .jsdelivr, .{ .provider = .qqmusic, .id = "000zi9gH0OEMMu" }, timed, "https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/qq-lyrics/000zi9gH0OEMMu.ttml\n");
}

test "what is no number of the service is never put into an address" {
    var recorded: Recorded = .{ .reply = timed };
    for ([_]types.SongId{
        .{ .provider = .netease, .id = "" },
        .{ .provider = .netease, .id = "12a" },
        .{ .provider = .netease, .id = "111111111111111111111111111111111" },
        .{ .provider = .qqmusic, .id = "../x" },
        .{ .provider = .qqmusic, .id = "1?a=2" },
        .{ .provider = .kugou, .id = "1" },
        .{ .provider = .lrclib, .id = "1" },
    }) |song| try expectFetch(&recorded, .github, song, null, "");
}

test "a missing file and one without word times are none, anything else that is not TTML is an error" {
    const song: types.SongId = .{ .provider = .netease, .id = "1" };
    const address = "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/ncm-lyrics/1.ttml\n";
    for ([_][]const u8{
        "<tt><body></body></tt>",
        "<tt><body><p begin=\"1\" end=\"2\">lines only</p></body></tt>",
    }) |body| {
        var recorded: Recorded = .{ .reply = body };
        try expectFetch(&recorded, .github, song, null, address);
    }
    var recorded: Recorded = .{ .fails = error.NotFound };
    try expectFetch(&recorded, .github, song, null, address);
    for ([_]anyerror{ error.Offline, error.Refused }) |err| {
        recorded = .{ .fails = err };
        defer recorded.asked.deinit(testing.allocator);
        try testing.expectError(err, fetch(testing.allocator, recorded.fetcher(), .github, song));
    }
    recorded = .{ .reply = "<html><p>sign in" };
    defer recorded.asked.deinit(testing.allocator);
    try testing.expectError(error.InvalidXml, fetch(testing.allocator, recorded.fetcher(), .github, song));
}
