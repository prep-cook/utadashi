//! Which search results are the song that is playing.
//!
//! Wrong lyrics are worse than none, so a candidate must agree exactly: its title must be one of
//! the things the player's title says, its performer must be named, and both must name the same
//! kind of version, never two different ones of it, and neither a guest the other has another
//! instead of. Without a performer only a title that is the whole of the player's counts.

const std = @import("std");
const types = @import("types");
const artist = @import("artist.zig");
const fold = @import("fold.zig");
const title = @import("title.zig");
const version = @import("version.zig");
const search = @import("queries.zig");

pub const queries = search.queries;
pub const isCjk = fold.isCjk;

/// `low` when the lengths say it may be another cut, when one side says more about the version
/// than the other, when the candidate has a performer in place of one the player names, or when
/// only the title agrees.
pub const Confidence = enum { high, low };

pub const Choice = struct {
    /// Into the candidates given to `rank`.
    index: usize,
    confidence: Confidence,
};

/// Lengths this far apart belong to different cuts.
const far_ms = 8_000;
/// Lengths further apart than this belong to different recordings, whose line times
/// are of no use. A music video may run some seconds longer than the album's song.
const other_ms = 30_000;

/// The candidates that are the track, best first. Free the result with `gpa.free`.
pub fn rank(gpa: std.mem.Allocator, track: types.Track, candidates: []const types.Candidate) ![]const Choice {
    var state: std.heap.ArenaAllocator = .init(gpa);
    defer state.deinit();
    const arena = state.allocator();

    const playing = try Playing.read(arena, track);
    var accepted: std.ArrayList(Judged) = .empty;
    for (candidates, 0..) |candidate, index| {
        if (try judge(arena, playing, index, candidate)) |judged| try accepted.append(arena, judged);
    }
    std.mem.sort(Judged, accepted.items, {}, Judged.before);

    const choices = try gpa.alloc(Choice, accepted.items.len);
    for (choices, accepted.items) |*choice, judged| choice.* = judged.choice;
    return choices;
}

/// The track, read once for all candidates.
const Playing = struct {
    title: title.Title,
    /// The artist field's names. A channel's is among them, which may be a performer's after
    /// all, as "Roxy Music".
    field: []const artist.Performer,
    /// Those the title credits as guests.
    guests: []const artist.Performer,
    /// Every spelling in `field` and `guests`.
    names: []const []const u21,
    /// The artist field names no performer: it is empty, or an uploading channel.
    anonymous: bool,
    /// Where a song name may be: the whole title without asides first, then each part of it.
    readings: []const Reading,
    album: []const u21,
    duration: ?types.Ms,

    fn read(arena: std.mem.Allocator, track: types.Track) !Playing {
        const parsed = try title.parse(arena, track.title);
        const readings = try readingsOf(arena, parsed);
        const anonymous = artist.performer(track.artist).len == 0 or try artist.isChannel(arena, track.artist);
        const field = try artist.performers(arena, track.artist);
        const guests = try artist.credited(arena, try title.guests(arena, parsed));
        return .{
            .title = parsed,
            .field = field,
            .guests = guests,
            .names = try artist.spelled(arena, try std.mem.concat(arena, artist.Performer, &.{ field, guests })),
            .anonymous = anonymous,
            .readings = readings,
            .album = try fold.key(arena, (try fold.fold(arena, track.album)).cps),
            .duration = track.duration,
        };
    }
};

/// Code points `from..to` of the player's title that may hold the song.
const Reading = struct {
    from: usize,
    to: usize,
    /// The song found here is all that the title says.
    whole: bool,
};

/// Nothing before a track number is the song: that is the performer and the album.
fn readingsOf(arena: std.mem.Allocator, parsed: title.Title) ![]const Reading {
    const end = parsed.body.len;
    // Whether a number is all that stands before the song.
    const alone = if (parsed.number) |number| for (parsed.body[0..number.from]) |cp| {
        if (fold.isWord(cp)) break false;
    } else true else true;
    var readings: std.ArrayList(Reading) = .empty;
    try readings.append(arena, .{ .from = parsed.song_at, .to = end, .whole = alone });
    // A number that may be the song's own is also read as a track's.
    if (parsed.number) |number| {
        if (parsed.song_at == 0) try readings.append(arena, .{ .from = number.to, .to = end, .whole = true });
    }
    for (parsed.spans) |span| {
        if (span.kind == .aside or span.from < parsed.song_at) continue;
        const whole = alone and span.from == parsed.song_at and span.to == end;
        try readings.append(arena, .{ .from = span.from, .to = span.to, .whole = whole });
    }
    return readings.items;
}

