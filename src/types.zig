//! Values that cross module boundaries. They hold data and own no resources,
//! except `Lyrics`, which owns the memory of its lines.

const std = @import("std");

/// Milliseconds, for playback positions and lyric times.
pub const Ms = i64;

/// More characters than any real lyric line has. A longer one is cut: shaping it costs
/// time and memory with its length, and far beyond this Pango's coordinates overflow.
pub const line_chars_max = 1000;

/// The bytes of `text`, which is UTF-8, that its first `line_chars_max` characters take.
pub fn lineEnd(text: []const u8) usize {
    var chars: usize = 0;
    for (text, 0..) |byte, i| {
        // The bytes after the first of a character.
        if (byte & 0xc0 == 0x80) continue;
        if (chars == line_chars_max) return i;
        chars += 1;
    }
    return text.len;
}

/// Unicode's White_Space but for the line ends, which are not in a row.
const white_space = [_]u21{ ' ', '\t', 0x0b, 0x0c, 0x85, 0xa0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000 };

/// Whether there is nothing to see in `text`, which is UTF-8.
pub fn isBlank(text: []const u8) bool {
    var characters: std.unicode.Utf8Iterator = .{ .bytes = text, .i = 0 };
    while (characters.nextCodepoint()) |character| {
        if (std.mem.findScalar(u21, &white_space, character) == null) return false;
    }
    return true;
}

/// Two lengths this close are of one recording: players round and pad them differently.
/// It is what the matcher allows for the same recording.
pub const length_tolerance: Ms = 8000;

/// What a player says about the current song. The slices belong to whoever made the value.
pub const Track = struct {
    title: []const u8,
    artist: []const u8 = "",
    album: []const u8 = "",
    /// Null when the player does not report a length.
    duration: ?Ms = null,
    url: []const u8 = "",

    /// The track with its strings in `arena`.
    pub fn copy(track: Track, arena: std.mem.Allocator) std.mem.Allocator.Error!Track {
        return .{
            .title = try arena.dupe(u8, track.title),
            .artist = try arena.dupe(u8, track.artist),
            .album = try arena.dupe(u8, track.album),
            .url = try arena.dupe(u8, track.url),
            .duration = track.duration,
        };
    }
};

/// Bytes `from..to` of a line's text, sung between `start` and `end`.
pub const Word = struct {
    start: Ms,
    end: Ms,
    from: usize,
    to: usize,
};

pub const Line = struct {
    start: Ms,
    end: Ms,
    text: []const u8,
    /// Empty when the source times only whole lines.
    words: []const Word = &.{},
    translation: ?[]const u8 = null,
};

/// Lines in ascending order of `start`, with the arena that holds them.
pub const Lyrics = struct {
    arena: std.heap.ArenaAllocator.State,
    lines: []const Line,
    /// The credits taken off the start and the end: a translation may still name their times.
    before: []const Line = &.{},
    after: []const Line = &.{},
    /// Where they are from, its `id` in the arena. Null for lyrics no lookup handed out.
    song: ?SongId = null,
    /// How much earlier than their times the lines are shown.
    adjustment: Ms = 0,

    pub fn deinit(self: *Lyrics, gpa: std.mem.Allocator) void {
        self.arena.promote(gpa).deinit();
        self.* = undefined;
    }
};

/// How much of a line has been sung: everything before `from`, and `fraction` of `from..to`.
pub const Sung = struct {
    from: usize = 0,
    to: usize = 0,
    fraction: f32 = 0,
};

/// `local` is a file. Its `SongId.id` is the absolute path of one that a person chose,
/// and empty for the file beside the audio.
pub const Provider = enum { netease, kugou, qqmusic, lrclib, local };

/// What a lookup came to.
pub const Answer = union(enum) {
    lyrics: Lyrics,
    missing,
    /// A service could not be asked, so there may still be lyrics.
    offline,
};

/// One song at one provider.
pub const SongId = struct {
    provider: Provider,
    id: []const u8,

    pub fn copy(song: SongId, arena: std.mem.Allocator) std.mem.Allocator.Error!SongId {
        return .{ .provider = song.provider, .id = try arena.dupe(u8, song.id) };
    }
};

