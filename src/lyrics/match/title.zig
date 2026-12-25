//! What a title says: upload noise, annotations in brackets, and the parts that may be the name of
//! the song or of who sings it. Video titles put all of these in one string.

const std = @import("std");
const fold = @import("fold.zig");
const version = @import("version.zig");

/// `quoted` is a bracket or quote pair that may hold the song itself, `aside` one that only
/// remarks on it, `plain` the text between them and the separators.
pub const Kind = enum { plain, quoted, aside };

/// Code points `from..to` of a title.
pub const Span = struct { from: usize, to: usize, kind: Kind };

pub const Title = struct {
    source: []const u8,
    text: fold.Folded,
    /// `text.cps` with upload noise blanked.
    clean: []const u21,
    /// `clean` with the asides blanked too: where a song name can be.
    body: []const u21,
    spans: []const Span,
    /// The track number before the song's name.
    number: ?fold.Range,
    /// Where the song starts after its track number, or 0: what comes before names the
    /// performer and the album. Also 0 where the number may be the song's own.
    song_at: usize,
};

/// Words that describe the upload or the pressing, never the song. Written folded; where one
/// contains another, the longer comes first.
const noise = fold.decodeAll(&.{
    "officialmusicvideo", "officiallyricvideo", "officialhdmv", "officialvisualizer", "officialaudio",
    "officialvideo",      "officialmv",         "lyricvideo",   "musicvideo",         "videooficial",
    "visualizer",         "official",           "audio",        "pinyinlyrics",       "lyrics",
    "pinyin",             "mv",                 "hd",           "hq",                 "uhd",
    "4k",                 "8k",                 "1080p",        "720p",               "60fps",
    "hires",              "remasteredversion",  "remastered",   "remaster",           "albumversion",
    "singleversion",      "originalversion",    "fullversion",  "explicitversion",    "choreographyversion",
    "choreographyver",    "youtubemusic",       "youtube",      "bilibili",
    "哔哩哔哩",
    "完整高清音质",
    "官方高画质",
    "动态歌词",
    "歌词字幕",
    "中文字幕",
    "内嵌字幕",
    "chinesesubs",
    "歌词版",
    "歌词付き",
    "字幕版",
    "字幕",
    "歌词",
    "官方版",
    "官方",
    "完整版",
    "唱片版",
    "专辑版",
    "原版",
    "超清",
    "高清",
    "高画质",
    "高音质",
    "无损",
    "音质",
    "画质",
    "中字",
    "公式",
    "オフィシャル",
    "ミュージックビデオ",
    "竖屏版",
    "横屏版",
});

/// What introduces a guest performer, who is not part of the song name.
const credits = fold.decodeAll(&.{ "featuring", "feat", "ft", "合作演出" });

pub fn parse(arena: std.mem.Allocator, source: []const u8) !Title {
    const text = try fold.fold(arena, source);
    const clean = try arena.dupe(u21, text.cps);
    for (noise) |word| fold.blank(clean, word);
    // A song may be called "Audio": noise is only noise beside something else.
    for (clean) |cp| {
        if (fold.isWord(cp)) break;
    } else @memcpy(clean, text.cps);

    const number = trackNumber(clean);
    var song_at: usize = 0;
    if (number) |at| {
        if (!mayBeName(clean, at)) {
            @memset(clean[at.from..at.to], ' ');
            song_at = at.to;
        }
    }

    const spans = try split(arena, clean, song_at);
    const body = try arena.alloc(u21, clean.len);
    @memset(body, ' ');
    for (spans) |span| {
        if (span.kind != .aside) @memcpy(body[span.from..span.to], clean[span.from..span.to]);
    }
    return .{ .source = source, .text = text, .clean = clean, .body = body, .spans = spans, .number = number, .song_at = song_at };
}

