//! The worker thread that owns file, network and database work.
//!
//! The main thread queues requests, polls `fd` and takes results with `next`.

const std = @import("std");
const types = @import("types");
const lyrics = @import("lyrics");
const preferences = @import("preferences");
const source = @import("source");
const storage = @import("store");
const lookup = @import("lookup.zig");
const Outbox = @import("outbox.zig").Outbox;
const Script = @import("script.zig").Script;
const settings_files = @import("settings.zig");

pub const Lookup = lookup.Lookup;
pub const System = settings_files.System;
pub const Searcher = @import("searcher.zig").Searcher;
pub const SearchAnswer = @import("searcher.zig").Answer;
pub const Found = @import("search.zig").Found;
pub const FileState = source.local.FileState;

pub const Result = union(enum) {
    /// `sequence` is the request's, so the caller can drop a stale answer.
    lyrics: struct { sequence: u64, found: anyerror!types.Answer },
    /// Follows `lyrics` of the same number when the second look found word times.
    better: struct { sequence: u64, found: types.Lyrics },
    placement: anyerror!?types.Placement,
    save_failed: anyerror,
    /// The settings file could not be written; not said again until a write has succeeded.
    settings_unsaved: anyerror,
    /// The settings file's answer to `loadSettings`; an error means it was not taken.
    settings: anyerror!preferences.Settings,
    system: System,
    /// The answer to `setAutostart`: whether it is on now, null when that cannot be had.
    autostart: ?bool,
    /// KWin's configuration took this strength; the effect has to be told.
    blur_written: u8,
    /// The answer to `checkFile`. `path` is owned.
    file: struct { path: []const u8, state: FileState },
    /// `choose` or `markNoLyrics` of this number was written, or why it was not.
    decided: struct { number: u32, failure: ?anyerror },

    /// Frees what the result holds, with the allocator given to `start`.
    pub fn deinit(self: *Result, gpa: std.mem.Allocator) void {
        switch (self.*) {
            .lyrics => |*result| if (result.found) |*answer| switch (answer.*) {
                .lyrics => |*found| found.deinit(gpa),
                .missing, .offline => {},
            } else |_| {},
            .better => |*result| result.found.deinit(gpa),
            .placement => |loaded| if (loaded) |maybe| {
                if (maybe) |placement| gpa.free(placement.output);
            } else |_| {},
            .file => |file| gpa.free(file.path),
            .save_failed, .settings_unsaved, .settings, .system, .autostart, .blur_written, .decided => {},
        }
        self.* = undefined;
    }
};

pub const Options = struct {
    /// The online part of a lookup.
    find: lookup.Find = Lookup.search,
    better: lookup.Better = Lookup.better,
    network: source.http.Client.Options = .{},
    /// The reader's locale, which decides the script of Chinese lyrics when the
    /// settings leave it to the system. Borrowed for as long as the worker runs.
    locale: []const u8 = "",
    /// Where the settings file and `autostart` are.
    config_home: []const u8 = "",
    /// What autostart runs.
    program: []const u8 = "",
    /// Has an autostart that runs another copy run `program`.
    adopt_autostart: bool = false,
    kwin: storage.kwin.Tools = .{},
};

/// Its strings live in `arena`.
const Request = struct {
    sequence: u64,
    arena: std.heap.ArenaAllocator.State,
    track: types.Track,
    search: preferences.Search,
};

/// What a person changed about the lyrics of a track. Its strings live in `arena`.
const Edit = struct {
    arena: std.heap.ArenaAllocator.State,
    track: types.Track,
    /// What a `.decided` result carries; null for a change that is not answered.
    number: ?u32,
    change: Change,

    const Change = union(enum) {
        refuse: types.SongId,
        adjust: struct { song: types.SongId, adjustment: types.Ms },
        choose: struct { song: types.SongId, payload: ?types.Payload },
        no_lyrics,

        fn copy(change: Change, arena: std.mem.Allocator) !Change {
            return switch (change) {
                .refuse => |song| .{ .refuse = try song.copy(arena) },
                .adjust => |adjust| .{ .adjust = .{ .song = try adjust.song.copy(arena), .adjustment = adjust.adjustment } },
                .choose => |choice| .{ .choose = .{
                    .song = try choice.song.copy(arena),
                    .payload = if (choice.payload) |payload| try payload.copy(arena) else null,
                } },
                .no_lyrics => .no_lyrics,
            };
        }
    };
};

