//! What a person and the matcher decided about each song a player plays.

const std = @import("std");
const types = @import("types");
const store = @import("store.zig");
const Store = store.Store;

/// A day in ms. A stored adjustment beyond it was not set here, and would overflow
/// the playback arithmetic.
const adjustment_limit = 24 * 60 * 60 * 1000;

/// The names are normalised; `length` is null where none was told. An adjustment has
/// its own row for every song it was set on.
pub const schema =
    \\CREATE TABLE track (
    \\    id INTEGER PRIMARY KEY,
    \\    title TEXT NOT NULL,
    \\    artist TEXT NOT NULL,
    \\    length INTEGER,
    \\    provider TEXT,
    \\    song TEXT,
    \\    chooser TEXT,
    \\    no_lyrics INTEGER NOT NULL DEFAULT 0
    \\);
    \\CREATE INDEX track_names ON track (title, artist);
    \\CREATE TABLE refused (
    \\    track INTEGER NOT NULL,
    \\    provider TEXT NOT NULL,
    \\    song TEXT NOT NULL,
    \\    PRIMARY KEY (track, provider, song)
    \\);
    \\CREATE TABLE adjustment (
    \\    track INTEGER NOT NULL,
    \\    provider TEXT NOT NULL,
    \\    song TEXT NOT NULL,
    \\    ms INTEGER NOT NULL,
    \\    PRIMARY KEY (track, provider, song)
    \\);
    \\
;

pub const Chooser = enum { person, matcher };

pub const Choice = struct { song: types.SongId, by: Chooser };

pub const TrackState = struct {
    choice: ?Choice = null,
    /// A person said that this song has no lyrics. There is no choice then.
    no_lyrics: bool = false,
    refused: []const types.SongId = &.{},
};

/// Everything kept for `track`, allocated in `arena`.
pub fn load(self: *Store, arena: std.mem.Allocator, track: types.Track) store.Error!TrackState {
    const key: Key = try .init(arena, track);
    const id = try find(self, key) orelse return .{};
    // A decision made before the length was told takes the first one that is, also
    // where the matcher may write nothing. It is read even if that cannot be written.
    if (key.length) |length| learnLength(self, id, length) catch |err| {
        std.log.warn("length of the track not saved: {t}", .{err});
    };
    const row = try self.db.query("SELECT provider, song, chooser, no_lyrics FROM track WHERE id = ?", .{id});
    defer row.deinit();
    if (!try row.next()) return error.DatabaseFailed;
    var state: TrackState = .{ .no_lyrics = try row.get(bool, 3) };
    if (try row.get(?types.Provider, 0)) |provider| state.choice = .{
        .song = .{ .provider = provider, .id = try arena.dupe(u8, try row.get([]const u8, 1)) },
        .by = try row.get(Chooser, 2),
    };

    const songs = try self.db.query("SELECT provider, song FROM refused WHERE track = ?", .{id});
    defer songs.deinit();
    var refused: std.ArrayList(types.SongId) = .empty;
    while (try songs.next()) try refused.append(arena, .{
        .provider = try songs.get(types.Provider, 0),
        .id = try arena.dupe(u8, try songs.get([]const u8, 1)),
    });
    state.refused = refused.items;
    return state;
}

/// Makes `song` the lyrics of `track` and lifts the "no lyrics" mark. A person
/// also lifts a refusal. The matcher gets false, and nothing changes, for a refused
/// song or a track that a person has decided about.
pub fn choose(
    self: *Store,
    gpa: std.mem.Allocator,
    track: types.Track,
    song: types.SongId,
    by: Chooser,
) store.Error!bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const key: Key = try .init(arena.allocator(), track);

    try self.db.exec("BEGIN IMMEDIATE");
    errdefer self.db.rollback();
    const id = switch (by) {
        .person => try decidedRow(self, key),
        .matcher => try rowId(self, key),
    };
    switch (by) {
        .person => try self.db.run(
            "DELETE FROM refused WHERE track = ? AND provider = ? AND song = ?",
            .{ id, song.provider, song.id },
        ),
        .matcher => if (try isRefused(self, id, song) or try isDecided(self, id)) {
            self.db.rollback();
            return false;
        },
    }
    try self.db.run(
        "UPDATE track SET provider = ?, song = ?, chooser = ?, no_lyrics = 0 WHERE id = ?",
        .{ song.provider, song.id, by, id },
    );
    try self.db.exec("COMMIT");
    return true;
}