/// The song a URL names outright, so that nothing needs matching: a NetEase song page. The id is
/// a slice of `url` and lives as long as it does.
pub fn exactId(url: []const u8) ?SongId {
    var rest = std.mem.cutPrefix(u8, url, "https://") orelse std.mem.cutPrefix(u8, url, "http://") orelse return null;
    rest = std.mem.cutPrefix(u8, rest, "y.") orelse rest;
    rest = std.mem.cutPrefix(u8, rest, "music.163.com/") orelse return null;
    // The web player keeps its page behind "#/", the mobile site under "m/".
    rest = std.mem.cutPrefix(u8, rest, "#/") orelse std.mem.cutPrefix(u8, rest, "m/") orelse rest;
    rest = std.mem.cutPrefix(u8, rest, "song") orelse return null;

    if (std.mem.cutPrefix(u8, rest, "?")) |query| {
        var fields = std.mem.splitScalar(u8, query, '&');
        while (fields.next()) |field| {
            const value = std.mem.cutPrefix(u8, field, "id=") orelse continue;
            return netease(value);
        }
        return null;
    }
    const path = std.mem.cutPrefix(u8, rest, "/") orelse return null;
    return netease(path[0 .. std.mem.findAny(u8, path, "/?") orelse path.len]);
}

fn netease(id: []const u8) ?SongId {
    for (id) |byte| {
        if (!std.ascii.isDigit(byte)) return null;
    }
    return if (id.len == 0) null else .{ .provider = .netease, .id = id };
}

/// All that a log or `probe` may say of a URL, whose path and query may be private:
/// the host of a web address, "file" for a local file, "other" for anything else, such
/// as a picture put into the URL itself.
pub fn hostOf(url: []const u8) []const u8 {
    if (url.len == 0) return "";
    if (std.mem.startsWith(u8, url, "file:")) return "file";
    const rest = std.mem.cutPrefix(u8, url, "https://") orelse
        std.mem.cutPrefix(u8, url, "http://") orelse return "other";
    const authority = rest[0 .. std.mem.findAny(u8, rest, "/?#") orelse rest.len];
    // A name and password may come before the host.
    const at = std.mem.findScalarLast(u8, authority, '@') orelse return authority;
    return authority[at + 1 ..];
}

test "a URL is told by its host and no more" {
    for ([_][2][]const u8{
        .{ "https://a.example.test/private?key=s", "a.example.test" },
        .{ "http://me:pw@127.0.0.1:80#t", "127.0.0.1:80" },
        .{ "https://example.test?key=s", "example.test" },
        .{ "file:///home/someone/a.flac", "file" },
        .{ "data:image/png;base64,AAAA", "other" },
        .{ "", "" },
    }) |case| try std.testing.expectEqualStrings(case[1], hostOf(case[0]));
}

/// A search result, before its lyrics are fetched.
pub const Candidate = struct {
    song: SongId,
    title: []const u8,
    /// Other titles of the same song, such as a translation.
    aliases: []const []const u8 = &.{},
    artist: []const u8 = "",
    album: []const u8 = "",
    duration: ?Ms = null,
};

/// A search for a track's lyrics, made of what the player says.
pub const Query = struct {
    /// What to type into a search box: the song, then the performer.
    text: []const u8,
    /// The song alone, with its versions.
    title: []const u8,
    /// The performers as the player writes them. Empty when unknown, or when `title`
    /// could not be told apart from them.
    artists: []const []const u8 = &.{},
    /// Of the track.
    duration: ?Ms = null,
};

/// Lyric text as a provider gave it, which is what the cache keeps.
pub const Payload = struct {
    format: Format,
    text: []const u8,
    /// LRC, empty when there is none.
    translation: []const u8 = "",

    pub const Format = enum { lrc, yrc, krc, qrc, ttml };

    /// The payload with its text in `arena`.
    pub fn copy(payload: Payload, arena: std.mem.Allocator) std.mem.Allocator.Error!Payload {
        return .{
            .format = payload.format,
            .text = try arena.dupe(u8, payload.text),
            .translation = try arena.dupe(u8, payload.translation),
        };
    }
};

/// The buttons of the control bar, in their order.
pub const Button = enum { search, lock, smaller, larger, earlier, later, settings, more, quit };

/// The button under the pointer.
pub const Pointed = struct { button: Button, pressed: bool = false };

