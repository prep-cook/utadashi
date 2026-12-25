//! The resident program's side of its windows: starts the settings program, does what
//! its messages ask for, and tells it the state of the program.

const std = @import("std");
const link = @import("link");
const preferences = @import("preferences");
const session = @import("session");
const types = @import("types");
const worker = @import("worker");
const launching = @import("launch.zig");

const Allocator = std.mem.Allocator;

pub const Window = link.Window;

/// How long a started program is given to say hello before another may be started.
const patience_ms = 10_000;

/// The parts of the program that the windows change.
pub const Program = struct {
    session: *session.Session,
    settings: *preferences.Preferences,
    jobs: *worker.Worker,
};

/// What is left for the caller to do about a message.
pub const Request = union(enum) {
    /// Apply what differs between these, shown before, and the settings shown now.
    settings: preferences.Settings,
    /// Look the lyrics of the current track up under this number.
    look_up: u64,
    /// Ask whether KWin can blur.
    ask_kwin,
    /// The output's name, empty for the compositor's choice.
    output: []const u8,
    lock: bool,
    reset_position,
};

/// The rest of `link.State`, which the caller knows.
pub const Facts = struct {
    outputs: []const []const u8,
    output: []const u8,
    output_width: ?u32,
    locked: bool,
    /// The compositor blurs what is behind the panel.
    blurs: bool,
    /// KWin does it, so that its strength can be set.
    kwin: bool,
};

/// A value with the memory of its strings.
fn Kept(comptime Value: type) type {
    return struct {
        arena: std.heap.ArenaAllocator.State,
        value: Value,

        fn init(gpa: Allocator, value: Value) Allocator.Error!@This() {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            errdefer arena.deinit();
            const copy = try value.copy(arena.allocator());
            return .{ .arena = arena.state, .value = copy };
        }

        fn deinit(self: @This(), gpa: Allocator) void {
            self.arena.promote(gpa).deinit();
        }
    };
}

/// What the search window is for.
const Subject = struct {
    /// Never given twice, so that a message for another song is known.
    number: u32,
    /// Null when nothing played.
    kept: ?Kept(types.Track),
    /// The `mpris:artUrl` last asked for and the picture's path, both owned.
    cover_url: []const u8 = "",
    cover: ?[]const u8 = null,
    /// The window has not been told of the track as it is.
    untold: bool = true,

    fn deinit(self: *Subject, gpa: Allocator) void {
        if (self.kept) |kept| kept.deinit(gpa);
        gpa.free(self.cover_url);
        if (self.cover) |path| gpa.free(path);
    }
};

pub const Options = struct {
    /// Of the running program. The settings program is beside it.
    program: []const u8,
    /// What the program gets, and where XDG_RUNTIME_DIR is read. Borrowed.
    environment: *const std.process.Environ.Map,
    /// The reader's, borrowed.
    locale: []const u8,
};