const Judged = struct {
    choice: Choice,
    /// Both say the same about the version.
    exact: bool,
    /// Neither side has a performer the other lacks, other names aside.
    complete: bool,
    same_album: bool,
    /// Between the lengths. An unknown one sits between a near and a far one.
    apart: u64,

    fn before(_: void, a: Judged, b: Judged) bool {
        if (a.choice.confidence != b.choice.confidence) return a.choice.confidence == .high;
        if (a.exact != b.exact) return a.exact;
        if (a.complete != b.complete) return a.complete;
        if (a.same_album != b.same_album) return a.same_album;
        return a.apart < b.apart;
    }
};

/// The versions a title names, and the words that tell them from others of their kind.
const Versions = struct { set: version.Set = .empty, name: []const u21 = &.{} };

/// How a candidate's title was found in the player's.
const Found = struct {
    /// The player names one of the candidate's performers.
    performer: bool,
    complete: bool,
    /// The song is all that the player's title says.
    whole: bool,
    exact: bool,
    /// The candidate has a performer in place of one the player names.
    replaced: bool,
    /// The player calls the song a cover and the candidate does not.
    cover: bool,
};

fn judge(arena: std.mem.Allocator, playing: Playing, index: usize, candidate: types.Candidate) !?Judged {
    const titles = try std.mem.concat(arena, []const u8, &.{ &.{candidate.title}, candidate.aliases });
    const parsed = try arena.alloc(title.Title, titles.len);
    var theirs: std.ArrayList(artist.Performer) = .empty;
    try theirs.appendSlice(arena, try artist.performers(arena, candidate.artist));
    for (titles, parsed) |text, *each| {
        each.* = try title.parse(arena, text);
        try theirs.appendSlice(arena, try artist.credited(arena, try title.guests(arena, each.*)));
    }
    const names = try artist.spelled(arena, theirs.items);

    const songs = try arena.alloc([]const u21, titles.len);
    var versions: Versions = .{};
    for (parsed, songs) |each, *song| {
        song.* = try title.songName(arena, each, playing.title.body);
        const named = try versionsBeside(arena, each, fold.find(each.clean, song.*, 0), names);
        versions.set.setUnion(named.set);
        if (versions.name.len == 0) versions.name = named.name;
    }

    var best: ?Found = null;
    for (songs, 0..) |song, i| {
        const found = try locate(arena, playing, song, theirs.items, versions) orelse continue;
        // An alias is weaker than a title: it needs a performer beside it.
        if (i > 0 and !found.performer) continue;
        if (best == null or found.performer) best = found;
    }
    const found = best orelse return null;

    var apart: u64 = far_ms;
    var far = false;
    if (playing.duration) |playing_ms| {
        if (candidate.duration) |candidate_ms| {
            apart = @abs(playing_ms - candidate_ms);
            far = apart >= far_ms;
        }
    }
    if (apart > other_ms) return null;
    // An artist may also have sung the song before covering it: only the length can tell.
    if (found.cover and apart >= far_ms) return null;
    if (!found.performer) {
        // The title alone, and only where nothing speaks against it.
        if (!playing.anonymous and theirs.items.len > 0) return null;
        if (!found.whole or far) return null;
    }
    const album = try fold.key(arena, (try fold.fold(arena, candidate.album)).cps);
    return .{
        .choice = .{ .index = index, .confidence = if (found.performer and found.exact and !found.replaced and !far) .high else .low },
        .exact = found.exact,
        .complete = found.complete,
        .same_album = album.len > 0 and std.mem.eql(u21, album, playing.album),
        .apart = apart,
    };
}

