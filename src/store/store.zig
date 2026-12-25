//! Settings, autostart and KWin's blur, cache, choices, offsets and panel state.

const std = @import("std");
const types = @import("types");
const sqlite = @import("db.zig");
const cache = @import("cache.zig");
const tracks = @import("track.zig");

pub const config = @import("config.zig");
pub const autostart = @import("autostart.zig");
pub const kwin = @import("kwin.zig");

pub const Cached = cache.Cached;
pub const Chooser = tracks.Chooser;
pub const Choice = tracks.Choice;
pub const TrackState = tracks.TrackState;

/// A database of any other version is refused and left as it is.
const schema_version = 3;

const schema = "BEGIN;\n" ++ cache.schema ++ tracks.schema ++ std.fmt.comptimePrint(
    \\CREATE TABLE placement (
    \\    id INTEGER PRIMARY KEY CHECK (id = 1),
    \\    output TEXT NOT NULL,
    \\    x REAL NOT NULL,
    \\    y REAL NOT NULL,
    \\    locked INTEGER NOT NULL,
    \\    hidden INTEGER NOT NULL
    \\);
    \\PRAGMA user_version = {d};
    \\COMMIT;
, .{schema_version});

/// `NoTitle`: the track has nothing to be remembered by. `DatabaseVersion`: the file
/// is not one this version made.
pub const Error = sqlite.Error || error{ NoTitle, DatabaseVersion };

/// `$XDG_DATA_HOME/utadashi/utadashi.db`. The caller owns the path.
pub fn databasePath(gpa: std.mem.Allocator, data_home: ?[]const u8, home: []const u8) ![:0]u8 {
    // The XDG spec ignores a value that is unset, empty or relative.
    if (data_home) |base| {
        if (std.fs.path.isAbsolute(base)) return std.fs.path.joinZ(gpa, &.{ base, "utadashi", "utadashi.db" });
    }
    return std.fs.path.joinZ(gpa, &.{ home, ".local/share/utadashi/utadashi.db" });
}

pub const Store = struct {
    db: sqlite.Db,
    /// Bytes of lyric text and IDs that the cache may hold.
    cache_limit: usize = 64 * 1024 * 1024,

    pub const saveLyrics = cache.save;
    pub const loadLyrics = cache.load;
    pub const loadTrack = tracks.load;
    pub const choose = tracks.choose;
    pub const refuse = tracks.refuse;
    pub const markNoLyrics = tracks.markNoLyrics;
    pub const loadAdjustment = tracks.loadAdjustment;
    pub const adjust = tracks.adjust;

    /// Creates the file and its directory when needed.
    pub fn open(io: std.Io, path: [:0]const u8) Error!Store {
        if (std.fs.path.dirname(path)) |directory| {
            std.Io.Dir.cwd().createDirPath(io, directory) catch return error.DatabaseUnwritable;
        }
        var db: sqlite.Db = try .open(path);
        errdefer db.close();
        const found = try version(db);
        if (found != schema_version) {
            // A new or empty file is version 0 and holds nothing.
            if (found != 0 or try holdsAnything(db)) return error.DatabaseVersion;
            try db.exec(schema);
        }
        return .{ .db = db };
    }

    fn holdsAnything(db: sqlite.Db) Error!bool {
        const row = try db.query("SELECT 1 FROM sqlite_master", .{});
        defer row.deinit();
        return row.next();
    }

    pub fn close(self: *Store) void {
        self.db.close();
    }

    /// Null when nothing was saved. The caller owns `output`.
    pub fn loadPlacement(self: *Store, gpa: std.mem.Allocator) Error!?types.Placement {
        const row = try self.db.query("SELECT output, x, y, locked, hidden FROM placement", .{});
        defer row.deinit();
        if (!try row.next()) return null;
        return .{
            .output = try gpa.dupe(u8, try row.get([]const u8, 0)),
            .x = try row.get(f32, 1),
            .y = try row.get(f32, 2),
            .locked = try row.get(bool, 3),
            .hidden = try row.get(bool, 4),
        };
    }

    pub fn savePlacement(self: *Store, placement: types.Placement) Error!void {
        try self.db.run("INSERT OR REPLACE INTO placement VALUES (1, ?, ?, ?, ?, ?)", .{
            placement.output, placement.x, placement.y, placement.locked, placement.hidden,
        });
    }

    /// The first read of the file, so this is where a corrupt one shows.
    fn version(db: sqlite.Db) Error!c_int {
        const row = try db.query("PRAGMA user_version", .{});
        defer row.deinit();
        if (!try row.next()) return error.DatabaseFailed;
        return row.get(c_int, 0);
    }
};

test {
    _ = config;
    _ = autostart;
    _ = kwin;
    _ = cache;
    _ = tracks;
}

const testing = std.testing;

/// A database path inside a temporary directory.
const TestDatabase = struct {
    tmp: std.testing.TmpDir,
    path: [:0]u8,

    fn init() !TestDatabase {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        var directory: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const length = try tmp.dir.realPath(testing.io, &directory);
        const path = try databasePath(testing.allocator, directory[0..length], "/nonexistent");
        return .{ .tmp = tmp, .path = path };
    }

    fn deinit(self: *TestDatabase) void {
        testing.allocator.free(self.path);
        self.tmp.cleanup();
    }
};

