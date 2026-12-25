//! HTTP for the lyric providers.

const std = @import("std");
const types = @import("types");
const linux = std.os.linux;
const c = @import("c");

pub const Request = struct {
    url: [:0]const u8,
    /// Sent as a form POST when set.
    body: ?[]const u8 = null,
    /// Whole lines such as "Referer: https://example.org".
    headers: []const [:0]const u8 = &.{},
    /// A shorter limit for the whole request than the client's. More than 0.
    timeout_ms: ?c_long = null,
    purpose: Purpose = .lyrics,

    /// A cover may be larger, and a player may name one on a plain HTTP server.
    pub const Purpose = enum { lyrics, cover };
};

/// How a provider reaches the network. Tests answer with recorded replies.
pub const Fetcher = struct {
    context: *anyopaque,
    /// Returns the body of a successful reply, which the caller owns.
    send: *const fn (context: *anyopaque, gpa: std.mem.Allocator, request: Request) anyerror![]u8,

    pub fn fetch(self: Fetcher, gpa: std.mem.Allocator, request: Request) ![]u8 {
        return self.send(self.context, gpa, request);
    }
};

/// Whether the caller has stopped wanting the answer. Asked while a transfer runs.
pub const Cancelled = struct {
    context: *const anyopaque,
    check: *const fn (context: *const anyopaque) bool,

    pub fn now(self: Cancelled) bool {
        return self.check(self.context);
    }
};

/// The limit for a reply as it arrives. Not CURLOPT_MAXFILESIZE: that one also
/// counts what comes out of decompression.
pub const max_transfer_bytes = 2 << 20;
/// The limit for a reply after decompression, so a compressed bomb is cut off while it streams.
pub const max_reply_bytes = 4 << 20;
/// Both limits for a cover.
pub const max_cover_bytes = 5 << 20;

/// Stands in when libcurl gives no handle, so that files and the cache still work.
var no_client: u8 = 0;

fn noNetwork(_: *anyopaque, _: std.mem.Allocator, _: Request) anyerror![]u8 {
    return error.CurlUnavailable;
}

