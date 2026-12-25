//! Which of the players to follow.

const std = @import("std");
const Ms = @import("types").Ms;

/// A rival must have started this much later than the followed player to take over,
/// so that two services announcing the same playback do not trade places.
const recent_margin: Ms = 1000;

const bridge = "plasma-browser-integration";
/// Browsers whose own MPRIS service the bridge duplicates. The bridge is preferred for its
/// better names and URL; its timing is not to be trusted (see `pair.zig`).
const browsers = [_][]const u8{
    "chrome", "chromium", "firefox",   "brave",  "vivaldi",  "edge",
    "opera",  "zen",      "librewolf", "floorp", "waterfox",
};

pub const prefix = "org.mpris.MediaPlayer2.";

pub const Status = enum { playing, paused, stopped };

pub const Candidate = struct {
    name: []const u8,
    status: Status,
    has_title: bool,
    has_artist: bool,
    /// When it last started playing; meaningful only while playing.
    since: Ms,
};

/// Bus names that are players of their own. playerctld repeats another player.
pub fn isPlayer(name: []const u8) bool {
    return std.mem.startsWith(u8, name, prefix) and !std.mem.eql(u8, name[prefix.len..], "playerctld");
}

/// The name without prefix and instance suffix.
fn family(name: []const u8) []const u8 {
    const rest = name[prefix.len..];
    return rest[0 .. std.mem.findScalar(u8, rest, '.') orelse rest.len];
}

/// The service of the desktop's browser extension, which speaks for a browser's tab.
pub fn isBridge(name: []const u8) bool {
    return std.mem.eql(u8, family(name), bridge);
}

pub fn isBrowser(name: []const u8) bool {
    const id = family(name);
    return for (browsers) |browser| {
        if (std.mem.eql(u8, id, browser)) break true;
    } else false;
}

/// Index of the candidate to follow. A playing one beats a paused one, and a
/// paused followed player is kept over other paused ones.
pub fn select(candidates: []const Candidate, current: ?usize) ?usize {
    for ([_]Status{ .playing, .paused }) |status| {
        var bridged = false;
        for (candidates) |candidate| {
            if (candidate.status == status and candidate.has_title and
                isBridge(candidate.name)) bridged = true;
        }
        var best: ?usize = null;
        for (candidates, 0..) |candidate, i| {
            if (candidate.status != status or !candidate.has_title) continue;
            if (bridged and isBrowser(candidate.name)) continue;
            if (best == null or beats(candidates, i, best.?, current)) best = i;
        }
        if (best) |found| return found;
    }
    return null;
}

fn beats(candidates: []const Candidate, a: usize, b: usize, current: ?usize) bool {
    const left = candidates[a];
    const right = candidates[b];
    // Only playing players compete: a paused followed one stays.
    if (current) |i| {
        if (left.status == .paused and (a == i or b == i)) return a == i;
    }
    if (left.has_artist != right.has_artist) return left.has_artist;
    if (current) |i| {
        const followed = candidates[i];
        if (followed.status == .playing) {
            const left_newer = left.since - followed.since > recent_margin;
            const right_newer = right.since - followed.since > recent_margin;
            if (left_newer != right_newer) return left_newer;
        }
        if (a == i or b == i) return a == i;
    }
    // Without history the choice must not depend on the order of announcements.
    if (left.since != right.since) return left.since < right.since;
    return std.mem.lessThan(u8, left.name, right.name);
}

fn song(name: []const u8, status: Status, since: Ms) Candidate {
    return .{ .name = name, .status = status, .has_title = true, .has_artist = true, .since = since };
}

const chrome = prefix ++ "chromium.instance12";
const plasma = prefix ++ bridge;
const spotify = prefix ++ "spotify";

test "playing beats paused, and pausing hands over" {
    try std.testing.expectEqual(1, select(&.{ song(spotify, .paused, 0), song(chrome, .playing, 0) }, 0));
}

test "the bridge replaces the browser's own service while it plays" {
    try std.testing.expectEqual(1, select(&.{ song(chrome, .playing, 0), song(plasma, .playing, 50) }, 0));
    try std.testing.expectEqual(0, select(&.{ song(chrome, .playing, 0), song(plasma, .paused, 0) }, null));
    var bare = song(plasma, .playing, 0);
    bare.has_artist = false;
    try std.testing.expectEqual(1, select(&.{ song(chrome, .playing, 0), bare }, 0));
}

test "after both pause, the bridge stays ahead of the browser" {
    try std.testing.expectEqual(1, select(&.{ song(chrome, .paused, 0), song(plasma, .paused, 0) }, 0));
}

test "a bridge does not displace a player that is not a browser" {
    try std.testing.expectEqual(0, select(&.{ song(spotify, .playing, 0), song(plasma, .playing, 0) }, 0));
}

test "simultaneous announcements do not flip the choice" {
    const list = [_]Candidate{ song(spotify, .playing, 0), song(prefix ++ "vlc", .playing, 900) };
    try std.testing.expectEqual(0, select(&list, 0));
    try std.testing.expectEqual(1, select(&list, 1));
    try std.testing.expectEqual(0, select(&list, null));
    try std.testing.expectEqual(1, select(&.{ list[1], list[0] }, null));
}

test "a player started later takes over" {
    try std.testing.expectEqual(1, select(&.{ song(spotify, .playing, 0), song(prefix ++ "vlc", .playing, 5000) }, 0));
}

test "a source without a performer does not win on recency" {
    var video = song(prefix ++ "vlc", .playing, 5000);
    video.has_artist = false;
    try std.testing.expectEqual(0, select(&.{ song(spotify, .playing, 0), video }, 0));
}

test "the paused followed player is kept, and stopped or untitled ones are not followed" {
    var bare = song(prefix ++ "vlc", .paused, 0);
    bare.has_artist = false;
    try std.testing.expectEqual(1, select(&.{ song(spotify, .paused, 0), bare }, 1));
    var untitled = song(chrome, .playing, 0);
    untitled.has_title = false;
    try std.testing.expectEqual(null, select(&.{ untitled, song(spotify, .stopped, 0) }, 0));
}

test "playerctld and foreign names are not players" {
    try std.testing.expect(isPlayer(chrome));
    try std.testing.expect(!isPlayer(prefix ++ "playerctld"));
    try std.testing.expect(!isPlayer("org.freedesktop.Notifications"));
}
