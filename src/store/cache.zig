//! Fetched lyrics by song, within a limit of bytes. A failed request is not
//! an answer, so nothing here records one.

const std = @import("std");
const types = @import("types");
const c = @import("c");
const store = @import("store.zig");
const Store = store.Store;

/// A row without a format says that the provider has no lyrics for the song.
pub const schema =
    \\CREATE TABLE lyrics (
    \\    provider TEXT NOT NULL,
    \\    song TEXT NOT NULL,
    \\    format TEXT,
    \\    text TEXT NOT NULL,
    \\    translation TEXT NOT NULL,
    \\    bytes INTEGER NOT NULL,
    \\    fetched_at INTEGER NOT NULL,
    \\    used_at INTEGER NOT NULL,
    \\    PRIMARY KEY (provider, song)
    \\);
    \\
;

/// How long "this song has no lyrics" holds.
const none_lifetime: types.Ms = std.time.ms_per_day;

pub const Cached = union(enum) {
    lyrics: types.Payload,
    /// The provider confirmed less than a day ago that there are none.
    none,
};

/// Keeps what the provider answered, null when it confirmed there are no lyrics,
/// then drops the least recently used songs over `self.cache_limit`.
/// `error.TooLong` when the answer alone is over the limit.
pub fn save(self: *Store, song: types.SongId, payload: ?types.Payload, now: types.Ms) store.Error!void {
    const text = if (payload) |p| p.text else "";
    const translation = if (payload) |p| p.translation else "";
    const format = if (payload) |p| p.format else null;
    const bytes = song.id.len + text.len + translation.len;
    if (bytes > self.cache_limit) return error.TooLong;

    try self.db.exec("BEGIN IMMEDIATE");
    errdefer self.db.rollback();
    try self.db.run("INSERT OR REPLACE INTO lyrics VALUES (?, ?, ?, ?, ?, ?, ?, ?)", .{
        song.provider, song.id, format, text, translation, bytes, now, now,
    });
    try self.db.run(
        \\DELETE FROM lyrics WHERE rowid IN (SELECT rowid FROM (
        \\    SELECT rowid, SUM(bytes) OVER (ORDER BY used_at DESC, rowid DESC) AS total FROM lyrics
        \\) WHERE total > ?)
    , .{self.cache_limit});
    try self.db.exec("COMMIT");
}

/// Null when the song has to be fetched. A hit counts as a use. The text is
/// allocated in `arena`.
pub fn load(self: *Store, arena: std.mem.Allocator, song: types.SongId, now: types.Ms) store.Error!?Cached {
    // The lyrics are good even when the database cannot be written.
    self.db.run("UPDATE lyrics SET used_at = ? WHERE provider = ? AND song = ?", .{ now, song.provider, song.id }) catch |err| {
        std.log.warn("use of cached lyrics not recorded: {t}", .{err});
    };
    const row = try self.db.query(
        "SELECT format, text, translation, fetched_at FROM lyrics WHERE provider = ? AND song = ?",
        .{ song.provider, song.id },
    );
    defer row.deinit();
    if (!try row.next()) return null;
    const format = try row.get(?types.Payload.Format, 0) orelse {
        const fetched_at = try row.get(types.Ms, 3);
        // A time before 1970 or ahead of the clock was written while the clock was wrong.
        if (fetched_at < 0 or now < fetched_at or now - fetched_at >= none_lifetime) return null;
        return .none;
    };
    return .{ .lyrics = .{
        .format = format,
        .text = try arena.dupe(u8, try row.get([]const u8, 1)),
        .translation = try arena.dupe(u8, try row.get([]const u8, 2)),
    } };
}

const testing = std.testing;
const Fixture = store.Fixture;

const first: types.SongId = .{ .provider = .netease, .id = "1" };
const second: types.SongId = .{ .provider = .netease, .id = "2" };
const third: types.SongId = .{ .provider = .netease, .id = "3" };