/// `Fetcher` over one libcurl easy handle, which keeps connections between requests.
pub const Client = struct {
    handle: *c.CURL,
    cancelled: Cancelled,
    options: Options,
    /// The status of the last reply that was not 2xx.
    status: c_long = 0,
    /// The thread that may use the network, which is the one that made the client.
    owner: std.Thread.Id,

    pub const Options = struct {
        /// Only tests, which serve from 127.0.0.1 without TLS, change this.
        plain_http: enum { refused, request, redirects } = .refused,
        /// For the whole request. Tests shorten it.
        timeout_ms: c_long = 10_000,
    };

    pub const Error = error{
        /// No route to the service, including a name that does not resolve.
        Offline,
        Timeout,
        /// Status 404: the service answered and has no such thing.
        NotFound,
        /// Any other status that is not 2xx; `status` holds it.
        Refused,
        TooLarge,
        Cancelled,
        /// The URL or a redirect is not HTTPS, nor HTTP for a cover.
        NotHttps,
        TooManyRedirects,
        TransferFailed,
        OutOfMemory,
    };

    pub fn init(cancelled: Cancelled, options: Options) error{CurlUnavailable}!Client {
        const handle = c.curl_easy_init() orelse return error.CurlUnavailable;
        return .{ .handle = handle, .cancelled = cancelled, .options = options, .owner = std.Thread.getCurrentId() };
    }

    pub fn deinit(self: *Client) void {
        c.curl_easy_cleanup(self.handle);
        self.* = undefined;
    }

    pub fn fetcher(self: *Client) Fetcher {
        return .{ .context = self, .send = send };
    }

    /// The fetcher of what `init` returned. After an error every request fails.
    pub fn fetcherOf(made: *(error{CurlUnavailable}!Client)) Fetcher {
        return if (made.*) |*client| client.fetcher() else |_| .{ .context = &no_client, .send = noNetwork };
    }

    const Transfer = struct {
        gpa: std.mem.Allocator,
        cancelled: Cancelled,
        purpose: Request.Purpose,
        body: std.ArrayList(u8) = .empty,
        /// Why `receive` stopped the transfer.
        failure: ?error{ TooLarge, OutOfMemory } = null,
    };

    fn send(context: *anyopaque, gpa: std.mem.Allocator, request: Request) anyerror![]u8 {
        const self: *Client = @ptrCast(@alignCast(context));
        std.debug.assert(std.Thread.getCurrentId() == self.owner);

        var headers: ?*c.struct_curl_slist = null;
        defer c.curl_slist_free_all(headers);
        for (request.headers) |header| headers = c.curl_slist_append(headers, header) orelse return error.OutOfMemory;

        var transfer: Transfer = .{ .gpa = gpa, .cancelled = self.cancelled, .purpose = request.purpose };
        defer transfer.body.deinit(gpa);
        try self.prepare(request, headers, &transfer);

        const code = c.curl_easy_perform(self.handle);
        if (transfer.failure) |failure| return failure;
        switch (code) {
            c.CURLE_OK => {},
            c.CURLE_ABORTED_BY_CALLBACK => return error.Cancelled,
            c.CURLE_COULDNT_RESOLVE_PROXY, c.CURLE_COULDNT_RESOLVE_HOST, c.CURLE_COULDNT_CONNECT => return error.Offline,
            c.CURLE_OPERATION_TIMEDOUT => return error.Timeout,
            c.CURLE_UNSUPPORTED_PROTOCOL => return error.NotHttps,
            c.CURLE_TOO_MANY_REDIRECTS => return error.TooManyRedirects,
            else => {
                std.log.info("transfer failed: {s}", .{c.curl_easy_strerror(code)});
                return error.TransferFailed;
            },
        }

        var status: c_long = 0;
        if (c.curl_easy_getinfo(self.handle, c.CURLINFO_RESPONSE_CODE, &status) != c.CURLE_OK) return error.TransferFailed;
        if (status < 200 or status >= 300) {
            self.status = status;
            // The rest of the address names the song, so it stays out of the log.
            std.log.info("status {d} from {s}", .{ status, types.hostOf(request.url) });
            return if (status == 404) error.NotFound else error.Refused;
        }
        return transfer.body.toOwnedSlice(gpa);
    }

    /// Sets every option anew: a reset keeps the connections and drops the last request.
    /// Certificate and host checks are libcurl's defaults, and no cookie is kept
    /// because the cookie engine is never enabled.
    fn prepare(self: *Client, request: Request, headers: ?*c.struct_curl_slist, transfer: *Transfer) Error!void {
        c.curl_easy_reset(self.handle);
        const cover = request.purpose == .cover;
        const first: [*:0]const u8 = if (cover or self.options.plain_http != .refused) "http,https" else "https";
        const later: [*:0]const u8 = if (cover or self.options.plain_http == .redirects) "http,https" else "https";
        try self.set(c.CURLOPT_URL, request.url.ptr);
        try self.set(c.CURLOPT_PROTOCOLS_STR, first);
        try self.set(c.CURLOPT_REDIR_PROTOCOLS_STR, later);
        try self.set(c.CURLOPT_FOLLOWLOCATION, @as(c_long, 1));
        try self.set(c.CURLOPT_MAXREDIRS, @as(c_long, 3));
        try self.set(c.CURLOPT_CONNECTTIMEOUT_MS, @as(c_long, 5_000));
        const limit = self.options.timeout_ms;
        try self.set(c.CURLOPT_TIMEOUT_MS, @min(limit, request.timeout_ms orelse limit));
        // Signals are unsafe off the main thread.
        try self.set(c.CURLOPT_NOSIGNAL, @as(c_long, 1));
        // Empty asks for every encoding libcurl can decode.
        try self.set(c.CURLOPT_ACCEPT_ENCODING, "");
        // A request header of the same name replaces this.
        try self.set(c.CURLOPT_USERAGENT, "Mozilla/5.0");
        try self.set(c.CURLOPT_HTTPHEADER, headers);
        // A proxy from the environment must not take the tests' loopback requests.
        if (self.options.plain_http != .refused) try self.set(c.CURLOPT_NOPROXY, "127.0.0.1");
        if (request.body) |body| {
            try self.set(c.CURLOPT_POSTFIELDSIZE_LARGE, @as(c.curl_off_t, @intCast(body.len)));
            try self.set(c.CURLOPT_POSTFIELDS, body.ptr);
        }
        try self.set(c.CURLOPT_WRITEFUNCTION, &receive);
        try self.set(c.CURLOPT_WRITEDATA, transfer);
        // libcurl calls this about once a second even when nothing arrives.
        try self.set(c.CURLOPT_NOPROGRESS, @as(c_long, 0));
        try self.set(c.CURLOPT_XFERINFOFUNCTION, &progress);
        try self.set(c.CURLOPT_XFERINFODATA, transfer);
    }

    fn set(self: *Client, option: c.CURLoption, value: anytype) Error!void {
        const code = c.curl_easy_setopt(self.handle, option, value);
        if (code == c.CURLE_OUT_OF_MEMORY) return error.OutOfMemory;
        if (code != c.CURLE_OK) return error.TransferFailed;
    }

    /// Returning less than `count` aborts the transfer.
    fn receive(bytes: [*c]u8, size: usize, count: usize, data: ?*anyopaque) callconv(.c) usize {
        const transfer: *Transfer = @ptrCast(@alignCast(data.?));
        const length = size * count;
        const most: usize = if (transfer.purpose == .cover) max_cover_bytes else max_reply_bytes;
        if (length > most - transfer.body.items.len) {
            transfer.failure = error.TooLarge;
            return 0;
        }
        transfer.body.appendSlice(transfer.gpa, bytes[0..length]) catch {
            transfer.failure = error.OutOfMemory;
            return 0;
        };
        return length;
    }

    fn progress(data: ?*anyopaque, _: c.curl_off_t, arrived: c.curl_off_t, _: c.curl_off_t, _: c.curl_off_t) callconv(.c) c_int {
        const transfer: *Transfer = @ptrCast(@alignCast(data.?));
        const most: c.curl_off_t = if (transfer.purpose == .cover) max_cover_bytes else max_transfer_bytes;
        if (arrived > most) {
            transfer.failure = error.TooLarge;
            return 1;
        }
        return @intFromBool(transfer.cancelled.now());
    }
};

