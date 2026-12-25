//! What to type into a search box for a track, best first.

const std = @import("std");
const types = @import("types");
const artist = @import("artist.zig");
const fold = @import("fold.zig");
const title = @import("title.zig");
const version = @import("version.zig");

/// The search to send, then one more, or nothing for a title that says nothing. A search carries
/// one name of the song and one of each performer, since services find nothing for two at once:
/// first the names in Chinese, Japanese or Korean. The second is the same in Simplified or, where
/// that is no different, the names in Latin letters. Everything is allocated in `arena`.
pub fn queries(arena: std.mem.Allocator, track: types.Track) ![]const types.Query {
    // An artist field that is a channel would only lead the search astray.
    const field = if (try artist.isChannel(arena, track.artist)) "" else track.artist;
    const song = try said(arena, track.title, try artist.spelled(arena, try artist.performers(arena, field)));
    const by = song.singer orelse field;

    const best = try compose(arena, track, song, by, .cjk);
    if (best.text.len == 0) return &.{};
    var other = try simplified(arena, best);
    if (song.named and std.mem.eql(u8, best.text, other.text)) other = try compose(arena, track, song, by, .latin);
    const count: usize = if (std.mem.eql(u8, best.text, other.text)) 1 else 2;
    return arena.dupe(types.Query, ([_]types.Query{ best, other })[0..count]);
}

fn compose(arena: std.mem.Allocator, track: types.Track, song: Said, by: []const u8, script: Script) !types.Query {
    const what = try arena.dupe([]const u8, song.what);
    if (song.named) what[0] = try spelling(arena, what[0], script) orelse what[0];
    const words = try std.mem.join(arena, " ", try std.mem.concat(arena, []const u8, &.{ what, song.versions }));

    var performers: []const []const u8 = &.{};
    if (!try mentions(arena, words, by)) {
        const names = try arena.dupe([]const u8, try artist.written(arena, by));
        for (names) |*name| name.* = try spelling(arena, name.*, script) orelse name.*;
        performers = names;
    }
    var marked: std.ArrayList([]const u8) = .empty;
    try marked.appendSlice(arena, what);
    for (song.versions) |mark| try marked.append(arena, try arena.print("({s})", .{mark}));
    const singers = try std.mem.join(arena, " / ", performers);
    return .{
        .text = std.mem.trim(u8, try std.mem.join(arena, " ", &.{ words, singers }), " "),
        .title = try std.mem.join(arena, " ", marked.items),
        .artists = performers,
        .duration = track.duration,
    };
}

fn simplified(arena: std.mem.Allocator, query: types.Query) !types.Query {
    const artists = try arena.alloc([]const u8, query.artists.len);
    for (artists, query.artists) |*out, name| out.* = try fold.simplify(arena, name);
    return .{
        .text = try fold.simplify(arena, query.text),
        .title = try fold.simplify(arena, query.title),
        .artists = artists,
        .duration = query.duration,
    };
}

/// What of a title is worth searching for, as the player wrote it: the song when one part is
/// known to be it, else every part, and the versions beside either.
const Said = struct {
    what: []const []const u8,
    versions: []const []const u8,
    /// `what` is the song alone.
    named: bool,
    /// Who sings by the title, where the artist field names somebody else.
    singer: ?[]const u8,
};

/// `names` are those of the artist field.
fn said(arena: std.mem.Allocator, source: []const u8, names: []const []const u21) !Said {
    const parsed = try title.parse(arena, source);
    const known = for (names) |name| {
        if (fold.find(parsed.clean, name, 0) != null) break true;
    } else false;
    var plain_count: usize = 0;
    var parts: std.ArrayList([]const u8) = .empty;
    var versions: std.ArrayList([]const u8) = .empty;
    var quoted: ?[]const u8 = null;
    var unnamed: ?[]const u8 = null;
    var performer_apart = false;
    // The first words before the song, which are the singer's name.
    var before: ?[]const u8 = null;
    for (parsed.spans) |span| {
        const text = try written(arena, parsed, span);
        if (span.to <= parsed.song_at) {
            if (span.kind == .plain) before = before orelse text;
            continue;
        }
        const cps = parsed.clean[span.from..span.to];
        // "Song - Live": a part that only names a version is no name.
        const label = version.of(cps).count() > 0 and (try version.qualifier(arena, cps)).len == 0;
        if (span.kind == .plain and !label) plain_count += 1;
        switch (span.kind) {
            .aside => if (version.of(cps).count() > 0) try versions.append(arena, text),
            // Beside "artist - song", or after a numbered song, a quotation is a line of the lyrics.
            .quoted => if (plain_count < 2 and !(parsed.song_at > 0 and unnamed != null and !namesWork(parsed, span))) {
                const translation = parts.items.len > 0 and try translated(arena, parsed, span, parts.items[0]);
                if (quoted == null and parts.items.len > 0 and !translation) before = parts.items[0];
                try parts.append(arena, text);
                quoted = quoted orelse text;
            },
            .plain => if (label) try versions.append(arena, text) else {
                try parts.append(arena, text);
                for (names) |name| {
                    if (fold.find(cps, name, 0) == null) continue;
                    performer_apart = true;
                    break;
                } else unnamed = unnamed orelse text;
            },
        }
    }

    // Once one part is the performer, another part is the song.
    // The title goes "singer 01. song", with the song after the number.
    const numbered = parsed.song_at > 0 and before != null;
    var song: ?[]const u8 = null;
    if (names.len > 0 or before != null) song = quoted orelse if (performer_apart or numbered) unnamed else null;
    return .{
        .what = if (song) |one| try arena.dupe([]const u8, &.{one}) else parts.items,
        .versions = versions.items,
        .named = song != null,
        .singer = if (song != null and !known) before else null,
    };
}

