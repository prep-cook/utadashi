const std = @import("std");
const linux = std.os.linux;
const testing = std.testing;
const types = @import("types");
const source = @import("source");
const storage = @import("store");
const Worker = @import("worker.zig").Worker;
const Result = @import("worker.zig").Result;
const Options = @import("worker.zig").Options;
const Lookup = @import("worker.zig").Lookup;

const gpa = testing.allocator;
const io = testing.io;
pub const deadline_ms = 5000;

/// Holds the worker inside a lookup while a test queues more requests.
var entered: std.Io.Event = .unset;
pub var release: std.Io.Event = .unset;

/// Stands in for the LRC parser: one line holding the whole file.
pub fn wholeFile(allocator: std.mem.Allocator, bytes: []const u8) anyerror!types.Lyrics {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    errdefer arena.deinit();
    const lines = try arena.allocator().alloc(types.Line, 1);
    lines[0] = .{ .start = 0, .end = 0, .text = try arena.allocator().dupe(u8, bytes) };
    return .{ .arena = arena.state, .lines = lines };
}

/// Finds nothing online.
fn nothing(_: *Lookup) anyerror!types.Answer {
    return .missing;
}

/// Where `download` fetches from, set by the test that uses it.
pub var server_url: [:0]const u8 = "";

fn download(lookup: *Lookup) anyerror!types.Answer {
    const body = try lookup.fetcher().fetch(lookup.arena, .{ .url = server_url });
    return .{ .lyrics = try wholeFile(lookup.gpa, body) };
}

fn worded(lookup: *Lookup) anyerror!?types.Lyrics {
    return try wholeFile(lookup.gpa, "words");
}

/// `worded`, once the test lets it.
fn wordedLater(lookup: *Lookup) anyerror!?types.Lyrics {
    entered.set(io);
    release.waitUncancelable(io);
    return if (lookup.cancelled.now()) error.Cancelled else worded(lookup);
}

fn gated(allocator: std.mem.Allocator, bytes: []const u8) anyerror!types.Lyrics {
    entered.set(io);
    release.waitUncancelable(io);
    return wholeFile(allocator, bytes);
}

pub const Directory = struct {
    tmp: std.testing.TmpDir,
    buffer: [std.Io.Dir.max_path_bytes]u8 = undefined,
    length: usize = 0,

    pub fn init() !Directory {
        var self: Directory = .{ .tmp = testing.tmpDir(.{}) };
        self.length = try self.tmp.dir.realPath(io, &self.buffer);
        return self;
    }

    /// `prefix` then this directory then `name`. The caller owns it.
    pub fn join(self: *const Directory, prefix: []const u8, name: []const u8) ![:0]u8 {
        return std.fmt.allocPrintSentinel(gpa, "{s}{s}/{s}", .{ prefix, self.buffer[0..self.length], name }, 0);
    }

    pub fn start(self: *const Directory, database: []const u8, parse: source.local.Parse) !*Worker {
        return self.startWith(database, parse, .{ .find = nothing });
    }

    pub fn startWith(self: *const Directory, database: []const u8, parse: source.local.Parse, options: Options) !*Worker {
        const path = try self.join("", database);
        defer gpa.free(path);
        return Worker.start(gpa, io, path, parse, options);
    }

    pub fn find(self: *const Directory, worker: *Worker, sequence: u64, name: []const u8) !void {
        const url = try self.join("file://", name);
        defer gpa.free(url);
        try worker.findLyrics(sequence, .{ .title = name, .url = url }, .{});
    }
};

fn readable(worker: *Worker, timeout_ms: i32) !bool {
    var fds = [_]std.posix.pollfd{.{ .fd = worker.fd(), .events = std.posix.POLL.IN, .revents = 0 }};
    return try std.posix.poll(&fds, timeout_ms) == 1;
}

pub fn await(worker: *Worker) !Result {
    if (!try readable(worker, deadline_ms)) return error.NoResultInTime;
    return worker.next().?;
}

pub fn expectLyrics(worker: *Worker, sequence: u64, text: []const u8) !void {
    var result = try await(worker);
    defer result.deinit(gpa);
    try testing.expectEqual(sequence, result.lyrics.sequence);
    try testing.expectEqualStrings(text, (try result.lyrics.found).lyrics.lines[0].text);
}