const testing = std.testing;
const allocator = testing.allocator;
const io = testing.io;

/// One connection's answer from the test server.
const Reply = struct {
    head: []const u8 = "HTTP/1.1 200 OK",
    /// Extra header lines, each ending in CRLF.
    headers: []const u8 = "",
    body: []const u8 = "",
    /// Sends half the body, sets the flag and waits for the client to hang up.
    stall: ?*std.atomic.Value(bool) = null,
};

/// Serves `replies` in order on 127.0.0.1, one connection each.
const Server = struct {
    listener: std.Io.net.Server,
    replies: []const Reply,
    thread: std.Thread,
    /// The requests received, one after another. Read after `deinit`.
    seen: [4096]u8 = undefined,
    seen_length: usize = 0,

    fn init(self: *Server, replies: []const Reply) !void {
        const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        self.* = .{ .listener = try address.listen(io, .{}), .replies = replies, .thread = undefined };
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
    }

    fn deinit(self: *Server) void {
        // Wakes an `accept` for a connection that never came.
        _ = linux.shutdown(self.listener.socket.handle, linux.SHUT.RDWR);
        self.thread.join();
        self.listener.deinit(io);
    }

    fn url(self: *const Server, buffer: []u8, scheme: []const u8) ![:0]u8 {
        return std.fmt.bufPrintSentinel(buffer, "{s}://127.0.0.1:{d}/", .{ scheme, self.listener.socket.address.getPort() }, 0);
    }

    fn serve(self: *Server) void {
        for (self.replies) |reply| {
            const rc = linux.accept4(self.listener.socket.handle, null, null, linux.SOCK.CLOEXEC);
            if (linux.errno(rc) != .SUCCESS) return;
            const fd: std.posix.fd_t = @intCast(rc);
            defer _ = linux.close(fd);
            self.answer(fd, reply);
        }
    }

    fn answer(self: *Server, fd: std.posix.fd_t, reply: Reply) void {
        const start = self.seen_length;
        // The head, and for a POST the short body that follows it.
        while (!complete(self.seen[start..self.seen_length])) {
            const count = std.posix.read(fd, self.seen[self.seen_length..]) catch return;
            if (count == 0) return;
            self.seen_length += count;
        }
        var head: [256]u8 = undefined;
        const text = std.fmt.bufPrint(&head, "{s}\r\n{s}Content-Length: {d}\r\nConnection: close\r\n\r\n", .{ reply.head, reply.headers, reply.body.len }) catch return;
        write(fd, text);
        if (reply.stall) |flag| {
            write(fd, reply.body[0 .. reply.body.len / 2]);
            flag.store(true, .release);
            var rest: [64]u8 = undefined;
            while ((std.posix.read(fd, &rest) catch 0) > 0) {}
        } else write(fd, reply.body);
    }

    fn complete(request: []const u8) bool {
        const end = std.mem.find(u8, request, "\r\n\r\n") orelse return false;
        return !std.mem.startsWith(u8, request, "POST") or request.len > end + 4;
    }

    /// The client may hang up early, which must not raise SIGPIPE.
    fn write(fd: std.posix.fd_t, bytes: []const u8) void {
        var sent: usize = 0;
        while (sent < bytes.len) {
            const rc = linux.sendto(fd, bytes[sent..].ptr, bytes.len - sent, linux.MSG.NOSIGNAL, null, 0);
            if (linux.errno(rc) != .SUCCESS) return;
            sent += rc;
        }
    }
};