/// Keeps `song` away from `track`, and removes it as the choice if it is that.
pub fn refuse(self: *Store, gpa: std.mem.Allocator, track: types.Track, song: types.SongId) store.Error!void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const key: Key = try .init(arena.allocator(), track);

    try self.db.exec("BEGIN IMMEDIATE");
    errdefer self.db.rollback();
    const id = try decidedRow(self, key);
    try self.db.run("INSERT OR IGNORE INTO refused VALUES (?, ?, ?)", .{ id, song.provider, song.id });
    try self.db.run(
        "UPDATE track SET provider = NULL, song = NULL, chooser = NULL WHERE id = ? AND provider = ? AND song = ?",
        .{ id, song.provider, song.id },
    );
    try self.db.exec("COMMIT");
}

/// Records that `track` has no lyrics, which removes its choice.
pub fn markNoLyrics(self: *Store, gpa: std.mem.Allocator, track: types.Track) store.Error!void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const key: Key = try .init(arena.allocator(), track);

    try self.db.exec("BEGIN IMMEDIATE");
    errdefer self.db.rollback();
    try self.db.run(
        "UPDATE track SET provider = NULL, song = NULL, chooser = NULL, no_lyrics = 1 WHERE id = ?",
        .{try decidedRow(self, key)},
    );
    try self.db.exec("COMMIT");
}

/// The adjustment kept for `song`'s lyrics while `track` plays, 0 without one.
pub fn loadAdjustment(
    self: *Store,
    arena: std.mem.Allocator,
    track: types.Track,
    song: types.SongId,
) store.Error!types.Ms {
    const key: Key = try .init(arena, track);
    const id = try find(self, key) orelse return 0;
    const row = try self.db.query(
        "SELECT ms FROM adjustment WHERE track = ? AND provider = ? AND song = ?",
        .{ id, song.provider, song.id },
    );
    defer row.deinit();
    if (!try row.next()) return 0;
    const ms = try row.get(types.Ms, 0);
    return if (@abs(ms) <= adjustment_limit) ms else 0;
}

/// Keeps the adjustment of `song`'s lyrics while `track` plays.
pub fn adjust(
    self: *Store,
    gpa: std.mem.Allocator,
    track: types.Track,
    song: types.SongId,
    ms: types.Ms,
) store.Error!void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const key: Key = try .init(arena.allocator(), track);

    try self.db.exec("BEGIN IMMEDIATE");
    errdefer self.db.rollback();
    try self.db.run(
        "INSERT OR REPLACE INTO adjustment VALUES (?, ?, ?, ?)",
        .{ try decidedRow(self, key), song.provider, song.id, ms },
    );
    try self.db.exec("COMMIT");
}

/// The row that `key` names: of the same names, the nearest length within the
/// tolerance, else the one without a length. Without a length to compare, the one
/// without a length, else the only one.
fn find(self: *Store, key: Key) store.Error!?i64 {
    const rows = try self.db.query("SELECT id, length FROM track WHERE title = ? AND artist = ?", .{ key.title, key.artist });
    defer rows.deinit();
    var nearest: ?i64 = null;
    var apart: u64 = types.length_tolerance + 1;
    var unknown: ?i64 = null;
    var only: ?i64 = null;
    var count: usize = 0;
    while (try rows.next()) {
        const id = try rows.get(i64, 0);
        only = id;
        count += 1;
        const length = try rows.get(?types.Ms, 1) orelse {
            unknown = id;
            continue;
        };
        const off = @abs(length -| (key.length orelse continue));
        if (off < apart) {
            nearest = id;
            apart = off;
        }
    }
    if (key.length != null) return nearest orelse unknown;
    return unknown orelse if (count == 1) only else null;
}

/// The row of `key`, made if there is none. Call it inside a transaction.
fn rowId(self: *Store, key: Key) store.Error!i64 {
    if (try find(self, key)) |id| {
        if (key.length) |length| try learnLength(self, id, length);
        return id;
    }
    const row = try self.db.query(
        "INSERT INTO track (title, artist, length) VALUES (?, ?, ?) RETURNING id",
        .{ key.title, key.artist, key.length },
    );
    defer row.deinit();
    if (!try row.next()) return error.DatabaseFailed;
    return row.get(i64, 0);
}

/// A row made before the length was told takes the first one that is. What the matcher
/// chose without it may be another cut, so it chooses again.
fn learnLength(self: *Store, id: i64, length: types.Ms) store.Error!void {
    try self.db.run(
        "UPDATE track SET provider = NULL, song = NULL, chooser = NULL WHERE id = ? AND length IS NULL AND chooser = ?",
        .{ id, Chooser.matcher },
    );
    try self.db.run("UPDATE track SET length = ? WHERE id = ? AND length IS NULL", .{ length, id });
}