/// An open store for the tests of the other files, with an arena for what it returns.
pub const Fixture = struct {
    database: TestDatabase,
    store: Store,
    arena: std.heap.ArenaAllocator,

    pub fn init() !Fixture {
        var database: TestDatabase = try .init();
        errdefer database.deinit();
        const store: Store = try .open(testing.io, database.path);
        return .{ .database = database, .store = store, .arena = .init(testing.allocator) };
    }

    pub fn deinit(self: *Fixture) void {
        self.arena.deinit();
        self.store.close();
        self.database.deinit();
    }

    pub fn reopen(self: *Fixture) !void {
        self.store.close();
        self.store = try .open(testing.io, self.database.path);
    }
};

fn expectPath(data_home: ?[]const u8, expected: []const u8) !void {
    const path = try databasePath(testing.allocator, data_home, "/home/a");
    defer testing.allocator.free(path);
    try testing.expectEqualStrings(expected, path);
}

test "the database lives under XDG_DATA_HOME, or under home without an absolute one" {
    try expectPath("/data", "/data/utadashi/utadashi.db");
    for ([_]?[]const u8{ null, "", "relative" }) |unset| {
        try expectPath(unset, "/home/a/.local/share/utadashi/utadashi.db");
    }
}

test "a saved placement is loaded after reopening, and the last save wins" {
    var database: TestDatabase = try .init();
    defer database.deinit();
    {
        var store: Store = try .open(testing.io, database.path);
        defer store.close();
        try testing.expectEqual(null, try store.loadPlacement(testing.allocator));
        try store.savePlacement(.{ .output = "DP-1" });
        try store.savePlacement(.{ .output = "HDMI-A-1", .x = 0.25, .y = 0.75, .locked = true, .hidden = true });
    }
    var store: Store = try .open(testing.io, database.path);
    defer store.close();
    const loaded = (try store.loadPlacement(testing.allocator)).?;
    defer testing.allocator.free(loaded.output);
    try testing.expectEqualDeep(types.Placement{ .output = "HDMI-A-1", .x = 0.25, .y = 0.75, .locked = true, .hidden = true }, loaded);
}

/// Opening is refused and the file stays byte for byte.
fn expectLeftAlone(database: *TestDatabase, sql: [:0]const u8) !void {
    {
        var db: sqlite.Db = try .open(database.path);
        defer db.close();
        try db.exec(sql);
    }
    const before = try database.tmp.dir.readFileAlloc(testing.io, "utadashi/utadashi.db", testing.allocator, .unlimited);
    defer testing.allocator.free(before);
    try testing.expectError(error.DatabaseVersion, Store.open(testing.io, database.path));
    const after = try database.tmp.dir.readFileAlloc(testing.io, "utadashi/utadashi.db", testing.allocator, .unlimited);
    defer testing.allocator.free(after);
    try testing.expectEqualSlices(u8, before, after);
}

test "a database of another version is named and left alone" {
    var database: TestDatabase = try .init();
    defer database.deinit();
    {
        var store: Store = try .open(testing.io, database.path);
        defer store.close();
        try store.savePlacement(.{});
    }
    try expectLeftAlone(&database, "PRAGMA user_version = 99");
}

test "a database without a version that holds tables is left alone" {
    var database: TestDatabase = try .init();
    defer database.deinit();
    try database.tmp.dir.createDirPath(testing.io, "utadashi");
    try expectLeftAlone(&database, "CREATE TABLE other (x)");
}

test "an empty file gets the schema" {
    var database: TestDatabase = try .init();
    defer database.deinit();
    try database.tmp.dir.createDirPath(testing.io, "utadashi");
    try database.tmp.dir.writeFile(testing.io, .{ .sub_path = "utadashi/utadashi.db", .data = "" });
    var store: Store = try .open(testing.io, database.path);
    defer store.close();
    try testing.expectEqual(schema_version, try Store.version(store.db));
}

test "a corrupt database is named and left alone" {
    var database: TestDatabase = try .init();
    defer database.deinit();
    // Longer than SQLite's 100-byte header.
    var content: [1024]u8 = undefined;
    @memset(&content, 'x');
    try database.tmp.dir.createDirPath(testing.io, "utadashi");
    try database.tmp.dir.writeFile(testing.io, .{ .sub_path = "utadashi/utadashi.db", .data = &content });
    try testing.expectError(error.DatabaseCorrupt, Store.open(testing.io, database.path));
    const kept = try database.tmp.dir.readFileAlloc(testing.io, "utadashi/utadashi.db", testing.allocator, .unlimited);
    defer testing.allocator.free(kept);
    try testing.expectEqualStrings(&content, kept);
}

test "an unwritable database is named" {
    var database: TestDatabase = try .init();
    defer database.deinit();
    // A file where the directory should be.
    try database.tmp.dir.writeFile(testing.io, .{ .sub_path = "utadashi", .data = "" });
    try testing.expectError(error.DatabaseUnwritable, Store.open(testing.io, database.path));
}