test "results arrive in order with their numbers, and draining clears the eventfd" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "first" });
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "b.lrc", .data = "second" });
    const worker = try directory.start("db", wholeFile);
    defer worker.stop();

    try testing.expect(!try readable(worker, 0));
    try directory.find(worker, 7, "a.flac");
    try testing.expect(try readable(worker, deadline_ms));
    try directory.find(worker, 8, "b.flac");
    // The second result is pushed behind the first.
    try expectLyrics(worker, 7, "first");
    try expectLyrics(worker, 8, "second");
    try testing.expect(!try readable(worker, 0));
    try testing.expectEqual(null, worker.next());
}

test "a FIFO is refused and the next song still loads" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    const fifo = try directory.join("", "a.lrc");
    defer gpa.free(fifo);
    try testing.expectEqual(.SUCCESS, linux.errno(linux.mknod(fifo, linux.S.IFIFO | 0o600, 0)));
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "b.lrc", .data = "second" });
    const worker = try directory.start("db", wholeFile);
    defer worker.stop();
    try directory.find(worker, 1, "a.flac");

    var result = await(worker) catch |err| {
        // A writer releases a worker stuck in open, so the test fails instead of hanging.
        const writer = linux.open(fifo, .{ .ACCMODE = .WRONLY, .NONBLOCK = true }, 0);
        _ = linux.close(@intCast(writer));
        return err;
    };
    defer result.deinit(gpa);
    try testing.expectEqual(1, result.lyrics.sequence);
    try testing.expectEqual(.missing, try result.lyrics.found);
    try directory.find(worker, 2, "b.flac");
    try expectLyrics(worker, 2, "second");
}

test "a placement is saved and loaded" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    const worker = try directory.start("db", wholeFile);
    defer worker.stop();
    var output = "DP-1".*;
    try worker.savePlacement(.{ .output = &output, .locked = true });
    // The worker keeps its own copy.
    @memset(&output, 'x');
    worker.loadPlacement();

    var result = try await(worker);
    defer result.deinit(gpa);
    const placement = (try result.placement).?;
    try testing.expectEqualStrings("DP-1", placement.output);
    try testing.expect(placement.locked);
}

/// Returns once the worker is held inside a lookup of `a.flac`.
pub fn startGated(directory: *const Directory, database: []const u8) !*Worker {
    entered.reset();
    release.reset();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "held" });
    const worker = try directory.start(database, gated);
    errdefer worker.stop();
    try directory.find(worker, 1, "a.flac");
    try entered.waitTimeout(io, .{ .duration = .{ .raw = .fromMilliseconds(deadline_ms), .clock = .awake } });
    return worker;
}

test "rapid saves keep only the newest" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    // A file where the database's directory should be, so every write reports itself.
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "blocked", .data = "" });
    const worker = try startGated(&directory, "blocked/db");
    defer worker.stop();
    // Runs before `stop`, which would otherwise wait for a held worker after a failure.
    defer release.set(io);
    for ([_][]const u8{ "one", "two", "three" }) |output| try worker.savePlacement(.{ .output = output });
    try testing.expectEqualStrings("three", worker.save.?.output);
    release.set(io);

    try expectLyrics(worker, 1, "held");
    var result = try await(worker);
    defer result.deinit(gpa);
    try testing.expectEqual(error.DatabaseUnwritable, result.save_failed);
    // Loading answers after any further save, so nothing else was written.
    worker.loadPlacement();
    var loaded = try await(worker);
    defer loaded.deinit(gpa);
    try testing.expectError(error.DatabaseUnwritable, loaded.placement);
}

pub fn releaseOnStop(worker: *Worker) void {
    while (true) {
        worker.mutex.lockUncancelable(io);
        const stopping = worker.stopping;
        worker.mutex.unlock(io);
        if (stopping) break;
        std.Thread.yield() catch |err| std.debug.panic("yield: {t}", .{err});
    }
    release.set(io);
}

test "the last save and the edits survive shutdown" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    const worker = try startGated(&directory, "db");
    const track: types.Track = .{ .title = "t" };
    try worker.savePlacement(.{ .output = "DP-2" });
    try worker.refuse(track, .{ .provider = .netease, .id = "1" });
    const helper = try std.Thread.spawn(.{}, releaseOnStop, .{worker});
    worker.stop();
    helper.join();

    const again = try directory.start("db", wholeFile);
    defer again.stop();
    again.loadPlacement();
    var result = try await(again);
    defer result.deinit(gpa);
    try testing.expectEqualStrings("DP-2", (try result.placement).?.output);

    const path = try directory.join("", "db");
    defer gpa.free(path);
    var store: storage.Store = try .open(io, path);
    defer store.close();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try testing.expectEqual(1, (try store.loadTrack(arena.allocator(), track)).refused.len);
}