/// Nine bytes of text, so ten with a one-byte ID.
const ten: types.Payload = .{ .format = .lrc, .text = "123456789" };

test "lyrics survive reopening, with NUL bytes, empty and very long text" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const long = try fixture.arena.allocator().alloc(u8, 3 * 1024 * 1024);
    @memset(long, 'a');
    const odd: types.SongId = .{ .provider = .kugou, .id = "a\x00b" };
    try save(&fixture.store, odd, .{ .format = .krc, .text = "x\x00y" }, 1);
    try save(&fixture.store, first, .{ .format = .yrc, .text = long, .translation = "译" }, 1);
    try fixture.reopen();

    const arena = fixture.arena.allocator();
    try testing.expectEqualDeep(
        Cached{ .lyrics = .{ .format = .krc, .text = "x\x00y", .translation = "" } },
        (try load(&fixture.store, arena, odd, 2)).?,
    );
    const loaded = (try load(&fixture.store, arena, first, 2)).?.lyrics;
    try testing.expectEqualStrings(long, loaded.text);
    try testing.expectEqualStrings("译", loaded.translation);
    // The ID is compared whole, and the provider is part of it.
    try testing.expectEqual(null, try load(&fixture.store, arena, .{ .provider = .kugou, .id = "a" }, 2));
    try testing.expectEqual(null, try load(&fixture.store, arena, .{ .provider = .lrclib, .id = "1" }, 2));
}

test "a song without lyrics is remembered for a day" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.arena.allocator();
    try save(&fixture.store, first, null, 1000);
    try testing.expectEqual(Cached.none, (try load(&fixture.store, arena, first, 1000 + std.time.ms_per_day - 1)).?);
    try testing.expectEqual(null, try load(&fixture.store, arena, first, 1000 + std.time.ms_per_day));
    try testing.expectEqual(null, try load(&fixture.store, arena, first, 999));
}

test "the least recently used lyrics leave first when the bytes run out" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.arena.allocator();
    fixture.store.cache_limit = 20;
    try save(&fixture.store, first, ten, 1);
    try save(&fixture.store, second, ten, 2);
    _ = try load(&fixture.store, arena, first, 3);
    try save(&fixture.store, third, ten, 4);
    try testing.expect(try load(&fixture.store, arena, first, 5) != null);
    try testing.expectEqual(null, try load(&fixture.store, arena, second, 5));
    try testing.expect(try load(&fixture.store, arena, third, 5) != null);
}

test "lyrics over the whole limit are refused and nothing is dropped for them" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.arena.allocator();
    fixture.store.cache_limit = 10;
    try save(&fixture.store, first, ten, 1);
    const big: types.Payload = .{ .format = .lrc, .text = "1234567890" };
    try testing.expectError(error.TooLong, save(&fixture.store, second, big, 2));
    try testing.expect(try load(&fixture.store, arena, first, 3) != null);
}

test "text over SQLite's own limit is named" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    _ = c.sqlite3_limit(fixture.store.db.handle, c.SQLITE_LIMIT_LENGTH, 100);
    const long: [101]u8 = @splat('a');
    try testing.expectError(error.TooLong, save(&fixture.store, first, .{ .format = .lrc, .text = &long }, 1));
}

test "a save that cannot make room changes nothing" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    const arena = fixture.arena.allocator();
    fixture.store.cache_limit = 10;
    try save(&fixture.store, first, ten, 1);
    try fixture.store.db.exec("CREATE TRIGGER fail BEFORE DELETE ON lyrics BEGIN SELECT RAISE(ABORT, 'no'); END");
    try testing.expectError(error.DatabaseFailed, save(&fixture.store, second, ten, 2));
    try testing.expectEqual(null, try load(&fixture.store, arena, second, 3));
}

test "a time no clock has had is as good as expired" {
    var fixture: Fixture = try .init();
    defer fixture.deinit();
    try save(&fixture.store, first, null, std.math.minInt(i64));
    try testing.expectEqual(null, try load(&fixture.store, fixture.arena.allocator(), first, 1000));
}