fn flagged(context: *const anyopaque) bool {
    const flag: *const std.atomic.Value(bool) = @ptrCast(@alignCast(context));
    return flag.load(.acquire);
}

var never: std.atomic.Value(bool) = .init(false);

/// Sends one request per expected outcome to a server giving `replies`.
fn expectReplies(options: Client.Options, replies: []const Reply, expected: []const anyerror![]const u8) !void {
    return expectRepliesFor(.lyrics, options, replies, expected);
}

fn expectRepliesFor(purpose: Request.Purpose, options: Client.Options, replies: []const Reply, expected: []const anyerror![]const u8) !void {
    var server: Server = undefined;
    try server.init(replies);
    defer server.deinit();
    var client: Client = try .init(.{ .context = &never, .check = flagged }, options);
    defer client.deinit();
    var buffer: [64]u8 = undefined;
    const url = try server.url(&buffer, "http");
    for (expected) |outcome| {
        if (outcome) |body| {
            const got = try client.fetcher().fetch(allocator, .{ .url = url, .purpose = purpose });
            defer allocator.free(got);
            try testing.expectEqualStrings(body, got);
        } else |err| try testing.expectError(err, client.fetcher().fetch(allocator, .{ .url = url, .purpose = purpose }));
    }
}

const plain: Client.Options = .{ .plain_http = .request };
const followed: Client.Options = .{ .plain_http = .redirects };
const redirect: Reply = .{ .head = "HTTP/1.1 302 Found", .headers = "Location: /next\r\n" };

test "a POST carries its body and headers, and the reused handle then sends a plain GET" {
    var server: Server = undefined;
    try server.init(&.{ .{ .headers = "Set-Cookie: id=1\r\n", .body = "one" }, .{ .body = "two" } });
    var client: Client = try .init(.{ .context = &never, .check = flagged }, plain);
    defer client.deinit();
    var buffer: [64]u8 = undefined;
    const url = try server.url(&buffer, "http");
    {
        defer server.deinit();
        const first = try client.fetcher().fetch(allocator, .{ .url = url, .body = "q=song", .headers = &.{"Referer: https://example.org"} });
        defer allocator.free(first);
        const second = try client.fetcher().fetch(allocator, .{ .url = url });
        defer allocator.free(second);
        try testing.expectEqualStrings("one", first);
        try testing.expectEqualStrings("two", second);
    }
    const seen = server.seen[0..server.seen_length];
    const at = std.mem.find(u8, seen, "GET /").?;
    for ([_][]const u8{ "POST /", "q=song", "Referer: https://example.org", "User-Agent: Mozilla/5.0\r\n" }) |part| {
        try testing.expect(std.mem.find(u8, seen[0..at], part) != null);
    }
    for ([_][]const u8{ "Cookie:", "Referer:", "q=song" }) |part| {
        try testing.expectEqual(null, std.mem.find(u8, seen[at..], part));
    }
}

test "plain HTTP is refused unless a test asks for it" {
    try expectReplies(.{}, &.{.{}}, &.{error.NotHttps});
}

test "a redirect to plain HTTP is refused" {
    try expectReplies(plain, &.{ redirect, .{} }, &.{error.NotHttps});
}

test "three redirects are followed and a fourth is not" {
    try expectReplies(followed, &.{ redirect, redirect, redirect, .{ .body = "there" } }, &.{"there"});
    try expectReplies(followed, &.{ redirect, redirect, redirect, redirect, .{} }, &.{error.TooManyRedirects});
}

test "a status other than success is refused and kept" {
    var server: Server = undefined;
    try server.init(&.{ .{ .head = "HTTP/1.1 404 Not Found", .body = "gone" }, .{ .head = "HTTP/1.1 500 Oops" } });
    defer server.deinit();
    var client: Client = try .init(.{ .context = &never, .check = flagged }, plain);
    defer client.deinit();
    var buffer: [64]u8 = undefined;
    const url = try server.url(&buffer, "http");
    for ([_]c_long{ 404, 500 }, [_]anyerror{ error.NotFound, error.Refused }) |status, expected| {
        try testing.expectError(expected, client.fetcher().fetch(allocator, .{ .url = url }));
        try testing.expectEqual(status, client.status);
    }
}

