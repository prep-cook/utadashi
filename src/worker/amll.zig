//! AMLL's hand-timed lyrics in place of those of a NetEase or QQ Music song. The song stays
//! the service's: its choice, refusal and adjustment apply to either text.

const std = @import("std");
const types = @import("types");
const lyrics = @import("lyrics");
const source = @import("source");
const translation = @import("translation.zig");
const Lookup = @import("lookup.zig").Lookup;

/// How long the service's text is held back for AMLL: all together, and for the first
/// base, which leaves the second some time where the first only stalls.
const limit_ms: types.Ms = 1_500;
const first_ms: types.Ms = 1_000;
/// How long AMLL is left alone once neither base could be reached, so that where both are
/// blocked not every song waits for them.
const rest_ms: types.Ms = 10 * std.time.ms_per_min;

/// What to show for `song` instead of the service's lyrics; null to keep those.
/// `services` is the service's translation, used where AMLL has none.
pub fn replacement(lookup: *Lookup, song: types.SongId, services: []const u8) !?types.Lyrics {
    if (song.provider != .netease and song.provider != .qqmusic) return null;
    const text = try textOf(lookup, song) orelse return null;
    var found = try lyrics.payload.parse(lookup.gpa, .{ .format = .ttml, .text = text });
    errdefer found.deinit(lookup.gpa);
    for (found.lines) |line| {
        if (line.translation != null) return found;
    }
    try translation.attach(lookup.gpa, &found, services);
    return found;
}

/// From the cache, else from AMLL. A request that failed is not remembered and does not
/// make the lookup a failed one.
fn textOf(lookup: *Lookup, song: types.SongId) !?[]const u8 {
    // A row of its own beside the service's: no number has a slash.
    const key: types.SongId = .{ .provider = song.provider, .id = try lookup.arena.print("amll/{s}", .{song.id}) };
    if (lookup.cached(key)) |hit| return switch (hit) {
        .lyrics => |payload| payload.text,
        .none => null,
    };
    if (!lookup.enabled(song.provider)) return null;
    const started = lookup.monotonic();
    if (lookup.amll_rests) |until| {
        if (started < until.*) return null;
    }
    // This replaces what is left of the search's patience: AMLL has a time of its own.
    lookup.deadline = started + first_ms;
    const text = source.amll.fetch(lookup.arena, lookup.fetcher(), .github, song) catch |err| second: {
        if (!source.amll.unreachableBy(err)) return ignore(err);
        lookup.deadline = started + limit_ms;
        break :second source.amll.fetch(lookup.arena, lookup.fetcher(), .jsdelivr, song) catch |again| {
            if (lookup.amll_rests) |until| {
                if (source.amll.unreachableBy(again)) until.* = lookup.monotonic() + rest_ms;
            }
            return ignore(again);
        };
    };
    lookup.remember(key, if (text) |body| .{ .format = .ttml, .text = body } else null);
    return text;
}

fn ignore(err: anyerror) !?[]const u8 {
    switch (err) {
        error.OutOfMemory, error.Cancelled => return err,
        else => {},
    }
    std.log.info("AMLL gave no answer: {t}", .{err});
    return null;
}
