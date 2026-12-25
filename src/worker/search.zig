//! What one source has for names a person typed.

const std = @import("std");
const types = @import("types");
const lyrics = @import("lyrics");
const Lookup = @import("lookup.zig").Lookup;

const match = lyrics.match;

/// Results whose lyrics are asked for.
const tries = 3;
/// How many lines are shown before a result is chosen.
const preview_lines = 6;
/// How long a source is given for all its requests.
pub const patience_ms: types.Ms = 10_000;

/// A song with lyrics that can be shown.
pub const Found = struct {
    song: types.SongId,
    title: []const u8,
    artist: []const u8,
    album: []const u8,
    duration: ?types.Ms,
    /// Some line has word times.
    words: bool,
    /// The first ones, in the reader's script.
    lines: []const Line,
    /// As the source gave it, for the cache once the song is chosen.
    payload: types.Payload,

    pub const Line = struct { start: types.Ms, text: []const u8 };
};

/// The songs of `provider`, best first, allocated in `arena`. `one.failed` tells
/// whether the source could be asked. `one.track` has the names as typed.
pub fn ask(one: *Lookup, arena: std.mem.Allocator, provider: types.Provider) ![]const Found {
    one.deadline = one.monotonic() + one.patience;
    const candidates = one.candidates(provider, try queryOf(one.arena, one.track)) catch |err| {
        try one.unanswered(provider, err);
        return &.{};
    };
    var found: std.ArrayList(Found) = .empty;
    const order = try ordered(one.arena, one.track, candidates);
    for (order[0..@min(order.len, tries)]) |index| {
        if (one.expired()) {
            one.failed = true;
            break;
        }
        const got = try one.payloadOf(candidates[index].song) orelse continue;
        try found.append(arena, try preview(one, arena, candidates[index], got.payload));
    }
    return found.items;
}

/// The names as typed, unlike `match.queries`, which cleans up what a player says.
/// Without the length, which only ranks: the person may look for another cut. The
/// performer goes into `title`, in the order Kugou answers to, which would clean
/// up `artists`.
fn queryOf(arena: std.mem.Allocator, typed: types.Track) !types.Query {
    return .{
        .text = std.mem.trim(u8, try arena.print("{s} {s}", .{ typed.title, typed.artist }), " "),
        .title = if (typed.artist.len == 0) typed.title else try arena.print("{s} - {s}", .{ typed.artist, typed.title }),
    };
}

/// Indices of all of `candidates`: those the matcher takes for the song, then the rest
/// as the source has them. The person judges, so a poor match is no reason to leave one out.
fn ordered(arena: std.mem.Allocator, typed: types.Track, candidates: []const types.Candidate) ![]const usize {
    var order: std.ArrayList(usize) = .empty;
    for (try match.rank(arena, typed, candidates)) |choice| try order.append(arena, choice.index);
    const ranked = order.items.len;
    for (0..candidates.len) |index| {
        if (std.mem.findScalar(usize, order.items[0..ranked], index) == null) try order.append(arena, index);
    }
    return order.items;
}

fn preview(one: *Lookup, arena: std.mem.Allocator, candidate: types.Candidate, payload: types.Payload) !Found {
    var parsed = try lyrics.payload.parse(one.arena, payload);
    const words = for (parsed.lines) |line| {
        if (line.words.len > 0) break true;
    } else false;
    // The whole song, which decides whether it is Chinese, as for the panel.
    try one.script.apply(one.arena, &parsed);
    const lines = try arena.alloc(Found.Line, @min(parsed.lines.len, preview_lines));
    for (lines, parsed.lines[0..lines.len]) |*line, source| line.* = .{ .start = source.start, .text = try arena.dupe(u8, source.text) };
    return .{
        .song = try candidate.song.copy(arena),
        .title = try arena.dupe(u8, candidate.title),
        .artist = try arena.dupe(u8, candidate.artist),
        .album = try arena.dupe(u8, candidate.album),
        .duration = candidate.duration,
        .words = words,
        .lines = lines,
        .payload = try payload.copy(arena),
    };
}
