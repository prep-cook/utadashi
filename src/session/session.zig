//! The current track, its sequence number and the lyrics that win. No I/O.

const std = @import("std");
const types = @import("types");
const timeline = @import("timeline");

const Ms = types.Ms;
const Track = types.Track;

pub const Song = struct {
    title: []const u8,
    artist: []const u8,
    /// Seconds until the next line, where they are counted down.
    countdown: ?u32 = null,
    /// The song's lines are shown in one row, having no translation, and so is its name.
    single: bool = false,
};

pub const Direction = enum { earlier, later, reset };

/// Lyrics of `song` are now shown `adjustment` ms earlier.
pub const Adjusted = struct { song: types.SongId, adjustment: Ms };

/// The refusal of `song`, and the number to look the next lyrics up under. `song.id`
/// lasts as long as the track does.
pub const Refused = struct { song: types.SongId, sequence: u64 };

/// What is told for a moment in place of the line: how much the lyrics are shifted
/// so far, or the size they were just given.
pub const Said = union(enum) { adjustment: Ms, size: f32 };

/// What is being told, and for how long yet.
pub const Notice = struct { said: Said, left: Ms };

/// What one press of earlier or later shifts by.
const step_ms = 100;
/// What one step of the wheel changes the size by.
const size_step = 2;
/// How long after each answer of `.offline` in turn a song is looked up again. Then no
/// more: a source may be down for days, and a paused song must not wake the program for ever.
const retry_ms = [_]Ms{ 10_000, 30_000, 60_000, 120_000 };
pub const notice_ms = 1500;

/// What the panel should show. The slices last until the next `follow` or `deliver`.
pub const View = union(enum) {
    /// No playback.
    waiting,
    /// The song's name, wherever no line is sung.
    song: Song,
    searching: Song,
    no_lyrics: Song,
    offline: Song,
    lyric: struct {
        line: usize,
        text: []const u8,
        sung: types.Sung,
        /// Null when the song has no translation; empty when this line has none.
        translation: ?[]const u8 = null,
        /// The nearest lines with text before and after it; empty where there is none.
        previous: []const u8 = "",
        next: []const u8 = "",
    },
};

pub const Frame = struct {
    view: View,
    /// The position at which the view next changes by itself.
    next: ?Ms = null,
};

/// One reading of the two clocks. The picture and the time of its next change are
/// worked out from the same one, so that no change falls between them.
pub const Instant = struct {
    /// The monotonic clock.
    now: Ms,
    /// The player's position at `now`; null while it has not told one.
    position: ?Ms,
    /// How fast the position runs; null while nothing plays.
    rate: ?f64,
    /// How far past the millisecond `now` the reading is, in milliseconds. The fill
    /// is worked out to the fraction, so that it moves evenly between frames.
    part: f64 = 0,
};

pub const Shown = struct {
    view: View,
    /// The shift of the lyrics, while it is shown instead of the line.
    notice: ?Said,
    /// When the view or the notice changes by itself, by the monotonic clock.
    due: ?Ms,
};

/// The poll timeout that ends at `due`: 0 once it has passed, null without one.
pub fn until(due: ?Ms, now: Ms) ?i32 {
    return @intCast(std.math.clamp((due orelse return null) - now, 0, std.math.maxInt(i32)));
}

