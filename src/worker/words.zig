//! Word times for a song whose lyrics time lines only.

const std = @import("std");
const types = @import("types");
const lookup_file = @import("lookup.zig");
const Lookup = lookup_file.Lookup;
const Ms = types.Ms;

/// Line starts this close are the same moment: each service sets them by its own ear.
const close_ms = 500;
/// Of the lines that are timed alone, and of those with word times, which a service may cut
/// into more. Other recordings of a song had 0.77 and 0.40, or 0.62 and 0.60, at the most
/// (25 songs, seen on 2027-01-02).
const lines_share = 0.8;
const worded_share = 0.6;
/// Fewer lines than this agree by chance.
const least_lines = 8;

/// Whether `worded` sings the lines of `plain` at the same times, so that it is of the same
/// recording whatever the lengths say.
pub fn together(plain: []const types.Line, worded: []const types.Line) bool {
    if (plain.len < least_lines or worded.len < least_lines) return false;
    return share(plain, worded) >= lines_share and share(worded, plain) >= worded_share;
}

/// How many of `lines` start with one of `others`.
fn share(lines: []const types.Line, others: []const types.Line) f64 {
    var count: usize = 0;
    for (lines) |line| {
        const at = std.sort.partitionPoint(types.Line, others, line.start - close_ms, startsBefore);
        count += @intFromBool(at < others.len and others[at].start <= line.start + close_ms);
    }
    return @as(f64, @floatFromInt(count)) / @as(f64, @floatFromInt(lines.len));
}

fn startsBefore(time: Ms, line: types.Line) bool {
    return line.start < time;
}

pub fn timed(lines: []const types.Line) bool {
    return for (lines) |line| {
        if (line.words.len > 0) break true;
    } else false;
}

/// Looks once more for a song that is shown with what the matcher chose before, where that
/// times lines only. A song is taken only when its lines start with those on the screen, so
/// the panel goes on from the same line. Null when there is none.
pub fn better(lookup: *Lookup) anyerror!?types.Lyrics {
    const held = lookup.held orelse return null;
    if (lookup.cached(try askedKey(lookup, held.song)) != null) return null;
    // The song is shown, so the sources may take longer than where it waits for them.
    lookup.deadline = lookup.monotonic() + 2 * lookup.patience;
    var finds: lookup_file.Finds = .{
        .best = .{ .candidate = .{ .song = held.song, .title = "" }, .got = held.got, .step = 0 },
        .shown = true,
    };
    _ = try lookup.seek(&finds);
    const best = finds.best.?;
    if (lookup_file.timesWords(best.got)) return (try lookup.accept(best.candidate.song, best.got)).lyrics;
    try noteAsked(lookup, held.song);
    return null;
}

/// Remembers for a day that no source has word times for what `song` is the lyrics of. Not
/// when one was not heard: that one may have them.
pub fn noteAsked(lookup: *Lookup, song: types.SongId) !void {
    if (lookup.expired() or lookup.unheard or lookup.failed or lookup.resting()) return;
    lookup.remember(try askedKey(lookup, song), null);
}

/// A row of its own beside the song's: no provider's ID has a slash.
fn askedKey(lookup: *Lookup, song: types.SongId) !types.SongId {
    return .{ .provider = song.provider, .id = try lookup.arena.print("words/{s}", .{song.id}) };
}