test "only the newest queued lookup is answered" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "b.lrc", .data = "second" });
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "c.lrc", .data = "third" });
    const worker = try startGated(&directory, "db");
    defer worker.stop();
    defer release.set(io);
    try directory.find(worker, 2, "b.flac");
    try directory.find(worker, 3, "c.flac");
    release.set(io);
    try expectCancelled(worker, 1);
    try expectLyrics(worker, 3, "third");
}

fn expectCancelled(worker: *Worker, sequence: u64) !void {
    var result = try await(worker);
    defer result.deinit(gpa);
    try testing.expectEqual(sequence, result.lyrics.sequence);
    try testing.expectError(error.Cancelled, result.lyrics.found);
}

test "with no track followed the running lookup is abandoned" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    const worker = try startGated(&directory, "db");
    defer worker.stop();
    defer release.set(io);
    worker.abandon();
    release.set(io);
    try expectCancelled(worker, 1);
}

test "with no track followed the queued lookup is dropped" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "b.lrc", .data = "second" });
    const worker = try startGated(&directory, "db");
    defer worker.stop();
    defer release.set(io);
    try directory.find(worker, 2, "b.flac");
    worker.abandon();
    release.set(io);
    try expectCancelled(worker, 1);
    // A later lookup is answered next, so none was answered between them.
    try directory.find(worker, 3, "b.flac");
    try expectLyrics(worker, 3, "second");
}

/// A service that sends half a reply to each request and then stalls.
pub const Stalling = struct {
    listener: std.Io.net.Server,
    url: [64]u8 = undefined,

    pub fn init(self: *Stalling) !void {
        const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        self.* = .{ .listener = try address.listen(io, .{}) };
        server_url = try std.fmt.bufPrintSentinel(&self.url, "http://127.0.0.1:{d}/", .{self.listener.socket.address.getPort()}, 0);
    }

    /// Returns the connection once its transfer is under way. The caller closes it.
    pub fn accept(self: *Stalling) !std.posix.fd_t {
        var fds = [_]std.posix.pollfd{.{ .fd = self.listener.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
        if (try std.posix.poll(&fds, deadline_ms) != 1) return error.NoRequestInTime;
        const rc = linux.accept4(self.listener.socket.handle, null, null, linux.SOCK.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return error.AcceptFailed;
        const connection: std.posix.fd_t = @intCast(rc);
        var request: [1024]u8 = undefined;
        _ = try std.posix.read(connection, &request);
        const half = "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\nhalf";
        _ = linux.write(connection, half, half.len);
        return connection;
    }
};

/// Cancelling is noticed within about a second, far under the request's ten.
const abort_ms = 2000;

fn startStalled(directory: *const Directory, service: *Stalling) !*Worker {
    try service.init();
    errdefer service.listener.deinit(io);
    const options: Options = .{ .find = download, .network = .{ .plain_http = .request } };
    const worker = try directory.startWith("db", wholeFile, options);
    errdefer worker.stop();
    try worker.findLyrics(1, .{ .title = "stalled" }, .{});
    return worker;
}

test "a new lookup aborts the running transfer" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "b.lrc", .data = "local" });
    var service: Stalling = undefined;
    const worker = try startStalled(&directory, &service);
    defer service.listener.deinit(io);
    defer worker.stop();
    const connection = try service.accept();
    defer _ = linux.close(connection);
    try directory.find(worker, 2, "b.flac");

    try testing.expect(try readable(worker, abort_ms));
    var result = worker.next().?;
    defer result.deinit(gpa);
    try testing.expectEqual(1, result.lyrics.sequence);
    try testing.expectError(error.Cancelled, result.lyrics.found);
    // A local file answers without going online.
    try expectLyrics(worker, 2, "local");
}

test "stop aborts the running transfer and still writes the placement" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    var service: Stalling = undefined;
    const worker = try startStalled(&directory, &service);
    defer service.listener.deinit(io);
    const connection = service.accept() catch |err| {
        worker.stop();
        return err;
    };
    defer _ = linux.close(connection);
    worker.savePlacement(.{ .output = "DP-3" }) catch |err| {
        worker.stop();
        return err;
    };
    const started = std.Io.Clock.awake.now(io);
    worker.stop();
    try testing.expect(started.durationTo(std.Io.Clock.awake.now(io)).toMilliseconds() < abort_ms);

    const again = try directory.start("db", wholeFile);
    defer again.stop();
    again.loadPlacement();
    var result = try await(again);
    defer result.deinit(gpa);
    try testing.expectEqualStrings("DP-3", (try result.placement).?.output);
}