pub const Session = struct {
    gpa: std.mem.Allocator,
    /// Goes up with every track change. A result under an older number is dropped (I3).
    sequence: u64 = 0,
    /// How many answers have been taken. With `sequence`, it changes whenever the song or
    /// its lyrics do.
    answers: u64 = 0,
    /// Its strings live in `arena`. Null without playback.
    track: ?Track = null,
    arena: std.heap.ArenaAllocator,
    /// The length `track` had when its lookup was asked for.
    looked_up: ?Ms = null,
    /// The track the newest URL came with; its strings live in `linked_arena`.
    linked: ?Track = null,
    linked_arena: std.heap.ArenaAllocator,
    lyrics: union(enum) { searching, missing, offline, found: types.Lyrics } = .searching,
    /// Some line of the lyrics found has a translation.
    translated: bool = false,
    /// Translations are shown, by the person's choice.
    translation: bool = true,
    /// How far the lyrics of every song are shifted besides their own, by the person's
    /// choice; positive is earlier.
    overall: Ms = 0,
    /// Until when the notice is shown.
    notice_until: Ms = 0,
    /// The size the notice tells; null for one that tells the shift of the lyrics.
    resized: ?f32 = null,
    /// When a changed size is to be saved, the wheel having rested by then.
    save_due: ?Ms = null,
    /// When lyrics that could not be asked for are looked up again.
    retry_due: ?Ms = null,
    /// How many of `retry_ms` the song has had.
    retries: u8 = 0,

    pub fn init(gpa: std.mem.Allocator) Session {
        return .{ .gpa = gpa, .arena = .init(gpa), .linked_arena = .init(gpa) };
    }

    pub fn deinit(self: *Session) void {
        self.dropLyrics();
        self.arena.deinit();
        self.linked_arena.deinit();
    }

    /// Takes what is playing, null for nothing. Returns the sequence number to look
    /// the lyrics up under when this is another track.
    pub fn follow(self: *Session, track: ?Track) !?u64 {
        var told = track;
        if (told) |*next| if (try self.heldOver(next.*)) {
            next.url = "";
        };
        // Lyrics on screen are not looked up again for an album told late, as when the
        // browser extension joins in the middle of a song. A URL counts only by where it
        // leads, see `sameSource`.
        const filled = self.lyrics == .found and filledIn(self.track, told);
        if ((filled or same(self.track, told)) and (told == null or sameLength(self.looked_up, told.?.duration))) {
            // Later edits belong to the corrected length.
            if (self.track) |*kept| {
                const new = told.?;
                kept.duration = new.duration;
                if (!std.mem.eql(u8, kept.album, new.album) or !std.mem.eql(u8, kept.url, new.url)) {
                    try self.keep(new);
                }
            }
            return null;
        }
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        errdefer arena.deinit();
        const copy: ?Track = if (told) |new| try new.copy(arena.allocator()) else null;
        self.dropLyrics();
        self.arena.deinit();
        self.arena = arena;
        self.track = copy;
        self.looked_up = if (copy) |new| new.duration else null;
        self.lyrics = .searching;
        self.retry_due = null;
        self.retries = 0;
        self.sequence += 1;
        if (copy == null) return null;
        return self.sequence;
    }

    /// Replaces the strings of the track, the song staying. A new arena each time, so
    /// that a URL renewed all through a song does not pile up.
    fn keep(self: *Session, track: Track) !void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        errdefer arena.deinit();
        const copy = try track.copy(arena.allocator());
        self.arena.deinit();
        self.arena = arena;
        self.track = copy;
    }

    /// Whether the URL of `track` is still that of the song before: a player may name
    /// the next song before it gives its URL. An artist told late makes no other song.
    /// A file keeps its URL: a player may tell its name first and its tagged title
    /// later, and the lyrics beside it are never saved for a song.
    fn heldOver(self: *Session, track: Track) !bool {
        if (track.url.len == 0 or std.mem.startsWith(u8, track.url, "file:")) return false;
        if (self.linked) |linked| {
            if (std.mem.eql(u8, linked.url, track.url)) {
                return !std.mem.eql(u8, linked.title, track.title) or
                    (linked.artist.len > 0 and track.artist.len > 0 and !std.mem.eql(u8, linked.artist, track.artist));
            }
        }
        self.linked = null;
        _ = self.linked_arena.reset(.retain_capacity);
        self.linked = try track.copy(self.linked_arena.allocator());
        return false;
    }

    /// The number to look the same song up under once more, its lyrics staying until
    /// the answer comes. Null without playback.
    pub fn again(self: *Session) ?u64 {
        self.looked_up = (self.track orelse return null).duration;
        self.retry_due = null;
        self.sequence += 1;
        return self.sequence;
    }

    /// Whether `track`, which a window was opened for, is what plays now. The URL and the
    /// album do not count, which a player may tell late.
    pub fn isPlaying(self: *const Session, track: Track) bool {
        return sameRecording(self.track orelse return false, track);
    }

    /// The number to look the lyrics up under after a person decided about `track`. Null
    /// when something else plays: the decision counts once `track` is back. While the
    /// track the window was opened for still plays, the caller passes the session's own
    /// `track`, which has what the player told late, such as the length.
    pub fn decided(self: *Session, track: Track) ?u64 {
        return if (self.isPlaying(track)) self.again() else null;
    }

    /// The song whose lyrics are on screen.
    pub fn inUse(self: *const Session) ?types.SongId {
        return if (self.lyrics == .found) self.lyrics.found.song else null;
    }

    /// Takes the answer to the lookup `sequence`; the session then owns its lyrics.
    /// Returns false for a stale answer, whose lyrics are freed.
    pub fn deliver(self: *Session, sequence: u64, answer: types.Answer) bool {
        if (sequence != self.sequence) {
            if (answer == .lyrics) {
                var stale = answer.lyrics;
                stale.deinit(self.gpa);
            }
            return false;
        }
        self.dropLyrics();
        self.lyrics = switch (answer) {
            .lyrics => |lyrics| .{ .found = lyrics },
            .missing => .missing,
            .offline => .offline,
        };
        self.translated = answer == .lyrics and hasTranslation(answer.lyrics);
        self.answers += 1;
        return true;
    }

    /// Takes the word times that followed the answer to `sequence`. Their lines start with
    /// those shown, so a shift made since holds for them too. It is returned to be saved.
    pub fn improve(self: *Session, sequence: u64, better: types.Lyrics) ?Adjusted {
        const shift = self.adjustment();
        if (!self.deliver(sequence, .{ .lyrics = better }) or shift == 0) return null;
        self.lyrics.found.adjustment = shift;
        return .{ .song = self.lyrics.found.song orelse return null, .adjustment = shift };
    }

    /// Called after an answer was taken. Where no source could be asked, sets when the
    /// song is looked up again.
    pub fn retryLater(self: *Session, now: Ms) void {
        if (self.lyrics != .offline or self.retries == retry_ms.len) return;
        self.retry_due = now + retry_ms[self.retries];
    }

    /// The number to look the song up under when its time to be tried again has come.
    /// It stays offline until the answer comes.
    pub fn takeRetry(self: *Session, now: Ms) ?u64 {
        const due = self.retry_due orelse return null;
        if (now < due) return null;
        self.retries += 1;
        return self.again();
    }

    /// How far the lyrics shown are shifted.
    pub fn adjustment(self: *const Session) Ms {
        return if (self.lyrics == .found) self.lyrics.found.adjustment else 0;
    }

    /// Shifts the lyrics shown by one step, or puts them back. Null without lyrics to shift.
    pub fn adjust(self: *Session, direction: Direction, now: Ms) ?Adjusted {
        const lyrics = switch (self.lyrics) {
            .found => |*found| found,
            .searching, .missing, .offline => return null,
        };
        const song = lyrics.song orelse return null;
        switch (direction) {
            .earlier => lyrics.adjustment += step_ms,
            .later => lyrics.adjustment -= step_ms,
            .reset => lyrics.adjustment = 0,
        }
        return self.shiftSet(song, lyrics.adjustment, now);
    }

    /// How many of the lines have started, also in a wait that shows none.
    pub fn started(self: *const Session, position: ?Ms) usize {
        if (self.lyrics != .found) return 0;
        const lyrics = self.lyrics.found;
        return timeline.startedBy(lyrics, (position orelse return 0) + lyrics.adjustment + self.overall);
    }

    /// Shifts the lyrics shown so that line `index` starts at `position`, to the nearest
    /// step. Null without lyrics to shift, or while the player has told no position.
    pub fn startFrom(self: *Session, index: usize, position: ?Ms, now: Ms) ?Adjusted {
        const playing = position orelse return null;
        const lyrics = switch (self.lyrics) {
            .found => |*found| found,
            .searching, .missing, .offline => return null,
        };
        const song = lyrics.song orelse return null;
        // `at` shows the position shifted by both.
        const exact = lyrics.lines[index].start - self.overall - playing;
        lyrics.adjustment = @divFloor(exact + step_ms / 2, step_ms) * step_ms;
        return self.shiftSet(song, lyrics.adjustment, now);
    }

    /// Tells the new shift for a moment.
    fn shiftSet(self: *Session, song: types.SongId, shift: Ms, now: Ms) Adjusted {
        self.resized = null;
        self.notice_until = now + notice_ms;
        return .{ .song = song, .adjustment = shift };
    }

    /// The size `steps` of the wheel make of `size`, which is told for a moment.
    /// Null on a locked panel, which the wheel does nothing to.
    pub fn resize(self: *Session, size: f32, steps: i32, locked: bool, now: Ms) ?f32 {
        if (locked) return null;
        const wanted = size + @as(f32, @floatFromInt(steps)) * size_step;
        const next = std.math.clamp(wanted, types.Style.size_min, types.Style.size_max);
        self.resized = next;
        self.notice_until = now + notice_ms;
        if (next != size) self.save_due = self.notice_until;
        return next;
    }

    /// The panel is drawn at `size` now: the wheel's notice of another one ends. The
    /// save it waits for does not.
    pub fn sized(self: *Session, size: f32) void {
        if (self.resized) |told| {
            if (told != size) self.notice_until = 0;
        }
    }

    /// True once for a changed size whose time to be saved has come.
    pub fn takeSave(self: *Session, now: Ms) bool {
        const due = self.save_due orelse return false;
        if (now < due) return false;
        self.save_due = null;
        return true;
    }

    /// What to tell at `now`, for a moment after something was changed.
    pub fn notice(self: *const Session, now: Ms) ?Notice {
        if (now >= self.notice_until) return null;
        const left = self.notice_until - now;
        if (self.resized) |size| return .{ .said = .{ .size = size }, .left = left };
        if (self.lyrics != .found) return null;
        return .{ .said = .{ .adjustment = self.lyrics.found.adjustment }, .left = left };
    }

    /// Drops the lyrics shown as wrong ones, so that the next can be looked up (I3).
    /// Null without lyrics, or out of memory with nothing changed.
    pub fn refuse(self: *Session) !?Refused {
        const lyrics = switch (self.lyrics) {
            .found => |found| found,
            .searching, .missing, .offline => return null,
        };
        const song = lyrics.song orelse return null;
        const id = try self.arena.allocator().dupe(u8, song.id);
        self.dropLyrics();
        self.sequence += 1;
        return .{ .song = .{ .provider = song.provider, .id = id }, .sequence = self.sequence };
    }

    /// The panel at `position`, null while the player has not told one.
    pub fn at(self: *const Session, position: ?Ms) Frame {
        const track = self.track orelse return .{ .view = .waiting };
        const song: Song = .{ .title = track.title, .artist = track.artist };
        const lyrics = switch (self.lyrics) {
            .searching => return .{ .view = .{ .searching = song } },
            .missing => return .{ .view = .{ .no_lyrics = song } },
            .offline => return .{ .view = .{ .offline = song } },
            .found => |found| found,
        };
        var named = song;
        named.single = !(self.translation and self.translated);
        const shifted = (position orelse return .{ .view = .{ .song = named } }) + lyrics.adjustment + self.overall;
        const cue = timeline.at(lyrics, shifted);
        const next: ?Ms = if (cue.next) |time| time - lyrics.adjustment - self.overall else null;
        named.countdown = cue.countdown;
        const index = cue.line orelse return .{ .view = .{ .song = named }, .next = next };
        const line = lyrics.lines[index];
        const translation: ?[]const u8 = if (self.translation and self.translated) line.translation orelse "" else null;
        var before = index;
        while (before > 0 and types.isBlank(lyrics.lines[before - 1].text)) before -= 1;
        const previous = if (before > 0) lyrics.lines[before - 1].text else "";
        var after = index + 1;
        while (after < lyrics.lines.len and types.isBlank(lyrics.lines[after].text)) after += 1;
        const following = if (after < lyrics.lines.len) lyrics.lines[after].text else "";
        return .{ .view = .{ .lyric = .{ .line = index, .text = line.text, .sung = cue.sung, .translation = translation, .previous = previous, .next = following } }, .next = next };
    }

    /// The panel at `instant`, and when it changes next.
    pub fn show(self: *const Session, instant: Instant) Shown {
        const frame = self.at(instant.position);
        var result: Shown = .{ .view = frame.view, .notice = null, .due = null };
        if (instant.rate) |rate| self.sweepOn(&result.view, instant.position, instant.part * rate);
        if (frame.next) |next| {
            if (instant.rate) |rate| {
                // `at` names a next change only for a known position.
                const wait = @ceil(@as(f64, @floatFromInt(next - instant.position.?)) / rate);
                result.due = instant.now + @as(Ms, @trunc(std.math.clamp(wait, 1, std.math.maxInt(i32))));
            }
        }
        if (self.notice(instant.now)) |notice_shown| {
            result.notice = notice_shown.said;
            const end = instant.now + notice_shown.left;
            result.due = @min(result.due orelse end, end);
        }
        return result;
    }

    /// Takes the fill of the line in `view` on by `part` ms of playback past `position`.
    fn sweepOn(self: *const Session, view: *View, position: ?Ms, part: f64) void {
        if (view.* != .lyric or part <= 0) return;
        const next = self.at((position orelse return) + 1).view;
        if (next != .lyric or next.lyric.line != view.lyric.line) return;
        const sung = &view.lyric.sung;
        if (next.lyric.sung.from != sung.from or next.lyric.sung.to != sung.to) return;
        const step: f64 = next.lyric.sung.fraction - sung.fraction;
        sung.fraction = @floatCast(std.math.clamp(sung.fraction + step * part, 0, 1));
    }

    fn dropLyrics(self: *Session) void {
        switch (self.lyrics) {
            .found => |*lyrics| lyrics.deinit(self.gpa),
            .searching, .missing, .offline => {},
        }
        self.lyrics = .searching;
        // A shift is of the lyrics dropped; a size stays whatever is sung.
        if (self.resized == null) self.notice_until = 0;
    }
};