/// "《晴天》" names a work, where "『故事的小黃花』" may quote one.
fn namesWork(parsed: title.Title, span: title.Span) bool {
    return span.from > 0 and parsed.clean[span.from - 1] == '《';
}

/// Whether a quotation only translates the words before it, as "밤편지 [Through the Night]" does:
/// in square brackets and another script. Other brackets hold a singer's song.
fn translated(arena: std.mem.Allocator, parsed: title.Title, span: title.Span, words: []const u8) !bool {
    if (span.from == 0 or parsed.clean[span.from - 1] != '[') return false;
    const ours = try letters(arena, words);
    const theirs = try letters(arena, try written(arena, parsed, span));
    return ours.cjk != ours.latin and theirs.cjk != theirs.latin and ours.cjk != theirs.cjk;
}

const Script = enum { cjk, latin };

/// The half of "晴天 Sunny Day" in one script, or null for a text that is not one name in two.
fn spelling(arena: std.mem.Allocator, text: []const u8, script: Script) !?[]const u8 {
    const cps = (try fold.fold(arena, text)).cps;
    // "晴天 Live" is one name and its version.
    if (version.of(cps).count() > 0) return null;
    var halves: [2]std.ArrayList([]const u8) = .{ .empty, .empty };
    var turns: usize = 0;
    var last: ?usize = null;
    // Words without letters, "50", go with the first word that has some.
    var lead: std.ArrayList([]const u8) = .empty;
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    while (words.next()) |word| {
        const has = try letters(arena, word);
        // "黄昏のBAY" runs through both.
        if (has.cjk and has.latin) return null;
        const half: usize = if (has.cjk) 0 else if (has.latin) 1 else last orelse {
            try lead.append(arena, word);
            continue;
        };
        if (last != null and last != half) turns += 1;
        last = half;
        try halves[half].appendSlice(arena, lead.items);
        lead.clearRetainingCapacity();
        try halves[half].append(arena, word);
    }
    if (turns != 1) return null;
    return std.mem.trim(u8, try std.mem.join(arena, " ", halves[@backingInt(script)].items), " -_|/:,()");
}

fn letters(arena: std.mem.Allocator, word: []const u8) !struct { cjk: bool, latin: bool } {
    var cjk = false;
    var latin = false;
    for ((try fold.fold(arena, word)).cps) |cp| {
        if (fold.isCjk(cp)) cjk = true else if (fold.isWord(cp) and !(cp >= '0' and cp <= '9')) latin = true;
    }
    return .{ .cjk = cjk, .latin = latin };
}

/// A span as the title spells it, without the noise in it.
fn written(arena: std.mem.Allocator, parsed: title.Title, span: title.Span) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var space = false;
    for (span.from..span.to) |i| {
        if (parsed.clean[i] == ' ') {
            space = out.items.len > 0;
            continue;
        }
        if (space) try out.append(arena, ' ');
        space = false;
        try out.appendSlice(arena, parsed.source[parsed.text.at[i]..parsed.text.at[i + 1]]);
    }
    return std.mem.trim(u8, out.items, " -_|/:,(");
}

/// Whether a search names one of the performers already.
fn mentions(arena: std.mem.Allocator, words: []const u8, by: []const u8) !bool {
    const cps = (try fold.fold(arena, words)).cps;
    for (try artist.spelled(arena, try artist.performers(arena, by))) |name| {
        if (fold.find(cps, name, 0) != null) return true;
    }
    return false;
}
