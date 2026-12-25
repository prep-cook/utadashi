//! The thread that fetches what the window for choosing lyrics shows: the results of
//! a search and the cover. It is apart from the worker so that neither a search nor
//! the lyrics of the next song wait for the other. It leaves the database alone.
//!
//! The main thread asks, polls `fd` and takes answers with `next`.

const std = @import("std");
const types = @import("types");
const lyrics = @import("lyrics");
const preferences = @import("preferences");
const source = @import("source");
const search = @import("search.zig");
const Lookup = @import("lookup.zig").Lookup;
const Outbox = @import("outbox.zig").Outbox;
const Script = @import("script.zig").Script;

pub const Answer = union(enum) {
    /// What one source found for the search of this number, as soon as it is known. The
    /// songs live in `arena`; there are none when the source has none.
    results: struct { search: u32, songs: []const search.Found, arena: std.heap.ArenaAllocator.State },
    /// Every source was asked. `incomplete`: one of them could not be.
    searched: struct { search: u32, incomplete: bool },
    /// The path of the picture, owned; null when it cannot be had. The file may be gone
    /// once another cover is asked for.
    cover: ?[]const u8,

    /// Frees what the answer holds, with the allocator given to `start`.
    pub fn deinit(self: *Answer, gpa: std.mem.Allocator) void {
        switch (self.*) {
            .results => |results| results.arena.promote(gpa).deinit(),
            .searched => {},
            .cover => |path| if (path) |owned| gpa.free(owned),
        }
        self.* = undefined;
    }

    pub fn kind(self: Answer) std.meta.Tag(Job) {
        return if (self == .cover) .cover else .search;
    }
};

/// Its strings live in `arena`.
const Request = struct {
    number: u32,
    arena: std.heap.ArenaAllocator.State,
    /// The track the window is for, under the names that were typed.
    typed: types.Track,
    search: preferences.Search,
};

const Job = union(enum) { search: Request, cover: [:0]const u8 };