/// The guests a title credits, as an artist field would list them.
pub fn guests(arena: std.mem.Allocator, title: Title) ![]const u21 {
    var out: std.ArrayList(u21) = .empty;
    for (title.spans) |span| {
        if (span.kind != .aside) continue;
        const cps = title.clean[span.from..span.to];
        for (credits) |word| {
            const credit = fold.find(cps, word, 0) orelse continue;
            try out.appendSlice(arena, cps[credit.to..]);
            try out.append(arena, ',');
            break;
        }
    }
    return out.items;
}

/// The number an album's track carries before its name, as in "【葉惠美】01-以父之名". Two digits
/// with a zero or a mark: "99 Luftballons" and "12-inch" are words of a name.
fn trackNumber(cps: []const u21) ?fold.Range {
    if (cps.len < 4) return null;
    for (0..cps.len - 3) |i| {
        if (!isDigit(cps[i]) or !isDigit(cps[i + 1])) continue;
        if (i > 0 and std.mem.findScalar(u21, fold.decode(" _】]》〉」』"), cps[i - 1]) == null) continue;
        const mark = cps[i + 2];
        if (fold.isWord(mark)) continue;
        if (cps[i] != '0' and mark != '.' and mark != '、' and !separates(cps, i + 2)) continue;
        for (cps[i + 2 ..], i + 2..) |cp, next| {
            // An opening mark is the name's: "03.『晴天』".
            if (!fold.isWord(cp) and std.mem.findScalar(u21, fold.decode("([【「『《〈“\"‘'"), cp) == null) continue;
            // The next digits are the rest of a date.
            if (isDigit(cp)) break;
            return .{ .from = i, .to = next };
        }
    }
    return null;
}

/// "03 Bonnie & Clyde": nothing stands before the zero and only a space after it.
fn mayBeName(cps: []const u21, number: fold.Range) bool {
    if (cps[number.from] != '0') return false;
    for (cps[0..number.from]) |cp| {
        if (fold.isWord(cp)) return false;
    }
    for (cps[number.from + 2 .. number.to]) |cp| {
        if (cp != ' ') return false;
    }
    return true;
}

fn isDigit(cp: u21) bool {
    return cp >= '0' and cp <= '9';
}

/// The key of the song a catalogue title names, without annotations and version words. A version
/// word at its end stays when `said` spells the name with it: "Long Live" is not "Long", live.
pub fn songName(arena: std.mem.Allocator, title: Title, said: []const u21) ![]const u21 {
    var kind: Kind = .quoted;
    for (title.spans) |span| {
        if (span.kind == .plain and span.to > title.song_at) kind = .plain;
    }
    var parts: std.ArrayList(Span) = .empty;
    for (title.spans) |span| {
        if (span.kind == kind and span.to > title.song_at) try parts.append(arena, span);
    }
    // "Song - Live", "Song - 2011 Remaster", "Song - From the Film".
    while (parts.items.len > 1 and remark(title, parts.items[parts.items.len - 1])) _ = parts.pop();

    var name: std.ArrayList(u21) = .empty;
    var trailing: usize = 0;
    for (parts.items) |part| {
        const cps = title.clean[part.from..part.to];
        try name.appendSlice(arena, try fold.key(arena, cps));
        trailing = (try fold.key(arena, cps[version.trimmed(cps)..])).len;
    }
    if (fold.find(said, name.items, 0) != null) return name.items;
    return name.items[0 .. name.items.len - trailing];
}

fn remark(title: Title, span: Span) bool {
    const cps = title.clean[span.from..span.to];
    if (version.of(cps).count() > 0) return true;
    for (fold.decodeAll(&.{ "remaster", "remastered" })) |word| {
        if (fold.find(title.text.cps[span.from..span.to], word, 0) != null) return true;
    }
    const from = fold.find(cps, fold.decode("from"), 0) orelse return false;
    for (cps[0..from.from]) |cp| {
        if (fold.isWord(cp)) return false;
    }
    return true;
}