/// The row for what a person decides, which is of the length they decided it at. Two
/// rows of the same names may then lie within the tolerance: `find` takes the nearer.
fn decidedRow(self: *Store, key: Key) store.Error!i64 {
    const id = try rowId(self, key);
    if (key.length) |length| try self.db.run("UPDATE track SET length = ? WHERE id = ?", .{ length, id });
    return id;
}

fn isRefused(self: *Store, id: i64, song: types.SongId) store.Error!bool {
    const row = try self.db.query(
        "SELECT 1 FROM refused WHERE track = ? AND provider = ? AND song = ?",
        .{ id, song.provider, song.id },
    );
    defer row.deinit();
    return row.next();
}

/// Whether a person chose lyrics for the track or said that it has none.
fn isDecided(self: *Store, id: i64) store.Error!bool {
    const row = try self.db.query(
        "SELECT 1 FROM track WHERE id = ? AND (chooser = ? OR no_lyrics)",
        .{ id, Chooser.person },
    );
    defer row.deinit();
    return row.next();
}

/// What a decision belongs to (I4): the title with its version, the artist and the
/// length, which `find` compares with a tolerance. The album is no part of it.
const Key = struct {
    title: []const u8,
    artist: []const u8,
    length: ?types.Ms,

    /// `error.NoTitle` because every untitled song would share one key.
    fn init(arena: std.mem.Allocator, track: types.Track) store.Error!Key {
        const title = try normalise(arena, track.title);
        if (title.len == 0) return error.NoTitle;
        return .{
            .title = title,
            .artist = try normalise(arena, track.artist),
            .length = track.duration,
        };
    }
};

/// Folds full-width ASCII and ASCII case, and makes each run of spaces one
/// space, none at the ends. Text that is not UTF-8 is kept as it is.
fn normalise(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]const u8 {
    const view = std.unicode.Utf8View.init(text) catch return text;
    var codepoints = view.iterator();
    var out: std.ArrayList(u8) = .empty;
    var space = false;
    while (codepoints.nextCodepoint()) |raw| {
        const point = if (raw >= 0xff01 and raw <= 0xff5e) raw - 0xfee0 else raw;
        switch (point) {
            ' ', '\t'...'\r', 0xa0, 0x3000 => space = out.items.len > 0,
            else => {
                if (space) try out.append(arena, ' ');
                space = false;
                var bytes: [4]u8 = undefined;
                const length = std.unicode.utf8Encode(point, &bytes) catch unreachable;
                if (point < 0x80) bytes[0] = std.ascii.toLower(bytes[0]);
                try out.appendSlice(arena, bytes[0..length]);
            },
        }
    }
    return out.items;
}

const testing = std.testing;
const Fixture = store.Fixture;

const playing: types.Track = .{ .title = "Night Song", .artist = "A", .album = "B", .duration = 1000 };
const one: types.SongId = .{ .provider = .netease, .id = "1" };
const two: types.SongId = .{ .provider = .kugou, .id = "2" };

fn loadState(fixture: *Fixture, track: types.Track) !TrackState {
    return load(&fixture.store, fixture.arena.allocator(), track);
}

fn shift(fixture: *Fixture, track: types.Track, song: types.SongId) !types.Ms {
    return loadAdjustment(&fixture.store, fixture.arena.allocator(), track, song);
}

test "a choice is kept for the same names, whatever the spelling and album" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try testing.expectEqualDeep(TrackState{}, try loadState(&fixture, playing));
    try testing.expect(try choose(&fixture.store, testing.allocator, playing, one, .matcher));
    try fixture.reopen();

    const same: types.Track = .{ .title = "\u{3000}ＮＩＧＨＴ \t song ", .artist = "a", .album = "C" };
    try testing.expectEqualDeep(Choice{ .song = one, .by = .matcher }, (try loadState(&fixture, same)).choice.?);
    for ([_]types.Track{
        .{ .title = "Night Song (Live)", .artist = "A", .album = "B" },
        .{ .title = "Night Song", .artist = "C", .album = "B" },
        .{ .title = "NightSong", .artist = "A", .album = "B" },
    }) |other| try testing.expectEqual(null, (try loadState(&fixture, other)).choice);
}

test "a decision made before the length was told takes the first one that is" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    var track: types.Track = .{ .title = "chosen" };
    for ([_][]const u8{ "chosen", "none", "local" }) |title| {
        track = .{ .title = title };
        if (std.mem.eql(u8, title, "none")) {
            try markNoLyrics(&fixture.store, testing.allocator, track);
        } else {
            const song: types.SongId = if (title[0] == 'l') .{ .provider = .local, .id = "" } else one;
            _ = try choose(&fixture.store, testing.allocator, track, song, .person);
        }
        track.duration = 180_000;
        _ = try loadState(&fixture, track);
        try fixture.reopen();
        track.duration = 270_000;
        try testing.expectEqualDeep(TrackState{}, try loadState(&fixture, track));
    }
}