pub const Searcher = struct {
    pub const Options = struct {
        network: source.http.Client.Options = .{},
        /// Tests stand in for the services here, given the network to send on.
        stand_in: ?*const fn (network: source.http.Fetcher) source.http.Fetcher = null,
        /// How long one source is given.
        patience: types.Ms = search.patience_ms,
        /// As for the worker, borrowed for as long as the thread runs.
        locale: []const u8 = "",
        /// XDG_RUNTIME_DIR, for covers that are no file yet. Empty when it is not set.
        runtime_dir: []const u8 = "",
    };

    gpa: std.mem.Allocator,
    io: std.Io,
    options: Options,
    /// Only the thread uses these.
    covers: source.cover.Covers,
    network: source.http.Fetcher,
    /// The job in hand was ended. It is set and cleared under the mutex, and read
    /// without it while a transfer runs.
    ended: std.atomic.Value(bool) = .init(false),
    thread: std.Thread,

    /// Guards every field below.
    mutex: std.Io.Mutex = .init,
    wake: std.Io.Condition = .init,
    /// One slot each: a newer request replaces one not yet begun.
    search: ?Request = null,
    cover: ?[:0]const u8 = null,
    running: ?std.meta.Tag(Job) = null,
    outbox: Outbox(Answer),
    stopping: bool = false,

    /// `gpa` must be thread-safe.
    pub fn start(gpa: std.mem.Allocator, io: std.Io, options: Options) !*Searcher {
        const self = try gpa.create(Searcher);
        errdefer gpa.destroy(self);
        var covers: source.cover.Covers = try .init(gpa, io, options.runtime_dir);
        errdefer covers.deinit();
        var outbox: Outbox(Answer) = try .init();
        errdefer outbox.deinit(gpa);
        self.* = .{ .gpa = gpa, .io = io, .options = options, .covers = covers, .network = undefined, .outbox = outbox, .thread = undefined };
        self.thread = try std.Thread.spawn(.{}, run, .{self});
        return self;
    }

    /// Aborts what runs, drops everything else and removes the cover's file.
    pub fn stop(self: *Searcher) void {
        self.mutex.lockUncancelable(self.io);
        self.stopping = true;
        self.end(.search);
        self.end(.cover);
        self.wake.signal(self.io);
        self.mutex.unlock(self.io);
        self.thread.join();
        self.outbox.deinit(self.gpa);
        self.covers.deinit();
        self.gpa.destroy(self);
    }

    /// For `poll`: readable while `next` has something to return.
    pub fn fd(self: *const Searcher) std.posix.fd_t {
        return self.outbox.fd;
    }

    /// Asks the enabled sources of `settings`, in their order, for `title` by `artist`.
    /// `track` is the one the window is for. No answer to an earlier search follows.
    pub fn find(self: *Searcher, number: u32, title: []const u8, artist: []const u8, track: types.Track, settings: preferences.Search) !void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        errdefer arena.deinit();
        var typed = track;
        typed.title = title;
        typed.artist = artist;
        typed = try typed.copy(arena.allocator());
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.end(.search);
        self.search = .{ .number = number, .arena = arena.state, .typed = typed, .search = settings };
        self.wake.signal(self.io);
    }

    /// Gets the picture at `url`, a player's `mpris:artUrl`. No answer to an earlier
    /// call follows. A running search goes first.
    pub fn getCover(self: *Searcher, url: []const u8) !void {
        const copy = try self.gpa.dupeSentinel(u8, url, 0);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.end(.cover);
        self.cover = copy;
        self.wake.signal(self.io);
    }

    /// The window closed: nothing asked for before is answered.
    pub fn abandon(self: *Searcher) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.end(.search);
        self.end(.cover);
    }

    /// The oldest waiting answer, which the caller now owns.
    pub fn next(self: *Searcher) ?Answer {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.outbox.next();
    }

    /// Ends the job of `kind`, whether it waits, runs or has answers waiting. Call it
    /// with the mutex held.
    fn end(self: *Searcher, kind: std.meta.Tag(Job)) void {
        switch (kind) {
            .search => {
                if (self.search) |request| request.arena.promote(self.gpa).deinit();
                self.search = null;
            },
            .cover => {
                if (self.cover) |url| self.gpa.free(url);
                self.cover = null;
            },
        }
        self.outbox.drop(self.gpa, kind);
        if (self.running == kind) self.ended.store(true, .release);
    }

    fn run(self: *Searcher) void {
        var client = source.http.Client.init(self.cancelled(), self.options.network);
        defer if (client) |*made| made.deinit() else |_| {};
        const network = source.http.Client.fetcherOf(&client);
        self.network = if (self.options.stand_in) |stand_in| stand_in(network) else network;
        while (self.take()) |job| switch (job) {
            .search => |request| {
                defer request.arena.promote(self.gpa).deinit();
                self.ask(request);
            },
            .cover => |url| {
                defer self.gpa.free(url);
                const path = self.covers.get(self.network, url) catch |err| none: {
                    if (err != error.Cancelled) std.log.info("no cover: {t}", .{err});
                    break :none null;
                };
                self.push(.{ .cover = path });
            },
        };
    }

    fn ask(self: *Searcher, request: Request) void {
        var script: Script = .{ .target = Script.targetOf(request.search.script, self.options.locale) };
        var incomplete = false;
        for (request.search.sources) |setting| {
            if (!setting.enabled) continue;
            var scratch: std.heap.ArenaAllocator = .init(self.gpa);
            defer scratch.deinit();
            var one: Lookup = .{
                .gpa = self.gpa,
                .arena = scratch.allocator(),
                .io = self.io,
                .store = null,
                .reader = .init(lyrics.payload.parseLrc),
                .network = self.network,
                .cancelled = self.cancelled(),
                .script = &script,
                .sources = request.search.sources,
                .track = request.typed,
                .patience = self.options.patience,
            };
            var arena: std.heap.ArenaAllocator = .init(self.gpa);
            const songs = search.ask(&one, arena.allocator(), setting.provider) catch |err| failed: {
                if (err == error.Cancelled) return arena.deinit();
                std.log.warn("search at {t} failed: {t}", .{ setting.provider, err });
                one.failed = true;
                break :failed &.{};
            };
            incomplete = incomplete or one.failed;
            self.push(.{ .results = .{ .search = request.number, .songs = songs, .arena = arena.state } });
        }
        self.push(.{ .searched = .{ .search = request.number, .incomplete = incomplete } });
    }

    /// Blocks for the next job. Null ends the thread.
    fn take(self: *Searcher) ?Job {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.running = null;
        self.ended.store(false, .release);
        while (!self.stopping) {
            if (self.search) |request| {
                self.search = null;
                self.running = .search;
                return .{ .search = request };
            }
            if (self.cover) |url| {
                self.cover = null;
                self.running = .cover;
                return .{ .cover = url };
            }
            self.wake.waitUncancelable(self.io, &self.mutex);
        }
        return null;
    }

    /// Hands out an answer of the job in hand, unless that was ended meanwhile.
    fn push(self: *Searcher, answer: Answer) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.ended.load(.acquire)) {
            var unwanted = answer;
            return unwanted.deinit(self.gpa);
        }
        self.outbox.push(self.gpa, answer);
    }

    fn cancelled(self: *const Searcher) source.http.Cancelled {
        return .{ .context = self, .check = isEnded };
    }

    fn isEnded(context: *const anyopaque) bool {
        const self: *const Searcher = @ptrCast(@alignCast(context));
        return self.ended.load(.acquire);
    }
};