test "a song without a local file is looked up online" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    var service: Stalling = undefined;
    const worker = try startStalled(&directory, &service);
    defer service.listener.deinit(io);
    defer worker.stop();
    const connection = try service.accept();
    defer _ = linux.close(connection);
    // The rest of the 100 bytes promised.
    const rest: [96]u8 = @splat('.');
    try testing.expectEqual(rest.len, linux.write(connection, &rest, rest.len));
    try expectLyrics(worker, 1, "half" ++ rest);
}

/// The next answer's lyrics, which must be those of the file beside `a.flac`.
fn expectShift(worker: *Worker, adjustment: types.Ms) !void {
    var result = try await(worker);
    defer result.deinit(gpa);
    const found = (try result.lyrics.found).lyrics;
    try testing.expectEqual(.local, found.song.?.provider);
    try testing.expectEqual(adjustment, found.adjustment);
}

test "a shift and a refusal apply from the next lookup, and are written before stopping" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "a.lrc", .data = "first" });
    const url = try directory.join("file://", "a.flac");
    defer gpa.free(url);
    const track: types.Track = .{ .title = "a.flac", .url = url };
    const song: types.SongId = .{ .provider = .local, .id = "" };

    const worker = try directory.start("db", wholeFile);
    {
        errdefer worker.stop();
        try worker.findLyrics(1, track, .{});
        try expectShift(worker, 0);
        try worker.adjust(track, song, 200);
        try worker.findLyrics(2, track, .{});
        try expectShift(worker, 200);
        try worker.adjust(track, song, 300);
    }
    worker.stop();

    const again = try directory.start("db", wholeFile);
    defer again.stop();
    try again.findLyrics(1, track, .{});
    try expectShift(again, 300);
    try again.refuse(track, song);
    try again.findLyrics(2, track, .{});
    var result = try await(again);
    defer result.deinit(gpa);
    try testing.expectEqual(.missing, try result.lyrics.found);
}

test "what the second look finds follows under the number of its lookup" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    const worker = try directory.startWith("db", wholeFile, .{ .find = nothing, .better = worded });
    defer worker.stop();
    try worker.findLyrics(4, .{ .title = "a" }, .{});
    var first = try await(worker);
    defer first.deinit(gpa);
    try testing.expectEqual(.missing, try first.lyrics.found);
    var second = try await(worker);
    defer second.deinit(gpa);
    try testing.expectEqual(4, second.better.sequence);
    try testing.expectEqualStrings("words", second.better.found.lines[0].text);
}

test "the second look gives way to a choice, which a person waits for" {
    entered.reset();
    release.reset();
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    const worker = try directory.startWith("db", wholeFile, .{ .find = nothing, .better = wordedLater });
    defer worker.stop();
    defer release.set(io);
    try worker.findLyrics(1, .{ .title = "a" }, .{});
    var first = try await(worker);
    defer first.deinit(gpa);
    try entered.waitTimeout(io, .{ .duration = .{ .raw = .fromMilliseconds(deadline_ms), .clock = .awake } });
    try worker.markNoLyrics(5, .{ .title = "b" });
    release.set(io);
    var answer = try await(worker);
    defer answer.deinit(gpa);
    try testing.expectEqual(5, answer.decided.number);
    // The next song has its second look.
    try worker.findLyrics(2, .{ .title = "c" }, .{});
    var second = try await(worker);
    defer second.deinit(gpa);
    try testing.expectEqual(2, second.lyrics.sequence);
    var better = try await(worker);
    defer better.deinit(gpa);
    try testing.expectEqual(2, better.better.sequence);
}

test "an edit that cannot be written is reported" {
    var directory: Directory = try .init();
    defer directory.tmp.cleanup();
    try directory.tmp.dir.writeFile(io, .{ .sub_path = "blocked", .data = "" });
    const worker = try directory.start("blocked/db", wholeFile);
    defer worker.stop();
    try worker.refuse(.{ .title = "a" }, .{ .provider = .netease, .id = "1" });
    var result = try await(worker);
    defer result.deinit(gpa);
    try testing.expectEqual(error.DatabaseUnwritable, result.save_failed);
}