fn split(arena: std.mem.Allocator, cps: []const u21, song_at: usize) ![]const Span {
    var spans: std.ArrayList(Span) = .empty;
    var start: usize = 0;
    var i: usize = 0;
    while (i < cps.len) : (i += 1) {
        if (i == song_at) {
            try add(arena, &spans, cps, .{ .from = start, .to = i, .kind = .plain });
            start = i;
        }
        if (closing(cps, i)) |end| {
            try add(arena, &spans, cps, .{ .from = start, .to = i, .kind = .plain });
            // Uploaders label a version in square brackets as much as in round ones.
            const label = (cps[i] == '[' or cps[i] == '【') and version.of(cps[i + 1 .. end]).count() > 0;
            // Before a track number stands the album.
            const kind: Kind = if (cps[i] == '(' or label or end < song_at) .aside else .quoted;
            try add(arena, &spans, cps, .{ .from = i + 1, .to = end, .kind = kind });
            i = end;
            start = end + 1;
        } else if (separates(cps, i)) {
            try add(arena, &spans, cps, .{ .from = start, .to = i, .kind = .plain });
            start = i + 1;
        }
    }
    try add(arena, &spans, cps, .{ .from = start, .to = cps.len, .kind = .plain });
    // A title that is all brackets, "(intro)", is named by what is in them.
    for (spans.items) |span| {
        if (span.kind != .aside) break;
    } else for (spans.items) |*span| span.kind = .quoted;
    return spans.items;
}

/// Keep a span that says something, with a guest credit cut off into an aside.
fn add(arena: std.mem.Allocator, spans: *std.ArrayList(Span), cps: []const u21, span: Span) !void {
    for (cps[span.from..span.to]) |cp| {
        if (fold.isWord(cp)) break;
    } else return;
    if (span.kind != .aside) {
        for (credits) |word| {
            const found = fold.find(cps[0..span.to], word, span.from) orelse continue;
            try add(arena, spans, cps, .{ .from = span.from, .to = found.from, .kind = span.kind });
            return spans.append(arena, .{ .from = found.from, .to = span.to, .kind = .aside });
        }
    }
    try spans.append(arena, span);
}

/// Where the bracket or quote opened at `open` closes.
fn closing(cps: []const u21, open: usize) ?usize {
    const opener = cps[open];
    // Uploaders mix the two forms of a pair, as in "（Live版】".
    const closers = switch (opener) {
        '(' => fold.decode(")"),
        '[', '【' => fold.decode("]】"),
        '「', '『' => fold.decode("」』"),
        '《', '〈' => fold.decode("》〉"),
        '“' => fold.decode("”"),
        '"' => fold.decode("\""),
        '‘' => fold.decode("’"),
        '\'' => fold.decode("'"),
        else => return null,
    };
    // A single quote is also the apostrophe of "It's", which has letters on both sides.
    const single = opener == '\'' or opener == '‘';
    if (opener == '\'' and open > 0 and fold.isLatin(cps[open - 1])) return null;
    var depth: usize = 0;
    for (cps[open + 1 ..], open + 1..) |cp, i| {
        const glued = i + 1 < cps.len and fold.isLatin(cps[i + 1]);
        if (std.mem.findScalar(u21, closers, cp) != null) {
            if (single and glued) continue;
            if (depth > 0) {
                depth -= 1;
                continue;
            }
            // "(G)I-DLE" is a name, not a bracket beside one.
            if (opener == '(' and i - open <= 4 and glued) return null;
            return i;
        }
        if (cp == opener) depth += 1;
    }
    return null;
}

fn separates(cps: []const u21, i: usize) bool {
    return switch (cps[i]) {
        '|', '♪' => true,
        // Inside a Latin word these are letters of a name: "Jay-Z", "AC/DC".
        '-', '/', '_' => i == 0 or i + 1 == cps.len or loose(cps[i - 1]) or loose(cps[i + 1]),
        else => false,
    };
}

fn loose(cp: u21) bool {
    return cp == ' ' or cp > 0x7f;
}
