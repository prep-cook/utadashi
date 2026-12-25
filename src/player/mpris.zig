//! Reads what an MPRIS player sends. Everything from the bus is checked here.

const std = @import("std");
const types = @import("types");
const bus = @import("bus");
const selection = @import("selection.zig");
const tracking = @import("tracker.zig");
const Snapshot = tracking.Snapshot;

const Ms = types.Ms;

/// Longer lengths are live streams or counters, not songs.
const max_length: Ms = 24 * 60 * 60 * 1000;
/// A year; a larger position is garbage and would overflow the clock.
const max_position: Ms = 365 * max_length;

/// Microseconds to milliseconds.
pub fn length(micros: ?i64) ?Ms {
    const ms = @divTrunc(micros orelse return null, 1000);
    return if (ms > 0 and ms <= max_length) ms else null;
}

pub fn position(micros: ?i64) ?Ms {
    const ms = @divTrunc(micros orelse return null, 1000);
    return if (ms >= 0 and ms <= max_position) ms else null;
}

/// The reply of GetAll on the player interface. `arena` holds joined artists.
pub fn snapshot(arena: std.mem.Allocator, reply: bus.Message) !Snapshot {
    var result: Snapshot = .{};
    var args = reply.reader();
    var properties = args.enter() orelse return result;
    while (!properties.done()) {
        var entry = properties.enter() orelse continue;
        const key = entry.string() orelse continue;
        var value = entry.enter() orelse continue;
        if (std.mem.eql(u8, key, "PlaybackStatus")) {
            if (status(value.string())) |known| result.status = known;
        } else if (std.mem.eql(u8, key, "Position")) {
            result.position = position(value.int());
        } else if (std.mem.eql(u8, key, "Rate")) {
            result.rate = value.float() orelse 1;
        } else if (std.mem.eql(u8, key, "Metadata")) {
            try metadata(arena, &value, &result);
        }
    }
    return result;
}

/// The changed properties of a PropertiesChanged, read from past its interface name.
pub fn announced(args: *bus.Reader) tracking.Announcement {
    var result: tracking.Announcement = .{};
    var properties = args.enter() orelse return result;
    while (!properties.done()) {
        var entry = properties.enter() orelse continue;
        const key = entry.string() orelse continue;
        var value = entry.enter() orelse continue;
        if (std.mem.eql(u8, key, "PlaybackStatus")) {
            result.status = status(value.string());
        } else if (std.mem.eql(u8, key, "Rate")) {
            result.rate = value.float();
        }
    }
    return result;
}

/// Null for anything but the three values of the specification.
fn status(text: ?[]const u8) ?selection.Status {
    const statuses: std.StaticStringMap(selection.Status) = .initComptime(.{
        .{ "Playing", .playing }, .{ "Paused", .paused }, .{ "Stopped", .stopped },
    });
    return statuses.get(text orelse return null);
}

fn metadata(arena: std.mem.Allocator, value: *bus.Reader, result: *Snapshot) !void {
    const track = &result.track;
    var entries = value.enter() orelse return;
    while (!entries.done()) {
        var entry = entries.enter() orelse continue;
        const key = entry.string() orelse continue;
        var field = entry.enter() orelse continue;
        if (std.mem.eql(u8, key, "mpris:trackid")) {
            result.id = field.string() orelse "";
        } else if (std.mem.eql(u8, key, "kde:pid")) {
            result.process = std.math.cast(u32, field.int() orelse 0) orelse 0;
        } else if (std.mem.eql(u8, key, "xesam:title")) {
            track.title = field.string() orelse "";
        } else if (std.mem.eql(u8, key, "xesam:album")) {
            track.album = field.string() orelse "";
        } else if (std.mem.eql(u8, key, "xesam:url")) {
            track.url = field.string() orelse "";
        } else if (std.mem.eql(u8, key, "mpris:artUrl")) {
            result.cover = field.string() orelse "";
        } else if (std.mem.eql(u8, key, "mpris:length")) {
            track.duration = length(field.int());
        } else if (std.mem.eql(u8, key, "xesam:artist")) {
            track.artist = try artists(arena, &field);
        }
    }
}

/// The specification says a list; some players send one string.
fn artists(arena: std.mem.Allocator, field: *bus.Reader) ![]const u8 {
    var single = field.*;
    if (single.string()) |name| return name;
    var list = field.enter() orelse return "";
    var names: std.ArrayList([]const u8) = .empty;
    while (!list.done()) {
        const name = list.string() orelse continue;
        if (name.len > 0) try names.append(arena, name);
    }
    return std.mem.join(arena, " / ", names.items);
}

test "a status outside the specification says nothing" {
    try std.testing.expectEqual(.paused, status("Paused"));
    try std.testing.expectEqual(null, status("Buffering"));
    try std.testing.expectEqual(null, status(null));
}

test "lengths and positions outside what a song can have are unknown" {
    try std.testing.expectEqual(261_862, length(261_862_811));
    try std.testing.expectEqual(null, length(0));
    try std.testing.expectEqual(null, length(std.math.maxInt(i64)));
    try std.testing.expectEqual(null, length(null));
    try std.testing.expectEqual(0, position(0));
    try std.testing.expectEqual(null, position(-5_000_000));
    try std.testing.expectEqual(null, position(std.math.maxInt(i64)));
}
