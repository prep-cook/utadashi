//! What the online providers share: reading loosely typed JSON replies and
//! releasing what they hand out.

const std = @import("std");
const types = @import("types");
const lyrics = @import("lyrics");
const http = @import("http.zig");
const Value = std.json.Value;

/// The JSON of the reply to `request`, which lives in `scratch`.
pub fn getJson(scratch: std.mem.Allocator, fetcher: http.Fetcher, request: http.Request) !Value {
    const body = try fetcher.fetch(scratch, request);
    return std.json.parseFromSliceLeaky(Value, scratch, body, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidReply,
    };
}

/// `getJson` for a reply that has to be an object.
pub fn getObject(scratch: std.mem.Allocator, fetcher: http.Fetcher, request: http.Request) !std.json.ObjectMap {
    return object(try getJson(scratch, fetcher, request)) orelse error.InvalidReply;
}

/// `text` percent-encoded for a query argument.
pub fn encode(scratch: std.mem.Allocator, text: []const u8) ![]const u8 {
    var encoded: std.Io.Writer.Allocating = .init(scratch);
    try std.Uri.Component.percentEncode(&encoded.writer, text, unreserved);
    return encoded.written();
}

/// RFC 3986's unreserved characters.
fn unreserved(char: u8) bool {
    return std.ascii.isAlphanumeric(char) or std.mem.findScalar(u8, "-._~", char) != null;
}

pub fn object(value: ?Value) ?std.json.ObjectMap {
    const found = value orelse return null;
    return if (found == .object) found.object else null;
}

pub fn string(value: ?Value) []const u8 {
    const found = value orelse return "";
    return if (found == .string) found.string else "";
}

/// The names in a list of performers, joined; empty when it is none.
pub fn performers(scratch: std.mem.Allocator, value: ?Value) ![]const u8 {
    const found = value orelse return "";
    if (found != .array) return "";
    var names: std.ArrayList(u8) = .empty;
    for (found.array.items) |performer| {
        const name = string((object(performer) orelse continue).get("name"));
        if (name.len == 0) continue;
        if (names.items.len > 0) try names.appendSlice(scratch, " / ");
        try names.appendSlice(scratch, name);
    }
    return names.items;
}

/// Credits or untimed text alone are not lyrics the panel can follow.
pub fn singable(gpa: std.mem.Allocator, payload: types.Payload) !bool {
    var parsed = lyrics.payload.parse(gpa, payload) catch |err| switch (err) {
        error.NoTimedLines, error.InvalidUtf8 => return false,
        else => return err,
    };
    parsed.deinit(gpa);
    return true;
}

/// A line-timed payload that owns a copy of `text`; null when it is not `singable`.
pub fn lineTimed(gpa: std.mem.Allocator, text: []const u8) !?types.Payload {
    if (!try singable(gpa, .{ .format = .lrc, .text = text })) return null;
    const owned = try gpa.dupe(u8, text);
    errdefer gpa.free(owned);
    return .{ .format = .lrc, .text = owned, .translation = try gpa.dupe(u8, "") };
}

pub fn freeCandidates(gpa: std.mem.Allocator, candidates: []const types.Candidate) void {
    for (candidates) |item| freeCandidate(gpa, item);
    gpa.free(candidates);
}

pub fn freeCandidate(gpa: std.mem.Allocator, item: types.Candidate) void {
    gpa.free(item.song.id);
    gpa.free(item.title);
    for (item.aliases) |alias| gpa.free(alias);
    gpa.free(item.aliases);
    gpa.free(item.artist);
    gpa.free(item.album);
}

pub fn freePayload(gpa: std.mem.Allocator, payload: types.Payload) void {
    gpa.free(payload.text);
    gpa.free(payload.translation);
}
