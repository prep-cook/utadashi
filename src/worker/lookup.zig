//! One track's lyrics, from the first place that has them: what a person chose, the
//! lyric file beside the audio, the cache, then the online sources. It runs on the
//! worker thread.

const std = @import("std");
const types = @import("types");
const lyrics = @import("lyrics");
const preferences = @import("preferences");
const source = @import("source");
const storage = @import("store");
const translation = @import("translation.zig");
const amll = @import("amll.zig");
const words = @import("words.zig");
const Script = @import("script.zig").Script;

const match = lyrics.match;
const SongId = types.SongId;

/// Search results of one source whose lyrics are asked for, over both queries.
const tries = 2;
/// The same once lyrics of the track were refused: a service may hold many copies of
/// one file, and those are passed over.
const tries_after_refusal = 8;
/// How long the sources are given, all together, to better line times already found.
const patience_ms: types.Ms = 3_000;
/// How long a source that failed is left alone while others answered: where one cannot be
/// reached from, each song would wait for it anew.
const rest_ms: types.Ms = 5 * std.time.ms_per_min;

/// Lengths are compared by steps of this: the nearest step wins, and word times decide
/// within one, and beyond it for the same recording.
const step_ms = 1_500;
/// Lengths this far apart belong to different cuts, as the matcher has it.
const far_ms = 8_000;
/// The file beside the audio, as a song that can be refused and shifted.
const beside: SongId = .{ .provider = .local, .id = "" };

/// The online part of a lookup, which tests of the worker replace.
pub const Find = *const fn (lookup: *Lookup) anyerror!types.Answer;
/// The second look, which they replace too.
pub const Better = *const fn (lookup: *Lookup) anyerror!?types.Lyrics;

/// A provider's lyric text, and whether the provider rather than the cache gave it.
pub const Got = struct { payload: types.Payload, fresh: bool };

/// What is known of a song's lyrics once its provider or the cache was asked.
const Known = union(enum) {
    lyrics: Got,
    none,
    /// The provider says that the song has no words.
    instrumental,
};

/// Lyrics of high confidence, and the step of the nearest length that their times fit.
const Best = struct { candidate: types.Candidate, got: Got, step: u64 };

/// What the sources gave for the track so far.
pub const Finds = struct {
    best: ?Best = null,
    /// `best` is on the screen, so only what runs with it takes its place.
    shown: bool = false,
    /// Matches of low confidence, not asked for yet.
    low: std.ArrayList(SongId) = .empty,
    /// The songs in `best` and `low` and those that had nothing.
    seen: std.ArrayList(SongId) = .empty,
    /// The sources that had the song when lyrics were found under an earlier query.
    done: std.EnumSet(types.Provider) = .empty,
    /// The song that fits has no words.
    instrumental: bool = false,

    /// Whether nothing that is still to come can be better.
    fn settled(self: *const Finds) bool {
        return self.instrumental or if (self.best) |best| best.step == 0 and timesWords(best.got) else false;
    }

    /// How many songs of `provider` were tried.
    fn tried(self: *const Finds, provider: types.Provider) usize {
        var count: usize = 0;
        for (self.seen.items) |song| count += @intFromBool(song.provider == provider);
        return count;
    }
};