test "the transfer limit is accepted whole, one byte more is refused" {
    const body = try allocator.alloc(u8, max_transfer_bytes + 1);
    defer allocator.free(body);
    @memset(body, 'a');
    try expectReplies(plain, &.{.{ .body = body[0..max_transfer_bytes] }}, &.{body[0..max_transfer_bytes]});
    try expectReplies(plain, &.{.{ .body = body }}, &.{error.TooLarge});
}

test "a cover may be larger and come over plain HTTP, but not from a file" {
    const body = try allocator.alloc(u8, max_cover_bytes + 1);
    defer allocator.free(body);
    @memset(body, 'a');
    try expectRepliesFor(.cover, .{}, &.{ redirect, .{ .body = body[0..max_cover_bytes] } }, &.{body[0..max_cover_bytes]});
    try expectRepliesFor(.cover, .{}, &.{.{ .body = body }}, &.{error.TooLarge});
    const to_file: Reply = .{ .head = "HTTP/1.1 302 Found", .headers = "Location: file:///etc/hostname\r\n" };
    try expectRepliesFor(.cover, .{}, &.{to_file}, &.{error.NotHttps});
}

test "a compressed reply is unpacked, and the limit counts what comes out" {
    const zeros = try allocator.alloc(u8, max_reply_bytes + 1);
    defer allocator.free(zeros);
    @memset(zeros, 0);
    for ([_]usize{ 100, max_reply_bytes, zeros.len }) |length| {
        var packed_bytes: std.Io.Writer.Allocating = try .initCapacity(allocator, 64);
        defer packed_bytes.deinit();
        var window: [std.compress.flate.max_window_len]u8 = undefined;
        var compress: std.compress.flate.Compress = try .init(&packed_bytes.writer, &window, .gzip, .default);
        try compress.writer.writeAll(zeros[0..length]);
        try compress.finish();
        const reply: Reply = .{ .headers = "Content-Encoding: gzip\r\n", .body = packed_bytes.written() };
        try testing.expect(reply.body.len < max_reply_bytes / 100);
        const expected: anyerror![]const u8 = if (length > max_reply_bytes) error.TooLarge else zeros[0..length];
        try expectReplies(plain, &.{reply}, &.{expected});
    }
}

test "a refused connection counts as offline" {
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{});
    const port = listener.socket.address.getPort();
    listener.deinit(io);
    var buffer: [64]u8 = undefined;
    const url = try std.fmt.bufPrintSentinel(&buffer, "http://127.0.0.1:{d}/", .{port}, 0);
    var client: Client = try .init(.{ .context = &never, .check = flagged }, plain);
    defer client.deinit();
    try testing.expectError(error.Offline, client.fetcher().fetch(allocator, .{ .url = url }));
}

test "a server that stalls runs into the time limit" {
    var stalled: std.atomic.Value(bool) = .init(false);
    var options = plain;
    options.timeout_ms = 200;
    try expectReplies(options, &.{.{ .body = "half", .stall = &stalled }}, &.{error.Timeout});
}

test "a request can shorten the time limit and not lengthen it" {
    for ([_][2]c_long{ .{ 60_000, 200 }, .{ 200, 60_000 } }) |limits| {
        var stalled: std.atomic.Value(bool) = .init(false);
        var server: Server = undefined;
        try server.init(&.{.{ .body = "half", .stall = &stalled }});
        defer server.deinit();
        var options = plain;
        options.timeout_ms = limits[0];
        var client: Client = try .init(.{ .context = &never, .check = flagged }, options);
        defer client.deinit();
        var buffer: [64]u8 = undefined;
        const url = try server.url(&buffer, "http");
        const before = std.Io.Clock.awake.now(io);
        try testing.expectError(error.Timeout, client.fetcher().fetch(allocator, .{ .url = url, .timeout_ms = limits[1] }));
        try testing.expect(before.durationTo(std.Io.Clock.awake.now(io)).toMilliseconds() < 30_000);
    }
}

test "cancelling aborts a transfer that is under way" {
    var cancelled: std.atomic.Value(bool) = .init(false);
    var server: Server = undefined;
    try server.init(&.{.{ .body = "half", .stall = &cancelled }});
    defer server.deinit();
    var client: Client = try .init(.{ .context = &cancelled, .check = flagged }, plain);
    defer client.deinit();
    var buffer: [64]u8 = undefined;
    const started = std.Io.Clock.awake.now(io);
    try testing.expectError(error.Cancelled, client.fetcher().fetch(allocator, .{ .url = try server.url(&buffer, "http") }));
    try testing.expect(started.durationTo(std.Io.Clock.awake.now(io)).toMilliseconds() < 2000);
}