test "what the matcher chose before the length was told is chosen again" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    var track: types.Track = .{ .title = "late" };
    _ = try choose(&fixture.store, testing.allocator, track, one, .matcher);
    try testing.expect((try loadState(&fixture, track)).choice != null);
    track.duration = 270_000;
    try testing.expectEqual(null, (try loadState(&fixture, track)).choice);
    _ = try choose(&fixture.store, testing.allocator, track, two, .matcher);
    try testing.expectEqualDeep(Choice{ .song = two, .by = .matcher }, (try loadState(&fixture, track)).choice.?);
}

test "what a person decides is of the length they decided it at" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    for ([_][]const u8{ "choose", "adjust", "refuse", "none" }) |title| {
        var track: types.Track = .{ .title = title, .duration = 180_000 };
        _ = try choose(&fixture.store, testing.allocator, track, one, .matcher);
        track.duration = 188_000;
        switch (title[0]) {
            'c' => _ = try choose(&fixture.store, testing.allocator, track, one, .person),
            'a' => try adjust(&fixture.store, testing.allocator, track, one, 300),
            'r' => try refuse(&fixture.store, testing.allocator, track, two),
            else => try markNoLyrics(&fixture.store, testing.allocator, track),
        }
        track.duration = 196_000;
        try testing.expect(!std.meta.eql(TrackState{}, try loadState(&fixture, track)));
        track.duration = 179_000;
        try testing.expectEqualDeep(TrackState{}, try loadState(&fixture, track));
    }
}

test "of two rows an edit brought close, the nearer length is found" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    var track = playing;
    track.duration = 180_000;
    _ = try choose(&fixture.store, testing.allocator, track, one, .person);
    track.duration = 195_000;
    _ = try choose(&fixture.store, testing.allocator, track, two, .person);
    // The nearer row, of 195 s, moves to 188 s, 8 s from the other.
    track.duration = 188_000;
    try adjust(&fixture.store, testing.allocator, track, two, 100);
    for ([_]struct { types.Ms, types.SongId }{ .{ 183_000, one }, .{ 185_000, two } }) |case| {
        track.duration = case[0];
        try testing.expectEqualDeep(case[1], (try loadState(&fixture, track)).choice.?.song);
    }
}

test "odd names are told apart, and a track without a title is refused" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const long = try fixture.arena.allocator().alloc(u8, 1024 * 1024);
    @memset(long, 'a');
    for ([_]types.Track{ .{ .title = "a\x00b" }, .{ .title = "\xff\xfe" }, .{ .title = long } }) |track| {
        _ = try choose(&fixture.store, testing.allocator, track, one, .person);
        try testing.expect((try loadState(&fixture, track)).choice != null);
    }
    try testing.expectEqual(null, (try loadState(&fixture, .{ .title = "a\x00c" })).choice);
    for ([_][]const u8{ "", " \u{3000} " }) |title| {
        try testing.expectError(error.NoTitle, loadState(&fixture, .{ .title = title }));
        try testing.expectError(error.NoTitle, refuse(&fixture.store, testing.allocator, .{ .title = title }, one));
    }
}

test "a refused song leaves the choice and stays out until a person takes it" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const gpa = testing.allocator;
    _ = try choose(&fixture.store, gpa, playing, one, .person);
    try refuse(&fixture.store, gpa, playing, one);
    try refuse(&fixture.store, gpa, playing, one);
    try testing.expectEqualDeep(TrackState{ .refused = &.{one} }, try loadState(&fixture, playing));
    try testing.expect(!try choose(&fixture.store, gpa, playing, one, .matcher));
    try testing.expectEqual(null, (try loadState(&fixture, playing)).choice);

    // Refusing another song leaves the choice alone.
    try testing.expect(try choose(&fixture.store, gpa, playing, two, .matcher));
    try refuse(&fixture.store, gpa, playing, .{ .provider = .lrclib, .id = "2" });
    try testing.expectEqualDeep(two, (try loadState(&fixture, playing)).choice.?.song);

    try testing.expect(try choose(&fixture.store, gpa, playing, one, .person));
    const state = try loadState(&fixture, playing);
    try testing.expectEqualDeep(Choice{ .song = one, .by = .person }, state.choice.?);
    try testing.expectEqual(1, state.refused.len);
}