/// Whether both name the same song, with lengths that agree as far as they are known.
pub fn sameRecording(a: Track, b: Track) bool {
    if (!std.mem.eql(u8, a.title, b.title) or !std.mem.eql(u8, a.artist, b.artist)) return false;
    const length = a.duration orelse return true;
    return @abs(length -| (b.duration orelse return true)) <= types.length_tolerance;
}

fn hasTranslation(lyrics: types.Lyrics) bool {
    for (lyrics.lines) |line| {
        if (line.translation) |translation| {
            if (translation.len > 0) return true;
        }
    }
    return false;
}

fn same(a: ?Track, b: ?Track) bool {
    const left = a orelse return b == null;
    const right = b orelse return false;
    return std.mem.eql(u8, left.title, right.title) and std.mem.eql(u8, left.artist, right.artist) and
        std.mem.eql(u8, left.album, right.album) and sameSource(left.url, right.url);
}

/// Whether both URLs lead to the same lyrics of their own: those beside the same file,
/// those of the same song that a page names, or none, as any other address does.
fn sameSource(a: []const u8, b: []const u8) bool {
    if (std.mem.startsWith(u8, a, "file:") or std.mem.startsWith(u8, b, "file:")) return std.mem.eql(u8, a, b);
    const left = types.exactId(a) orelse return types.exactId(b) == null;
    const right = types.exactId(b) orelse return false;
    return left.provider == right.provider and std.mem.eql(u8, left.id, right.id);
}

/// Whether `told` is `kept` with an album that had not been told.
fn filledIn(kept: ?Track, told: ?Track) bool {
    const old = kept orelse return false;
    var new = told orelse return false;
    if (old.album.len == 0) new.album = "";
    return same(old, new) and !same(old, told);
}

/// Whether a length told now leaves the lookup made under `looked_up` standing. One
/// that becomes known may find something else, as may one further off.
fn sameLength(looked_up: ?Ms, told: ?Ms) bool {
    const then = looked_up orelse return told == null;
    return @abs(then -| (told orelse return false)) <= types.length_tolerance;
}

test {
    _ = @import("tests.zig");
    _ = @import("url_tests.zig");
}