const Job = union(enum) {
    save: types.Placement,
    settings: preferences.Settings,
    autostart: bool,
    blur: u8,
    edit: Edit,
    /// Owned.
    check: []const u8,
    load,
    load_settings,
    system,
    lookup: Request,
};

pub const Worker = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    database: [:0]u8,
    parse: source.local.Parse,
    find: lookup.Find,
    better: lookup.Better,
    network: source.http.Client.Options,
    /// Only the worker thread uses these.
    script: Script,
    /// `Lookup.amll_rests`.
    amll_rests: types.Ms = 0,
    rests: Lookup.Rests = .initFill(0),
    files: settings_files.Files,
    locale: []const u8,
    /// The sequence number of the newest lookup asked for. A running one with
    /// another number is abandoned; `abandon` and `stop` store a number no lookup has.
    newest: std.atomic.Value(u64) = .init(0),
    /// The number of the lookup in hand. Only the worker thread uses it.
    running: u64 = 0,
    /// Edits queued that are answered: a person waits for them in a window.
    awaited: std.atomic.Value(u32) = .init(0),
    thread: std.Thread,

    /// Guards every field below.
    mutex: std.Io.Mutex = .init,
    wake: std.Io.Condition = .init,
    /// One slot, so a newer save replaces one not yet written. Owns `output`.
    save: ?types.Placement = null,
    load: bool = false,
    /// One slot each, like `save`.
    settings: ?preferences.Settings = null,
    autostart: ?bool = null,
    blur: ?u8 = null,
    load_settings: bool = false,
    system: bool = false,
    /// In the order they were made; each is written.
    edits: std.ArrayList(Edit) = .empty,
    /// One slot, owned: only the file pointed at last is asked about.
    check: ?[]const u8 = null,
    /// One slot, so a newer lookup replaces one not yet started.
    lookup: ?Request = null,
    outbox: Outbox(Result),
    stopping: bool = false,
    /// The last write of the settings file failed. The thread's alone.
    unsaved: bool = false,

    /// `gpa` must be thread-safe. A database that cannot be opened does not stop
    /// lyric lookups; each placement request then answers with the error.
    pub fn start(gpa: std.mem.Allocator, io: std.Io, database: []const u8, parse: source.local.Parse, options: Options) !*Worker {
        const self = try gpa.create(Worker);
        errdefer gpa.destroy(self);
        const path = try gpa.dupeSentinel(u8, database, 0);
        errdefer gpa.free(path);
        var outbox: Outbox(Result) = try .init();
        errdefer outbox.deinit(gpa);
        var files: settings_files.Files = try .init(gpa, options.config_home, options.program, options.kwin);
        errdefer files.deinit(gpa);
        if (options.adopt_autostart) files.adoptAutostart(gpa, io);
        self.* = .{
            .gpa = gpa,
            .io = io,
            .database = path,
            .parse = parse,
            .find = options.find,
            .better = options.better,
            .network = options.network,
            .script = .{ .target = null },
            .files = files,
            .locale = options.locale,
            .outbox = outbox,
            .thread = undefined,
        };
        self.thread = try std.Thread.spawn(.{}, run, .{self});
        return self;
    }

    /// Writes what is queued to be written, aborts a running transfer, drops other
    /// requests and unread results, then joins.
    pub fn stop(self: *Worker) void {
        _ = self.finish();
    }

    /// `stop`, telling whether a `.settings_unsaved` was among the unread results.
    pub fn finish(self: *Worker) bool {
        self.mutex.lockUncancelable(self.io);
        self.stopping = true;
        self.newest.store(std.math.maxInt(u64), .release);
        self.wake.signal(self.io);
        self.mutex.unlock(self.io);
        self.thread.join();

        if (self.lookup) |request| request.arena.promote(self.gpa).deinit();
        self.edits.deinit(self.gpa);
        if (self.check) |path| self.gpa.free(path);
        var untold = false;
        for (self.outbox.answers.items) |result| untold = untold or result == .settings_unsaved;
        self.outbox.deinit(self.gpa);
        self.gpa.free(self.database);
        self.files.deinit(self.gpa);
        self.gpa.destroy(self);
        return untold;
    }

    /// For `poll`: readable while `next` has something to return.
    pub fn fd(self: *const Worker) std.posix.fd_t {
        return self.outbox.fd;
    }

    /// Replaces any earlier lookup: a queued one is dropped without a result, a
    /// running one is cancelled.
    pub fn findLyrics(self: *Worker, sequence: u64, track: types.Track, search: preferences.Search) !void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        errdefer arena.deinit();
        const copy = try track.copy(arena.allocator());
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.lookup) |older| older.arena.promote(self.gpa).deinit();
        self.lookup = .{ .sequence = sequence, .arena = arena.state, .track = copy, .search = search };
        self.newest.store(sequence, .release);
        self.wake.signal(self.io);
    }

    /// Drops the queued lookup and cancels the running one: no track is followed.
    pub fn abandon(self: *Worker) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.lookup) |older| older.arena.promote(self.gpa).deinit();
        self.lookup = null;
        // The session counts from 1, so no lookup has 0.
        self.newest.store(0, .release);
    }

    /// Keeps `song` away from `track` from the next lookup on.
    pub fn refuse(self: *Worker, track: types.Track, song: types.SongId) !void {
        try self.edit(null, track, .{ .refuse = song });
    }

    /// Keeps the lyrics of `song` shown `adjustment` ms earlier while `track` plays.
    pub fn adjust(self: *Worker, track: types.Track, song: types.SongId, adjustment: types.Ms) !void {
        try self.edit(null, track, .{ .adjust = .{ .song = song, .adjustment = adjustment } });
    }

    /// Makes `song` the lyrics of `track` from the next lookup on. `payload` is that of
    /// the search result, which saves the lookup a request; a file has none. Answers with
    /// a `.decided` result of `number`, before that of a lookup asked for after it.
    pub fn choose(self: *Worker, number: u32, track: types.Track, song: types.SongId, payload: ?types.Payload) !void {
        try self.edit(number, track, .{ .choose = .{ .song = song, .payload = payload } });
    }

    /// `track` has no lyrics, from the next lookup on and until some are chosen.
    /// Answers as `choose` does.
    pub fn markNoLyrics(self: *Worker, number: u32, track: types.Track) !void {
        try self.edit(number, track, .no_lyrics);
    }

    fn edit(self: *Worker, number: ?u32, track: types.Track, change: Edit.Change) !void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        errdefer arena.deinit();
        const track_copy = try track.copy(arena.allocator());
        const change_copy = try change.copy(arena.allocator());
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.edits.append(self.gpa, .{ .arena = arena.state, .track = track_copy, .number = number, .change = change_copy });
        if (number != null) _ = self.awaited.fetchAdd(1, .release);
        self.wake.signal(self.io);
    }

    /// Answers with a `.file` result whether the file at `path` can be chosen.
    pub fn checkFile(self: *Worker, path: []const u8) !void {
        const copy = try self.gpa.dupe(u8, path);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.check) |older| self.gpa.free(older);
        self.check = copy;
        self.wake.signal(self.io);
    }

    pub fn loadPlacement(self: *Worker) void {
        self.ask("load", true);
    }

    pub fn savePlacement(self: *Worker, placement: types.Placement) !void {
        var copy = placement;
        copy.output = try self.gpa.dupe(u8, placement.output);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.save) |older| self.gpa.free(older.output);
        self.save = copy;
        self.wake.signal(self.io);
    }

    /// Answers with a `.settings` result, before the one of a `loadPlacement` that
    /// follows this call.
    pub fn loadSettings(self: *Worker) void {
        self.ask("load_settings", true);
    }

    /// Writes the settings file. A newer one replaces one not yet written.
    pub fn saveSettings(self: *Worker, settings: preferences.Settings) void {
        self.ask("settings", settings);
    }

    /// Answers with a `.system` result.
    pub fn loadSystem(self: *Worker) void {
        self.ask("system", true);
    }

    /// Answers with an `.autostart` result, after a `.save_failed` one if it did not happen.
    pub fn setAutostart(self: *Worker, on: bool) void {
        self.ask("autostart", on);
    }

    /// `strength` is from `store.kwin.weakest` to `strongest`. Answers with
    /// `.blur_written` or `.save_failed`, and then `.system`.
    pub fn setBlur(self: *Worker, strength: u8) void {
        self.ask("blur", strength);
    }

    fn ask(self: *Worker, comptime slot: []const u8, value: anytype) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        @field(self, slot) = value;
        self.wake.signal(self.io);
    }

    /// The oldest waiting result, which the caller now owns.
    pub fn next(self: *Worker) ?Result {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.outbox.next();
    }

    fn run(self: *Worker) void {
        const reader: source.local.Reader = .init(self.parse);
        var store = storage.Store.open(self.io, self.database);
        defer if (store) |*open| open.close() else |_| {};
        var client = source.http.Client.init(self.cancelled(), self.network);
        defer if (client) |*made| made.deinit() else |_| {};
        const fetcher = source.http.Client.fetcherOf(&client);

        while (self.take()) |job| switch (job) {
            .save => |placement| {
                defer self.gpa.free(placement.output);
                if (store) |*open| {
                    open.savePlacement(placement) catch |err| self.push(.{ .save_failed = err });
                } else |err| self.push(.{ .save_failed = err });
            },
            .settings => |settings| self.writeSettings(settings),
            .autostart => |on| {
                storage.autostart.set(self.gpa, self.io, self.files.autostart, self.files.program, on) catch |err| self.push(.{ .save_failed = err });
                self.push(.{ .autostart = self.files.autostartOn(self.io) });
            },
            .blur => |strength| {
                if (storage.kwin.write(self.gpa, self.io, self.files.kwin, strength)) |_| {
                    self.push(.{ .blur_written = strength });
                } else |err| self.push(.{ .save_failed = err });
                // Read back in its turn, behind a waiting lookup.
                self.loadSystem();
            },
            .load_settings => self.push(.{ .settings = self.files.config.load(self.gpa, self.io, source.local.readRegularFile) }),
            .system => self.push(.{ .system = self.files.system(self.gpa, self.io) }),
            .edit => |made| {
                defer made.arena.promote(self.gpa).deinit();
                const failure: ?anyerror = if (store) |*open| failed: {
                    self.write(open, made) catch |err| break :failed err;
                    break :failed null;
                } else |err| err;
                if (made.number) |number| {
                    _ = self.awaited.fetchSub(1, .release);
                    self.push(.{ .decided = .{ .number = number, .failure = failure } });
                } else if (failure) |err| self.push(.{ .save_failed = err });
            },
            .check => |path| self.push(.{ .file = .{ .path = path, .state = reader.check(self.gpa, self.io, path) } }),
            .load => self.push(.{ .placement = if (store) |*open| open.loadPlacement(self.gpa) else |err| err }),
            .lookup => |request| {
                defer request.arena.promote(self.gpa).deinit();
                var arena: std.heap.ArenaAllocator = .init(self.gpa);
                defer arena.deinit();
                self.script.target = Script.targetOf(request.search.script, self.locale);
                var one: Lookup = .{
                    .gpa = self.gpa,
                    .arena = arena.allocator(),
                    .io = self.io,
                    .store = if (store) |*open| open else |_| null,
                    .reader = reader,
                    .network = fetcher,
                    .cancelled = self.cancelled(),
                    .script = &self.script,
                    .amll_rests = &self.amll_rests,
                    .rests = &self.rests,
                    .sources = request.search.sources,
                    .track = request.track,
                };
                self.push(.{ .lyrics = .{ .sequence = request.sequence, .found = one.run(self.find) } });
                // Lyrics of before are on the screen by now, and word times may take their place.
                one.cancelled = .{ .context = self, .check = givesWay };
                if (self.better(&one)) |found| {
                    if (found) |words| self.push(.{ .better = .{ .sequence = request.sequence, .found = words } });
                } else |err| if (err != error.Cancelled) std.log.warn("no word times looked for: {t}", .{err});
            },
        };
    }

    fn write(self: *Worker, store: *storage.Store, made: Edit) !void {
        switch (made.change) {
            .refuse => |song| try store.refuse(self.gpa, made.track, song),
            .adjust => |new| try store.adjust(self.gpa, made.track, new.song, new.adjustment),
            .choose => |choice| {
                if (choice.payload) |payload| {
                    const now = std.Io.Clock.real.now(self.io).toMilliseconds();
                    // The choice stands without it, at the cost of a request.
                    store.saveLyrics(choice.song, payload, now) catch |err| std.log.warn("lyrics not cached: {t}", .{err});
                }
                // A person's choice is always taken.
                _ = try store.choose(self.gpa, made.track, choice.song, .person);
            },
            .no_lyrics => try store.markNoLyrics(self.gpa, made.track),
        }
    }

    fn writeSettings(self: *Worker, settings: preferences.Settings) void {
        if (self.files.config.save(self.gpa, self.io, settings)) {
            self.unsaved = false;
        } else |err| {
            std.log.warn("settings not saved: {t}", .{err});
            if (!self.unsaved) self.push(.{ .settings_unsaved = err });
            self.unsaved = true;
        }
    }

    /// Blocks for the next job. Null ends the thread.
    fn take(self: *Worker) ?Job {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        while (true) {
            // A save goes first, so a later load reads it and shutdown cannot lose it.
            if (self.save) |placement| {
                self.save = null;
                return .{ .save = placement };
            }
            inline for (.{ "settings", "autostart", "blur" }) |slot| {
                if (@field(self, slot)) |value| {
                    @field(self, slot) = null;
                    return @unionInit(Job, slot, value);
                }
            }
            if (self.edits.items.len > 0) return .{ .edit = self.edits.orderedRemove(0) };
            if (self.stopping) return null;
            // Before the placement, which is asked for after it and waited for last.
            if (self.load_settings) {
                self.load_settings = false;
                return .load_settings;
            }
            if (self.load) {
                self.load = false;
                return .load;
            }
            if (self.lookup) |request| {
                self.lookup = null;
                self.running = request.sequence;
                return .{ .lookup = request };
            }
            // After a lookup: lyrics are waited for, and a check reads a file.
            if (self.check) |path| {
                self.check = null;
                return .{ .check = path };
            }
            // Reading them runs a program.
            if (self.system) {
                self.system = false;
                return .system;
            }
            self.wake.waitUncancelable(self.io, &self.mutex);
        }
    }

    fn cancelled(self: *const Worker) source.http.Cancelled {
        return .{ .context = self, .check = isStale };
    }

    fn isStale(context: *const anyopaque) bool {
        const self: *const Worker = @ptrCast(@alignCast(context));
        return self.newest.load(.acquire) != self.running;
    }

    /// Whether the second look is to stop: also for what a person waits for.
    fn givesWay(context: *const anyopaque) bool {
        const self: *const Worker = @ptrCast(@alignCast(context));
        return self.awaited.load(.acquire) > 0 or isStale(self);
    }

    fn push(self: *Worker, result: Result) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.outbox.push(self.gpa, result);
    }
};

test {
    _ = .{ @import("tests.zig"), @import("settings_tests.zig"), @import("choice_tests.zig"), @import("searcher_tests.zig"), lookup, Script };
}