/// Find `song` in the player's title, with everything said around it accounted for.
fn locate(
    arena: std.mem.Allocator,
    playing: Playing,
    song: []const u21,
    theirs: []const artist.Performer,
    versions: Versions,
) !?Found {
    const parsed = playing.title;
    const names = try artist.spelled(arena, theirs);
    const all_names = try std.mem.concat(arena, []const u21, &.{ names, playing.names });
    for (playing.readings) |reading| {
        const at = fold.find(parsed.body[0..reading.to], song, reading.from) orelse continue;

        const clean = try arena.dupe(u21, parsed.clean);
        const body = try arena.dupe(u21, parsed.body);
        @memset(clean[at.from..at.to], ' ');
        @memset(body[at.from..at.to], ' ');

        // Who of each side the other names, and by script who is left over.
        var performer = false;
        var theirs_left: [2]bool = .{ false, false };
        for (theirs) |one| {
            if (among(one, playing.field) or among(one, playing.guests) or mentions(clean, body, one)) {
                performer = true;
                // A lone letter is cut from a name such as "K/DA", and no guest of its own.
            } else if (one[0].len > 1) theirs_left[script(one)] = true;
        }
        // The artist field names performers once one of them is known; else it is an uploader's.
        const known = !playing.anonymous and for (playing.field) |one| {
            if (among(one, theirs)) break true;
        } else false;
        var ours_found: [2]bool = .{ false, false };
        var ours_left: [2]bool = .{ false, false };
        for ([_][]const artist.Performer{ playing.guests, if (known) playing.field else &.{} }) |list| {
            for (list) |one| (if (among(one, theirs)) &ours_found else &ours_left)[script(one)] = true;
        }
        // One guest stands against another only where both are written alike, and only beside
        // someone the two share by more than a title's mention.
        if (ours_found[0] or ours_found[1]) {
            if ((ours_left[0] and theirs_left[0]) or (ours_left[1] and theirs_left[1])) return null;
        }
        // Left over in the other script from one that was found, a name is that one's second name.
        const ours_all = (!ours_left[0] or ours_found[1]) and (!ours_left[1] or ours_found[0]);
        const theirs_all = !theirs_left[0] and !theirs_left[1];

        const rest = body[reading.from..reading.to];
        if (performer) blankNames(rest, names, false);
        blankNames(rest, playing.names, false);
        version.blank(rest);
        const left = try fold.key(arena, rest);
        if (left.len > 0 and !(performer and translates(song, left))) continue;

        const named = try versionsBeside(arena, parsed, at, all_names);
        // A catalogue lists a cover under who sings it and need not say that it is one.
        var set = named.set;
        const cover = named.name.len == 0 and !versions.set.contains(.cover) and set.contains(.cover) and for (theirs) |one| {
            if (among(one, playing.field)) break true;
        } else false;
        if (cover) set.remove(.cover);
        if (!set.eql(versions.set)) continue;
        const exact = !cover and std.mem.eql(u21, named.name, versions.name);
        if (!exact and named.name.len > 0 and versions.name.len > 0) continue;
        return .{
            .performer = performer,
            .complete = theirs_all and ours_all,
            .whole = reading.whole,
            .exact = exact,
            .replaced = !theirs_all and !ours_all,
            .cover = cover,
        };
    }
    return null;
}

/// The versions a title names outside the song's own name and its performers'.
fn versionsBeside(arena: std.mem.Allocator, parsed: title.Title, song: ?fold.Range, names: []const []const u21) !Versions {
    const rest = try arena.dupe(u21, parsed.clean);
    if (song) |at| @memset(rest[at.from..at.to], ' ');
    var found: Versions = .{};
    var name: std.ArrayList(u21) = .empty;
    for (parsed.spans) |span| {
        const text = rest[span.from..span.to];
        blankNames(text, names, span.kind == .aside);
        const set = version.of(text);
        if (set.count() == 0) continue;
        found.set.setUnion(set);
        try name.appendSlice(arena, try version.qualifier(arena, text));
    }
    found.name = name.items;
    return found;
}

/// 1 for a name written in kana, Han or hangul, 0 for one in other letters.
fn script(one: artist.Performer) u1 {
    for (one[0]) |cp| {
        if (fold.isCjk(cp)) return 1;
    }
    return 0;
}

/// Blank performers' names, so that their words are not taken for a version. In a remark about
/// the song a name that is a version word, as the band Live's is, means the version.
fn blankNames(text: []u21, names: []const []const u21, aside: bool) void {
    for (names) |name| {
        if (aside and version.of(name).count() > 0) continue;
        fold.blank(text, name);
    }
}

fn among(one: artist.Performer, others: []const artist.Performer) bool {
    for (others) |other| {
        for (one) |name| {
            for (other) |spelling| {
                if (std.mem.eql(u21, name, spelling)) return true;
            }
        }
    }
    return false;
}

/// Whether a title names the performer, other than as who sang the song first. `body` lacks the
/// remarks of `clean`, which is where a name that is a version word means the version.
fn mentions(clean: []const u21, body: []const u21, one: artist.Performer) bool {
    for (one) |name| {
        if (name.len < 2) continue;
        const text = if (version.of(name).count() > 0) body else clean;
        var start: usize = 0;
        while (fold.find(text, name, start)) |range| : (start = range.from + 1) {
            if (!creditsOriginal(text[0..range.from])) return true;
        }
    }
    return false;
}

/// Whether `before` ends in the words that introduce a song's first singer.
fn creditsOriginal(before: []const u21) bool {
    var end = before.len;
    while (end > 0 and !fold.isWord(before[end - 1])) end -= 1;
    for (fold.decodeAll(&.{ "原唱", "翻自" })) |word| {
        if (std.mem.endsWith(u21, before[0..end], word)) return true;
    }
    return false;
}

/// "晴天 Sunny Day": what is left is the song's name again in the other script.
fn translates(song: []const u21, left: []const u21) bool {
    return (all(song, fold.isCjk) and all(left, isLetter)) or (all(song, isLetter) and all(left, fold.isCjk));
}

fn all(cps: []const u21, is: *const fn (u21) bool) bool {
    for (cps) |cp| {
        if (!is(cp)) return false;
    }
    return cps.len > 0;
}

fn isLetter(cp: u21) bool {
    return cp < 0x80 and std.ascii.isAlphabetic(@intCast(cp));
}

pub const exactId = types.exactId;

test {
    _ = .{ @import("cases.zig"), @import("query_cases.zig"), artist, fold, title, version, search };
}