pub const Lookup = struct {
    /// Until when each source is not asked, on the monotonic clock, kept from song to song.
    pub const Rests = std.EnumArray(types.Provider, types.Ms);

    /// Allocates the answer.
    gpa: std.mem.Allocator,
    /// Holds what only this lookup needs.
    arena: std.mem.Allocator,
    io: std.Io,
    /// Null when the database did not open: nothing is remembered then.
    store: ?*storage.Store,
    reader: source.local.Reader,
    network: source.http.Fetcher,
    /// Whether the song is no longer the newest.
    cancelled: source.http.Cancelled,
    script: *Script,
    /// Until when AMLL is not asked, on the monotonic clock, kept from song to song.
    amll_rests: ?*types.Ms = null,
    rests: ?*Rests = null,
    /// The online sources, in the order they are asked.
    sources: preferences.Sources = (preferences.Search{}).sources,
    track: types.Track,
    state: storage.TrackState = .{},
    /// Lyrics that are there could not be had, so "nothing found" is not the whole answer.
    failed: bool = false,
    /// A service answered a search, and one did not. Without any answer it is the network,
    /// which may be back in a moment.
    answered: bool = false,
    unheard: bool = false,
    /// `patience_ms`, which a test shortens.
    patience: types.Ms = patience_ms,
    /// On the monotonic clock, once lyrics are held: no request lasts beyond it.
    deadline: ?types.Ms = null,
    /// What `run` answered with, where that was the matcher's choice and times lines only.
    held: ?struct { song: SongId, got: Got } = null,

    /// A person's decision wins, then the file beside the audio, then the song the URL
    /// names, then what the matcher chose before, as far as the cache has it, then
    /// `find`. A person's song that cannot be had gives way to the file only, a person's
    /// file to everything: it stays chosen for when it is back.
    pub fn run(self: *Lookup, find: Find) !types.Answer {
        if (self.store) |store| {
            if (store.loadTrack(self.arena, self.track)) |state| {
                self.state = state;
            } else |err| std.log.warn("decisions about the track not read: {t}", .{err});
        }
        if (self.state.no_lyrics) return .missing;
        const chosen: ?SongId = if (self.state.choice) |choice|
            if (choice.by == .person) choice.song else null
        else
            null;
        if (chosen) |song| {
            if (song.provider == .local) {
                if (try self.fromFile(song)) |answer| return answer;
            } else if (try self.payloadOf(song)) |got| return self.accept(song, got);
        }
        if (!self.refused(beside)) {
            if (try self.fromFile(beside)) |answer| return answer;
        }
        // The person chose that song: no other online one stands in for it.
        if (chosen) |song| {
            if (song.provider != .local) return self.nothing();
        }
        if (match.exactId(self.track.url)) |song| {
            if (!self.refused(song)) switch (try self.known(song)) {
                .lyrics => |got| return self.accept(song, got),
                .instrumental => return .missing,
                .none => {},
            };
        }
        if (self.state.choice) |choice| {
            if (choice.song.provider != .local) {
                if (self.cached(choice.song)) |hit| {
                    if (hit == .lyrics) return self.again(choice.song, .{ .payload = hit.lyrics, .fresh = false });
                }
            }
        }
        return find(self);
    }

    /// The matcher's choice of before. It is held for `better`, unless someone shifted it.
    fn again(self: *Lookup, song: SongId, got: Got) !types.Answer {
        const answer = try self.accept(song, got);
        if (answer.lyrics.adjustment == 0 and !words.timed(answer.lyrics.lines)) self.held = .{ .song = song, .got = got };
        return answer;
    }

    /// Word times in place of what `run` answered with. Null when there is nothing better.
    pub const better = words.better;

    /// Asks the online sources, as few times as it takes. The second query goes to all of
    /// them when the first turned up no lyrics, and else to those that had nothing that
    /// fits. The most one lookup asks is 19 requests, those to AMLL aside: the song a URL
    /// names (1, by `run`), then at each of the four two searches, which are two requests
    /// each at QQ Music, and the lyrics of two results. After a refusal it is 8 results each
    /// and 43 requests.
    pub fn search(self: *Lookup) !types.Answer {
        var finds: Finds = .{};
        if (try self.seek(&finds)) |answer| return answer;
        if (finds.instrumental) return .missing;
        const best = finds.best orelse return self.nothing();
        if (!timesWords(best.got)) try words.noteAsked(self, best.candidate.song);
        return self.accept(best.candidate.song, best.got);
    }

    /// Leaves what the sources have in `finds`. Returns an answer only for a match of low
    /// confidence, where there is no other.
    pub fn seek(self: *Lookup, finds: *Finds) !?types.Answer {
        for (try match.queries(self.arena, self.track)) |query| {
            const answered = try self.ask(query, finds);
            if (finds.instrumental) return null;
            if (finds.best == null) {
                if (try self.doubtful(finds)) |answer| return answer;
            }
            // When no source answered, none is asked again.
            if (finds.settled() or !answered) break;
            if (finds.best != null) for (finds.seen.items) |song| finds.done.insert(song.provider);
        }
        return null;
    }

    /// Asks each source that may better `finds`. Returns whether one answered.
    fn ask(self: *Lookup, query: types.Query, finds: *Finds) !bool {
        var answered = false;
        var asked: std.EnumSet(types.Provider) = .empty;
        var silent: std.EnumSet(types.Provider) = .empty;
        while (self.next(asked, finds)) |provider| {
            asked.insert(provider);
            const results = self.candidates(provider, query) catch |err| {
                try noted(provider, err);
                // What was cut short for the patience's sake tells nothing.
                if (!self.expired()) silent.insert(provider);
                self.unheard = true;
                continue;
            };
            answered = true;
            self.rest(&silent);
            try self.take(provider, results, finds);
        }
        return answered;
    }

    /// A source has answered, so the network is there, and `silent` failed by themselves.
    fn rest(self: *Lookup, silent: *std.EnumSet(types.Provider)) void {
        self.answered = true;
        const rests = self.rests orelse return;
        var each = silent.iterator();
        while (each.next()) |provider| rests.set(provider, self.monotonic() + rest_ms);
        silent.* = .empty;
    }

    /// The first source in the person's order that is not in `asked` and may better `finds`.
    fn next(self: *const Lookup, asked: std.EnumSet(types.Provider), finds: *const Finds) ?types.Provider {
        if (finds.settled() or self.expired()) return null;
        var first: ?types.Provider = null;
        for (self.sources) |setting| {
            const provider = setting.provider;
            if (!setting.enabled or asked.contains(provider) or !self.mayOffer(provider, finds)) continue;
            if (self.rests) |rests| if (self.monotonic() < rests.get(provider)) continue;
            // Once the patience runs, LRCLIB goes before the others: it answers in a third
            // of a second, while QQ Music's search takes 1 to 3 s (seen on 2026-12-25).
            // It takes nothing from their lyrics of the same length, which have word times.
            if (provider == .lrclib and finds.best != null) return provider;
            if (first == null) first = provider;
        }
        return first;
    }

    fn mayOffer(self: *const Lookup, provider: types.Provider, finds: *const Finds) bool {
        // A source that had the song has it under its other spelling too.
        if (finds.done.contains(provider) or finds.tried(provider) == self.most()) return false;
        const best = finds.best orelse return true;
        // LRCLIB times lines only, so only a nearer length betters what is held.
        return provider != .lrclib or best.step > 0;
    }

    /// Tries the results of one source, the nearest in length first.
    fn take(self: *Lookup, provider: types.Provider, results: []const types.Candidate, finds: *Finds) !void {
        const choices = try self.arena.dupe(match.Choice, try match.rank(self.arena, self.track, results));
        std.mem.sort(match.Choice, choices, Order{ .lookup = self, .results = results }, Order.before);
        for (choices) |choice| {
            if (finds.settled() or self.expired() or finds.tried(provider) == self.most()) return;
            const candidate = results[choice.index];
            const song = candidate.song;
            if (self.refused(song) or contains(finds.seen.items, song)) continue;
            if (choice.confidence == .low) {
                // Another cut's lines would run at the wrong time.
                if (self.apart(candidate)) |ms| if (ms >= far_ms) continue;
                try finds.seen.append(self.arena, song);
                try finds.low.append(self.arena, song);
                continue;
            }
            if (!self.mayBetter(finds, candidate)) continue;
            try finds.seen.append(self.arena, song);
            const step = self.stepOf(candidate);
            switch (try self.known(song)) {
                .lyrics => |got| {
                    if (try self.repeatsRefused(got.payload)) continue;
                    const fits = try self.takesPlace(finds, got, step) orelse continue;
                    finds.best = .{ .candidate = candidate, .got = got, .step = fits };
                    if (self.deadline == null) self.deadline = self.monotonic() + self.patience;
                },
                // A nearer song without words: what others sing to it is not this one.
                .instrumental => finds.instrumental = if (finds.best) |best| step < best.step else true,
                .none => {},
            }
        }
    }

    /// The step for `got` to take the place of the best, null when that one stays. The
    /// nearer length wins, and word times within a step. Word times of another length win
    /// too where their lines start with those of the nearer: that is the same recording.
    fn takesPlace(self: *Lookup, finds: *Finds, got: Got, step: u64) !?u64 {
        const best = if (finds.best) |*held| held else return step;
        const nearer = step < best.step;
        if (timesWords(got) == timesWords(best.got)) return if (nearer) step else null;
        if (timesWords(got)) {
            if (step <= best.step and !finds.shown) return step;
            return if (try self.together(best.got, got)) best.step else null;
        }
        if (!nearer) return null;
        if (!try self.together(got, best.got)) return step;
        best.step = step;
        return null;
    }

    fn together(self: *Lookup, plain: Got, worded: Got) !bool {
        const lines = (try lyrics.payload.parse(self.arena, plain.payload)).lines;
        return words.together(lines, (try lyrics.payload.parse(self.arena, worded.payload)).lines);
    }

    /// Whether the lyrics of `candidate`, of high confidence, could be better than the best.
    fn mayBetter(self: *const Lookup, finds: *const Finds, candidate: types.Candidate) bool {
        const best = finds.best orelse return true;
        const step = self.stepOf(candidate);
        if (step < best.step) return true;
        if (timesWords(best.got) or candidate.song.provider == .lrclib) return false;
        if (step > best.step) return true;
        // Sources name albums in their own ways, so only one source's are compared.
        const album = self.track.album;
        return album.len == 0 or best.candidate.song.provider != candidate.song.provider or
            !std.mem.eql(u8, best.candidate.album, album) or std.mem.eql(u8, candidate.album, album);
    }

    /// The first match of low confidence that has lyrics.
    fn doubtful(self: *Lookup, finds: *Finds) !?types.Answer {
        for (finds.low.items) |song| {
            const got = try self.payloadOf(song) orelse continue;
            if (try self.repeatsRefused(got.payload)) continue;
            return try self.accept(song, got);
        }
        finds.low.clearRetainingCapacity();
        return null;
    }

    /// How many results of one source are tried.
    fn most(self: *const Lookup) usize {
        return if (self.state.refused.len == 0) tries else tries_after_refusal;
    }

    /// Between the lengths. Null when either is unknown.
    fn apart(self: *const Lookup, candidate: types.Candidate) ?u64 {
        return @abs((self.track.duration orelse return null) - (candidate.duration orelse return null));
    }

    /// How far off the length is. Where the player tells none all are equal, and a
    /// candidate without one comes after all whose length is known.
    fn stepOf(self: *const Lookup, candidate: types.Candidate) u64 {
        if (self.track.duration == null) return 0;
        return if (self.apart(candidate)) |ms| ms / step_ms else far_ms / step_ms + 1;
    }

    /// Whether `payload` has the lines of refused lyrics, which the cache still holds:
    /// a copy of what was refused is no other answer.
    fn repeatsRefused(self: *Lookup, payload: types.Payload) !bool {
        if (self.state.refused.len == 0) return false;
        const lines = (try lyrics.payload.parse(self.arena, payload)).lines;
        for (self.state.refused) |song| {
            const hit = self.cached(song) orelse continue;
            if (hit != .lyrics) continue;
            const other = (try lyrics.payload.parse(self.arena, hit.lyrics)).lines;
            if (other.len != lines.len) continue;
            for (lines, other) |a, b| {
                if (a.start != b.start or !std.mem.eql(u8, a.text, b.text)) break;
            } else return true;
        }
        return false;
    }

    pub fn monotonic(self: *const Lookup) types.Ms {
        return std.Io.Clock.awake.now(self.io).toMilliseconds();
    }

    pub fn expired(self: *const Lookup) bool {
        return if (self.deadline) |deadline| self.monotonic() >= deadline else false;
    }

    /// The network, with no further request once the lookup is not wanted.
    pub fn fetcher(self: *Lookup) source.http.Fetcher {
        return .{ .context = self, .send = send };
    }

    fn send(context: *anyopaque, gpa: std.mem.Allocator, request: source.http.Request) anyerror![]u8 {
        const self: *Lookup = @ptrCast(@alignCast(context));
        if (self.cancelled.now()) return error.Cancelled;
        var limited = request;
        if (self.deadline) |deadline| limited.timeout_ms = @intCast(@max(deadline - self.monotonic(), 1));
        const body = try self.network.fetch(gpa, limited);
        // What arrives for a song that is gone is not taken, so nothing records it.
        if (self.cancelled.now()) {
            gpa.free(body);
            return error.Cancelled;
        }
        return body;
    }

    pub fn candidates(self: *Lookup, provider: types.Provider, query: types.Query) ![]types.Candidate {
        return switch (provider) {
            .kugou => source.kugou.search(self.arena, self.fetcher(), query),
            inline .netease, .qqmusic, .lrclib => |tag| @field(source, @tagName(tag)).search(self.arena, self.fetcher(), query.text),
            .local => unreachable,
        };
    }

    fn fetch(self: *Lookup, song: SongId) !?types.Payload {
        return switch (song.provider) {
            inline .netease, .kugou, .qqmusic, .lrclib => |tag| @field(source, @tagName(tag)).fetch(self.arena, self.fetcher(), song.id),
            .local => unreachable,
        };
    }

    /// The lyrics of `song`. Null when there are none, the provider is off or it could
    /// not be asked.
    pub fn payloadOf(self: *Lookup, song: SongId) !?Got {
        return switch (try self.known(song)) {
            .lyrics => |got| got,
            .none, .instrumental => null,
        };
    }

    /// From the cache, else from the provider. `none` also when it could not be asked.
    fn known(self: *Lookup, song: SongId) !Known {
        // A row of its own beside the song's: no provider's ID has a slash.
        const wordless: SongId = .{ .provider = song.provider, .id = try self.arena.print("instrumental/{s}", .{song.id}) };
        if (self.cached(song)) |hit| return switch (hit) {
            .lyrics => |payload| .{ .lyrics = .{ .payload = payload, .fresh = false } },
            .none => if (self.cached(wordless) != null) .instrumental else .none,
        };
        if (!self.enabled(song.provider)) return .none;
        const payload = self.fetch(song) catch |err| {
            if (err == error.Instrumental) {
                self.remember(song, null);
                self.remember(wordless, null);
                return .instrumental;
            }
            try self.unanswered(song.provider, err);
            return .none;
        };
        // Only an answer is remembered, never a failed request.
        if (payload == null) self.remember(song, null);
        return .{ .lyrics = .{ .payload = payload orelse return .none, .fresh = true } };
    }

    /// Whether a source that is on is not asked for now.
    pub fn resting(self: *const Lookup) bool {
        const rests = self.rests orelse return false;
        return for (self.sources) |setting| {
            if (setting.enabled and self.monotonic() < rests.get(setting.provider)) break true;
        } else false;
    }

    /// A provider that could not be asked does not stop the others.
    pub fn unanswered(self: *Lookup, provider: types.Provider, err: anyerror) !void {
        try noted(provider, err);
        self.failed = true;
    }

    fn noted(provider: types.Provider, err: anyerror) !void {
        switch (err) {
            error.OutOfMemory, error.Cancelled => return err,
            else => {},
        }
        std.log.warn("{t} gave no answer: {t}", .{ provider, err });
    }

    pub fn enabled(self: *const Lookup, provider: types.Provider) bool {
        for (self.sources) |setting| {
            if (setting.provider == provider) return setting.enabled;
        }
        unreachable;
    }

    fn nothing(self: *const Lookup) types.Answer {
        return if (self.failed or self.unheard and !self.answered) .offline else .missing;
    }

    fn refused(self: *const Lookup, song: SongId) bool {
        return contains(self.state.refused, song);
    }

    /// The file a person chose or the one beside the audio. One that cannot be read or
    /// parsed gives way to what comes after it.
    fn fromFile(self: *Lookup, song: SongId) !?types.Answer {
        const read = (if (song.id.len == 0)
            self.reader.find(self.gpa, self.io, self.track.url, self.state.refused)
        else
            self.reader.read(self.gpa, self.io, song.id)) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => {
                std.log.warn("lyric file not read: {t}", .{err});
                return null;
            },
        };
        var found = read orelse return null;
        errdefer found.deinit(self.gpa);
        try self.finish(&found, song);
        return .{ .lyrics = found };
    }

    /// Saves what was accepted and makes the answer of it.
    pub fn accept(self: *Lookup, song: SongId, got: Got) !types.Answer {
        if (got.fresh) self.remember(song, got.payload);
        var found = try amll.replacement(self, song, got.payload.translation) orelse service: {
            var parsed = try lyrics.payload.parse(self.gpa, got.payload);
            errdefer parsed.deinit(self.gpa);
            try translation.attach(self.gpa, &parsed, got.payload.translation);
            break :service parsed;
        };
        errdefer found.deinit(self.gpa);
        try self.finish(&found, song);
        return .{ .lyrics = found };
    }

    /// Records `song` as the track's lyrics, puts `found` in the reader's script and
    /// gives it the song's name and shift.
    fn finish(self: *Lookup, found: *types.Lyrics, song: SongId) !void {
        // From the file or the cache no request was made, and the song may be gone.
        if (self.cancelled.now()) return error.Cancelled;
        const adjustment = self.record(song);
        try self.script.apply(self.gpa, found);
        var arena = found.arena.promote(self.gpa);
        defer found.arena = arena.state;
        found.song = try song.copy(arena.allocator());
        found.adjustment = adjustment;
    }

    /// Makes an online `song` the matcher's choice, which changes nothing against a
    /// person's, and returns the shift kept for this song, whether or not that was
    /// saved. A file is no choice: the online one stays, for when the file is gone.
    fn record(self: *Lookup, song: SongId) types.Ms {
        const store = self.store orelse return 0;
        if (song.provider != .local) {
            if (store.choose(self.gpa, self.track, song, .matcher)) |_| {} else |err| {
                std.log.warn("choice not saved: {t}", .{err});
            }
        }
        return store.loadAdjustment(self.arena, self.track, song) catch |err| {
            std.log.warn("shift of the lyrics not read: {t}", .{err});
            return 0;
        };
    }

    /// Milliseconds since 1970, which the cache ages its rows by.
    fn now(self: *const Lookup) types.Ms {
        return std.Io.Clock.real.now(self.io).toMilliseconds();
    }

    pub fn cached(self: *Lookup, song: SongId) ?storage.Cached {
        const store = self.store orelse return null;
        const hit = store.loadLyrics(self.arena, song, self.now()) catch |err| {
            std.log.warn("cache not read: {t}", .{err});
            return null;
        } orelse return null;
        // Kept text may hold nothing but credits, which counts as having none.
        if (hit == .lyrics) {
            const sung = source.singable(self.arena, hit.lyrics) catch |err| {
                std.log.warn("cache not read: {t}", .{err});
                return null;
            };
            if (!sung) return .none;
        }
        return hit;
    }

    pub fn remember(self: *Lookup, song: SongId, payload: ?types.Payload) void {
        const store = self.store orelse return;
        store.saveLyrics(song, payload, self.now()) catch |err| std.log.warn("lyrics not cached: {t}", .{err});
    }
};

/// Sorts what the matcher accepted by length, and else leaves its order.
const Order = struct {
    lookup: *const Lookup,
    results: []const types.Candidate,

    fn before(self: Order, a: match.Choice, b: match.Choice) bool {
        if (a.confidence != b.confidence) return a.confidence == .high;
        return self.lookup.stepOf(self.results[a.index]) < self.lookup.stepOf(self.results[b.index]);
    }
};

pub fn timesWords(got: Got) bool {
    return got.payload.format != .lrc;
}

fn contains(songs: []const SongId, song: SongId) bool {
    for (songs) |other| {
        if (other.provider == song.provider and std.mem.eql(u8, other.id, song.id)) return true;
    }
    return false;
}

test {
    _ = .{ @import("lookup_tests.zig"), @import("lookup_bounds_tests.zig"), @import("lookup_length_tests.zig"), @import("lookup_qqmusic_tests.zig"), @import("lookup_amll_tests.zig"), @import("words_tests.zig") };
}