/// What the panel shows.
pub const Panel = struct {
    content: Content,
    /// Non-null gives the card a row for the previous line above the content and one for
    /// the next line under it, empty or not.
    context: ?Context = null,
    style: Style = .{},
    locked: bool = false,
    hovered: bool = false,
    /// How much of the open bar shows, 0 to 1, while it fades. Null follows `hovered`.
    bar: ?f32 = null,
    pointed: ?Pointed = null,
    /// The compositor blurs what is behind the panel. Without it the background is more solid.
    blurred: bool = true,
    /// The card is at least this wide, while the wheel resizes it.
    min_width: f64 = 0,
    /// The singing moves on with every frame, and a line too long for the card with it, by
    /// less than a pixel. Without it text stands on whole pixels, where it is sharpest.
    sweeping: bool = false,
    /// How far the change from the line shown before to `content` has come; 1 when
    /// nothing is changing. It starts again from 0 for each new line.
    change: f32 = 1,

    pub const Context = struct { previous: []const u8 = "", next: []const u8 = "" };

    pub const Content = union(enum) {
        lyric: struct {
            text: []const u8,
            sung: Sung,
            /// Null leaves the card with one row. A song whose lines have translations gives
            /// an empty string for a line without one, which keeps the row.
            translation: ?[]const u8 = null,
        },
        /// A state without a song, such as "waiting for playback", in a card as high as a lyric's.
        status: Status,
        /// The song's name wherever no line is shown, in a card the size of a lyric's.
        song: Card,
    };

    /// One row, `text` and then `tail`. Where the two are too wide, `text` ends in an
    /// ellipsis and `tail`, such as the state of the lookup, stays whole.
    pub const Status = struct {
        text: []const u8,
        tail: []const u8 = "",
        /// For a tail that changes by itself, such as a countdown: the widest it gets,
        /// which the card is measured with so that it stays.
        widest: ?[]const u8 = null,
        /// Tells what was just changed, and is as bright as a line that has been sung.
        told: bool = false,
        /// Of a state without a song: its card is as high as that of a lyric without a
        /// translation, not of one with it.
        single: bool = false,
    };

    /// `title` at the size of a lyric and `below` at the size of a translation. Null
    /// leaves the card with one row.
    pub const Card = struct { title: Status, below: ?Status = null };
};

/// What the card and the bar are made of.
pub const Material = enum {
    /// Blur behind, a milky tint and a light hairline.
    frosted,
    /// Blur behind and a flat colour.
    blurred,
    /// No blur, and the opacity as it was chosen.
    clear,
};

/// The appearance a person can change.
pub const Style = struct {
    font: []const u8 = "sans-serif",
    /// Logical pixels.
    size: f32 = 40,
    /// Colours are 0xRRGGBB.
    background: u24 = 0x1c1c1e,
    /// The part that is not sung yet.
    text: u24 = 0xa4a4aa,
    /// The sung part.
    accent: u24 = 0xffffff,
    /// Of the background, 0 to 1.
    opacity: f32 = 0.7,
    material: Material = .blurred,
    /// Of the card's corners, as a part of `size`, 0 (square) to 1.
    radius: f32 = 0.55,
    /// Of the output's width, `width_min` to `width_max`: the widest the card is.
    width: f32 = 0.8,
    /// The card is that wide whatever it shows.
    fixed_width: bool = false,

    /// The range a person can choose `size` in.
    pub const size_min: f32 = 16;
    pub const size_max: f32 = 96;
    /// The range a person can choose `width` in.
    pub const width_min: f32 = 0.1;
    pub const width_max: f32 = 0.9;
};

/// Where the panel is and how it behaves, kept across restarts.
pub const Placement = struct {
    /// Output name such as "HDMI-A-1". Empty means the compositor chooses.
    output: []const u8 = "",
    /// The card's centre as fractions of the output, so a change of resolution keeps the place.
    /// The margins and the bar around the card do not count.
    x: f32 = 0.5,
    y: f32 = 0.14,
    locked: bool = false,
    hidden: bool = false,
};

/// Logical pixels.
pub const Size = struct { width: u32, height: u32 };

/// Premultiplied ARGB32 pixels to draw into. `scale` is buffer pixels per logical pixel.
pub const Canvas = struct {
    pixels: []align(4) u8,
    width: u32,
    height: u32,
    stride: u32,
    scale: f64,
};