pub const Windows = struct {
    gpa: Allocator,
    server: link.Server,
    searcher: *worker.Searcher,
    /// Of the settings program, owned.
    path: []const u8,
    environment: *const std.process.Environ.Map,
    /// Autostart and the blur strength as last read or asked for; null before a window needed them.
    system: worker.System = .{},
    /// A window has said hello and is not known to have gone.
    connected: bool = false,
    /// The program was started and has not said hello, which it does once it has a window:
    /// until when that is waited for.
    starting: ?types.Ms = null,
    /// What was asked for last while it started, its token owned.
    deferred: ?link.Show = null,
    /// The state last sent, in its own memory. Null when the window has none.
    told: ?Kept(link.State) = null,
    /// Null while there is no search window.
    subject: ?Subject = null,
    /// The search window has said hello and has not been closed, so it says none again.
    searching: bool = false,
    /// The number of the last subject.
    subjects: u32 = 0,
    /// The song last told to be in use, its `id` owned.
    in_use: ?types.SongId = null,
    /// What the current search found, which a choice is taken from.
    found: std.ArrayList(worker.SearchAnswer) = .empty,
    /// The file being checked and the song it was chosen for. It outlives the window.
    file: ?struct { number: u32, kept: Kept(types.Track), path: []const u8 } = null,
    /// The message that the last request borrows from.
    heard: ?std.json.Parsed(link.ToProgram) = null,

    /// Listens for windows.
    pub fn init(gpa: Allocator, io: std.Io, options: Options) !Windows {
        const runtime_dir = options.environment.get("XDG_RUNTIME_DIR");
        const directory = std.fs.path.dirname(options.program) orelse "/";
        const path = try std.fs.path.join(gpa, &.{ directory, "utadashi-settings" });
        errdefer gpa.free(path);
        var server: link.Server = try .init(gpa, runtime_dir);
        errdefer server.deinit();
        const searcher = try worker.Searcher.start(gpa, io, .{ .locale = options.locale, .runtime_dir = runtime_dir.? });
        return .{ .gpa = gpa, .server = server, .searcher = searcher, .path = path, .environment = options.environment };
    }

    /// Closes the connection, at which the windows close, and does not wait for them.
    pub fn deinit(self: *Windows) void {
        self.server.deinit();
        self.gone();
        self.dropDeferred();
        self.searcher.stop();
        if (self.heard) |message| message.deinit();
        self.dropFile();
        self.found.deinit(self.gpa);
        self.gpa.free(self.path);
        self.* = undefined;
    }

    /// What to poll.
    pub fn pollFds(self: *const Windows) [4]std.posix.pollfd {
        const answers: std.posix.pollfd = .{ .fd = self.searcher.fd(), .events = std.posix.POLL.IN, .revents = 0 };
        return self.server.pollfds() ++ [_]std.posix.pollfd{answers};
    }

    /// Serves the socket after `fds`, from `pollFds`, were polled. The search's answers
    /// are taken by `follow`.
    pub fn handle(self: *Windows, fds: *const [4]std.posix.pollfd) !void {
        try self.server.handle(fds[0..3]);
    }

    /// Shows `window`, starting the settings program unless it runs or is on its way.
    /// `token` lets the window take the focus and may be empty. False when the program
    /// cannot be started.
    pub fn open(self: *Windows, window: Window, token: []const u8, now: types.Ms) !bool {
        try self.post(.{ .show = .{ .window = window, .token = token } });
        // A window that did not take it is gone, or there was none.
        if (self.server.window != null) return true;
        if (self.starting) |until| if (now < until) {
            const copy = try self.gpa.dupe(u8, token);
            self.dropDeferred();
            self.deferred = .{ .window = window, .token = copy };
            return true;
        };
        self.dropDeferred();
        launching.launch(self.gpa, self.path, @tagName(window), token, self.environment) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NotStarted => {
                std.log.warn("not started: {s}", .{self.path});
                self.starting = null;
                self.dropSubject();
                return false;
            },
        };
        self.starting = now + patience_ms;
        return true;
    }

    /// Whether the started program has had its time without saying hello, so that it
    /// shows no window: it has ended or hangs. True once.
    pub fn overdue(self: *Windows, now: types.Ms) bool {
        const until = self.starting orelse return false;
        if (now < until) return false;
        self.starting = null;
        self.dropDeferred();
        return true;
    }

    /// Takes the messages that came, up to one that leaves something to the caller,
    /// which lasts until the next call.
    pub fn next(self: *Windows, program: Program) !?Request {
        while (true) {
            if (self.heard) |message| message.deinit();
            self.heard = null;
            switch (self.server.next() orelse return null) {
                .message => |message| {
                    self.heard = message;
                    if (try self.take(message.value, program)) |request| return request;
                },
                .gone => {
                    self.gone();
                    return self.take(.{ .closed = .settings }, program);
                },
            }
        }
    }

    fn take(self: *Windows, message: link.ToProgram, program: Program) !?Request {
        switch (message) {
            .hello => |show| return self.greet(show, program),
            .change => |asked| {
                const before = program.settings.shown;
                if (asked.commit) {
                    try program.settings.commit(asked.change);
                    program.jobs.saveSettings(program.settings.committed);
                } else try program.settings.preview(asked.change);
                return .{ .settings = before };
            },
            .output => |name| return .{ .output = name },
            .lock => |on| return .{ .lock = on },
            .reset_position => return .reset_position,
            .autostart => |on| {
                program.jobs.setAutostart(on);
                self.takeRequested(.{ .autostart = on, .blur = self.system.blur });
            },
            .blur_strength => |strength| {
                program.jobs.setBlur(strength);
                self.takeRequested(.{ .autostart = self.system.autostart, .blur = strength });
            },
            .closed => |window| switch (window) {
                .settings => {
                    const before = program.settings.shown;
                    program.settings.drop();
                    return .{ .settings = before };
                },
                .search => {
                    self.searching = false;
                    self.dropSubject();
                },
            },
            .search => |asked| {
                const subject = self.subjectOf(asked.song) orelse return null;
                self.dropFound();
                const searched_for: types.Track = if (subject.kept) |kept| kept.value else .{ .title = "" };
                try self.searcher.find(asked.number, asked.title, asked.artist, searched_for, program.settings.shown.search());
            },
            .choose => |choice| {
                const chosen_for = self.trackOf(choice.song) orelse return null;
                const payload = self.payloadOf(choice.lyrics) orelse {
                    std.log.warn("a choice that the current search did not find is refused", .{});
                    return null;
                };
                try program.jobs.choose(choice.song, chosen_for, choice.lyrics, payload);
                return self.settle(program, chosen_for);
            },
            .no_lyrics => |choice| {
                const chosen_for = self.trackOf(choice.song) orelse return null;
                try program.jobs.markNoLyrics(choice.song, chosen_for);
                return self.settle(program, chosen_for);
            },
            .choose_file => |choice| {
                const kept: Kept(types.Track) = try .init(self.gpa, self.trackOf(choice.song) orelse return null);
                errdefer kept.deinit(self.gpa);
                const copy = try self.gpa.dupe(u8, choice.path);
                self.dropFile();
                self.file = .{ .number = choice.song, .kept = kept, .path = copy };
                try program.jobs.checkFile(choice.path);
            },
        }
        return null;
    }

    /// Takes what a window asked of the system for done until the worker has read what is.
    /// The window, which shows what it asked for, is told in any case, and again if it failed.
    fn takeRequested(self: *Windows, system: worker.System) void {
        self.system = system;
        self.dropTold();
    }

    /// A hello from the program, from a second one that has made way for it, or for a
    /// window of it that was closed and is shown again.
    fn greet(self: *Windows, show: link.Show, program: Program) !?Request {
        self.starting = null;
        if (show.window == .search) {
            // From a window that is open, the hello is that of a second program: a new request.
            // Otherwise what was chosen for is for the song that played then.
            if (self.searching or self.subject == null) try self.aim(program.session);
            self.searching = true;
        }
        if (self.connected) return null;
        self.connected = true;
        if (self.deferred) |asked| try self.post(.{ .show = asked });
        self.dropDeferred();
        program.jobs.loadSystem();
        return .ask_kwin;
    }

    /// The answer of the worker to a file that was chosen. Returns the number to look the
    /// lyrics up under when the track it was chosen for plays.
    pub fn checked(self: *Windows, program: Program, path: []const u8, state: worker.FileState) !?Request {
        const file = if (self.file) |*file| file else return null;
        // Another one has been chosen since.
        if (!std.mem.eql(u8, file.path, path)) return null;
        switch (state) {
            .usable => {
                // This turn may have told the length.
                _ = try self.correct(&file.kept, program.session);
                try program.jobs.choose(file.number, file.kept.value, .{ .provider = .local, .id = path }, null);
                return self.settle(program, file.kept.value);
            },
            inline else => |reason| try self.post(.{ .file_refused = .{ .song = file.number, .path = path, .reason = @field(Reason, @tagName(reason)) } }),
        }
        self.dropFile();
        return null;
    }

    const Reason = @FieldType(@FieldType(link.ToWindow, "file_refused"), "reason");

    /// The worker's answer to a decision made for the song of `number`.
    pub fn decided(self: *Windows, number: u32, failure: ?anyerror) !void {
        if (failure) |err| std.log.warn("choice not saved: {t}", .{err});
        try self.post(if (failure == null) .{ .chosen = .{ .song = number } } else .{ .not_saved = .{ .song = number } });
    }

    /// After a decision was handed to the worker: a file chosen for the same song is
    /// given up, whose track `chosen_for` may be.
    fn settle(self: *Windows, program: Program, chosen_for: types.Track) ?Request {
        const sequence = program.session.decided(chosen_for);
        if (self.file) |file| if (session.sameRecording(file.kept.value, chosen_for)) self.dropFile();
        return if (sequence) |number| .{ .look_up = number } else null;
    }

    /// Tells the window the state when it has changed since it was last told.
    pub fn tell(self: *Windows, settings: preferences.Settings, facts: Facts) !void {
        const state: link.State = .{
            .settings = settings,
            .outputs = facts.outputs,
            .output = facts.output,
            .output_width = facts.output_width,
            .locked = facts.locked,
            .autostart = self.system.autostart orelse false,
            .blur_strength = if (facts.kwin) self.system.blur else null,
            .blurs = facts.blurs,
        };
        if (self.told) |told| if (told.value.eql(state)) return;
        const told: Kept(link.State) = try .init(self.gpa, state);
        if (self.told) |old| old.deinit(self.gpa);
        self.told = told;
        try self.post(.{ .state = state });
    }

    /// Keeps up with what plays, `cover` being the picture its player names, and passes
    /// on what the search found. Call it after the session has followed the player.
    pub fn follow(self: *Windows, current: *const session.Session, cover: []const u8) !void {
        if (self.file) |*file| _ = try self.correct(&file.kept, current);
        // A window that was asked for while nothing played turns to the first song that does.
        if (self.subject) |subject| if (subject.kept == null and current.track != null) try self.aim(current);
        const subject = if (self.subject) |*subject| subject else return;
        if (subject.kept) |*kept| subject.untold = try self.correct(kept, current) or subject.untold;
        if (!self.connected) return;
        const playing = if (subject.kept) |kept| current.isPlaying(kept.value) else false;
        if (playing and cover.len > 0 and !std.mem.eql(u8, subject.cover_url, cover)) {
            const url = try self.gpa.dupe(u8, cover);
            self.gpa.free(subject.cover_url);
            subject.cover_url = url;
            // Its file does not outlast the next request.
            subject.untold = subject.untold or subject.cover != null;
            if (subject.cover) |path| self.gpa.free(path);
            subject.cover = null;
            try self.searcher.getCover(cover);
        }
        if (subject.untold) try self.introduce();
        const song = if (playing) current.inUse() else null;
        if (!sameSong(self.in_use, song)) {
            const copy: ?types.SongId = if (song) |new| .{ .provider = new.provider, .id = try self.gpa.dupe(u8, new.id) } else null;
            if (self.in_use) |old| self.gpa.free(old.id);
            self.in_use = copy;
            try self.post(.{ .in_use = copy });
        }
        while (self.searcher.next()) |answer| try self.pass(answer);
    }

    /// Tells the window what it is for.
    fn introduce(self: *Windows) !void {
        const subject = &self.subject.?;
        subject.untold = false;
        try self.post(.{ .song = .{ .number = subject.number, .track = if (subject.kept) |kept| kept.value else null, .cover = subject.cover } });
    }

    /// Takes over what the player told late about a track that still plays, so that a
    /// choice is stored for the right recording. False when there is nothing new.
    fn correct(self: *Windows, kept: *Kept(types.Track), current: *const session.Session) !bool {
        if (!current.isPlaying(kept.value)) return false;
        var told = current.track.?;
        // A length once known is what tells another recording of the same name apart.
        told.duration = told.duration orelse kept.value.duration;
        if (told.duration == kept.value.duration and std.mem.eql(u8, told.album, kept.value.album) and
            std.mem.eql(u8, told.url, kept.value.url)) return false;
        const corrected: Kept(types.Track) = try .init(self.gpa, told);
        kept.deinit(self.gpa);
        kept.* = corrected;
        return true;
    }

    /// Makes the search window one for what plays now, unless it is already. Called at the
    /// moment a person asks for that window, which may be before it can be opened.
    pub fn aim(self: *Windows, current: *const session.Session) !void {
        if (self.subject) |subject| {
            if (if (subject.kept) |kept| current.isPlaying(kept.value) else current.track == null) return;
        }
        const kept: ?Kept(types.Track) = if (current.track) |playing| try .init(self.gpa, playing) else null;
        self.dropSubject();
        self.subjects += 1;
        self.subject = .{ .number = self.subjects, .kept = kept };
    }

    /// Passes an answer of the searcher on, whose results are kept for a choice.
    fn pass(self: *Windows, answer: worker.SearchAnswer) !void {
        switch (answer) {
            .results => |results| {
                {
                    var owned = answer;
                    errdefer owned.deinit(self.gpa);
                    try self.found.append(self.gpa, answer);
                }
                var arena: std.heap.ArenaAllocator = .init(self.gpa);
                defer arena.deinit();
                const songs = try arena.allocator().alloc(link.Result, results.songs.len);
                for (songs, results.songs) |*song, found| song.* = try self.resultOf(arena.allocator(), found);
                try self.post(.{ .results = .{ .song = self.subject.?.number, .search = results.search, .songs = songs } });
            },
            .searched => |searched| try self.post(.{ .searched = .{ .song = self.subject.?.number, .search = searched.search, .incomplete = searched.incomplete } }),
            .cover => |path| {
                self.subject.?.cover = path;
                if (path != null) try self.introduce();
            },
        }
    }

    fn resultOf(self: *const Windows, arena: Allocator, found: worker.Found) !link.Result {
        const lines = try arena.alloc(std.meta.Elem(@FieldType(link.Result, "lines")), found.lines.len);
        for (lines, found.lines) |*line, from| line.* = .{ .start = from.start, .text = from.text };
        return .{
            .song = found.song,
            .title = found.title,
            .artist = found.artist,
            .album = found.album,
            .duration = found.duration,
            .timing = if (found.words) .word else .line,
            .lines = lines,
            .in_use = sameSong(self.in_use, found.song),
        };
    }

    /// What the search window is for, if that still is the song of `number`.
    fn subjectOf(self: *const Windows, number: u32) ?Subject {
        if (self.subject) |subject| if (subject.number == number) return subject;
        std.log.warn("a request for a song that the window is not for is dropped", .{});
        return null;
    }

    /// The track that a decision about the song of `number` is for.
    fn trackOf(self: *const Windows, number: u32) ?types.Track {
        const subject = self.subjectOf(number) orelse return null;
        if (subject.kept) |kept| return kept.value;
        std.log.warn("a choice without a song is refused", .{});
        return null;
    }

    fn payloadOf(self: *const Windows, song: types.SongId) ?types.Payload {
        for (self.found.items) |answer| {
            for (answer.results.songs) |found| if (sameSong(found.song, song)) return found.payload;
        }
        return null;
    }

    /// Sends `message` if there is a window. One that cannot be written, such as a name
    /// that is not text, is left out: the panel goes on.
    fn post(self: *Windows, message: link.ToWindow) error{OutOfMemory}!void {
        self.server.send(message) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidMessage => std.log.warn("message to the window left out: {t}", .{message}),
        };
    }

    /// Forgets what belonged to the window. A file it chose is still taken.
    fn gone(self: *Windows) void {
        self.connected = false;
        self.searching = false;
        self.dropSubject();
        self.dropTold();
        if (self.in_use) |song| self.gpa.free(song.id);
        self.in_use = null;
    }

    fn dropTold(self: *Windows) void {
        if (self.told) |told| told.deinit(self.gpa);
        self.told = null;
    }

    fn dropDeferred(self: *Windows) void {
        if (self.deferred) |show| self.gpa.free(show.token);
        self.deferred = null;
    }

    /// Ends the search and the cover with the track they were for.
    fn dropSubject(self: *Windows) void {
        self.searcher.abandon();
        self.dropFound();
        if (self.subject) |*subject| subject.deinit(self.gpa);
        self.subject = null;
    }

    fn dropFound(self: *Windows) void {
        for (self.found.items) |*answer| answer.deinit(self.gpa);
        self.found.clearRetainingCapacity();
    }

    fn dropFile(self: *Windows) void {
        const file = self.file orelse return;
        file.kept.deinit(self.gpa);
        self.gpa.free(file.path);
        self.file = null;
    }
};

fn sameSong(a: ?types.SongId, b: ?types.SongId) bool {
    const left = a orelse return b == null;
    const right = b orelse return false;
    return left.provider == right.provider and std.mem.eql(u8, left.id, right.id);
}

test {
    _ = launching;
    _ = .{ @import("tests.zig"), @import("search_tests.zig") };
}