test "the no-lyrics mark and a choice replace each other" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    _ = try choose(&fixture.store, testing.allocator, playing, one, .person);
    try markNoLyrics(&fixture.store, testing.allocator, playing);
    try testing.expectEqualDeep(TrackState{ .no_lyrics = true }, try loadState(&fixture, playing));
    _ = try choose(&fixture.store, testing.allocator, playing, two, .person);
    const state = try loadState(&fixture, playing);
    try testing.expect(!state.no_lyrics);
    try testing.expectEqualDeep(two, state.choice.?.song);
}

test "each pair of track and lyrics keeps its own adjustment" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const gpa = testing.allocator;
    const live: types.Track = .{ .title = "Night Song (Live)" };
    _ = try choose(&fixture.store, gpa, playing, one, .person);
    _ = try choose(&fixture.store, gpa, live, one, .person);
    try adjust(&fixture.store, gpa, playing, one, 500);
    try adjust(&fixture.store, gpa, playing, one, -200);
    try testing.expectEqual(-200, try shift(&fixture, playing, one));
    try testing.expectEqual(0, try shift(&fixture, live, one));
    // It goes with the song asked about, whichever is the choice.
    try testing.expectEqual(0, try shift(&fixture, playing, two));
    _ = try choose(&fixture.store, gpa, playing, two, .person);
    try testing.expectEqual(-200, try shift(&fixture, playing, one));
}

test "a change that fails half way changes nothing" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const gpa = testing.allocator;
    try refuse(&fixture.store, gpa, playing, one);
    _ = try choose(&fixture.store, gpa, playing, two, .person);
    try fixture.store.db.exec("CREATE TRIGGER fail BEFORE UPDATE ON track BEGIN SELECT RAISE(ABORT, 'no'); END");
    try testing.expectError(error.DatabaseFailed, choose(&fixture.store, gpa, playing, one, .person));
    try testing.expectError(error.DatabaseFailed, refuse(&fixture.store, gpa, playing, two));
    const state = try loadState(&fixture, playing);
    try testing.expectEqualDeep(Choice{ .song = two, .by = .person }, state.choice.?);
    try testing.expectEqualDeep(@as([]const types.SongId, &.{one}), state.refused);
}

test "the matcher never replaces what a person decided" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const gpa = testing.allocator;
    _ = try choose(&fixture.store, gpa, playing, one, .matcher);
    try testing.expect(try choose(&fixture.store, gpa, playing, two, .matcher));
    _ = try choose(&fixture.store, gpa, playing, one, .person);
    try testing.expect(!try choose(&fixture.store, gpa, playing, two, .matcher));
    try markNoLyrics(&fixture.store, gpa, playing);
    try testing.expect(!try choose(&fixture.store, gpa, playing, two, .matcher));
}

fn lasting(ms: ?types.Ms) types.Track {
    return .{ .title = "t", .artist = "a", .duration = ms };
}

fn chosen(fixture: *Fixture, ms: ?types.Ms) !?[]const u8 {
    return if ((try loadState(fixture, lasting(ms))).choice) |choice| choice.song.id else null;
}

test "a decision belongs to the length, as far as two players agree on it" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const gpa = testing.allocator;
    _ = try choose(&fixture.store, gpa, lasting(270_000), one, .person);
    for ([_]types.Ms{ 262_000, 278_000 }) |near| try testing.expectEqualStrings("1", (try chosen(&fixture, near)).?);
    for ([_]types.Ms{ 261_999, 278_001, 180_000 }) |far| try testing.expectEqual(null, try chosen(&fixture, far));
    // Without a length, the only entry is meant.
    try testing.expectEqualStrings("1", (try chosen(&fixture, null)).?);

    _ = try choose(&fixture.store, gpa, lasting(280_000), two, .person);
    try testing.expectEqualStrings("1", (try chosen(&fixture, 273_000)).?);
    try testing.expectEqualStrings("2", (try chosen(&fixture, 277_000)).?);
    // Two entries fit, so neither is taken, and an entry of its own is made.
    try testing.expectEqual(null, try chosen(&fixture, null));
    try markNoLyrics(&fixture.store, gpa, lasting(null));
    try testing.expect((try loadState(&fixture, lasting(null))).no_lyrics);
    try testing.expectEqualStrings("1", (try chosen(&fixture, 270_000)).?);
}

test "an adjustment out of range is ignored" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const gpa = testing.allocator;
    for ([_]types.Ms{ std.math.maxInt(i64), std.math.minInt(i64), adjustment_limit + 1 }) |ms| {
        try adjust(&fixture.store, gpa, playing, one, ms);
        try testing.expectEqual(0, try shift(&fixture, playing, one));
    }
}
