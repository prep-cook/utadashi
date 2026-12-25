//! Starts the settings program so that it is nobody's child to wait for and has
//! nothing of ours but the environment.

const std = @import("std");
const linux = std.os.linux;

pub const Error = error{ OutOfMemory, NotStarted };

/// Runs the program at `path` with the one argument `window`. An empty `token` is none.
/// Returns once the program runs; `NotStarted` when it cannot, as when it is missing.
pub fn launch(gpa: std.mem.Allocator, path: []const u8, window: [:0]const u8, token: []const u8, environment: *const std.process.Environ.Map) Error!void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var given = try environment.clone(arena);
    // The descriptor it names is ours, and libwayland has used it up.
    _ = given.swapRemove("WAYLAND_SOCKET");
    // One we were started with is of no use any more.
    _ = given.swapRemove("XDG_ACTIVATION_TOKEN");
    if (token.len > 0) try given.put("XDG_ACTIVATION_TOKEN", token);
    const block = try given.createPosixBlock(arena, .{});
    const program = try arena.dupeSentinel(u8, path, 0);
    const arguments = [_:null]?[*:0]const u8{ program, window };

    // Closed by a successful exec; a failure writes to it first.
    var pipe: [2]linux.fd_t = undefined;
    if (linux.errno(linux.pipe2(&pipe, .{ .CLOEXEC = true })) != .SUCCESS) return error.NotStarted;
    defer _ = linux.close(pipe[0]);
    const forked = linux.fork();
    if (forked == 0) detach(pipe[1], program, &arguments, @ptrCast(block.slice.ptr));
    _ = linux.close(pipe[1]);
    if (linux.errno(forked) != .SUCCESS) return error.NotStarted;
    var status: i32 = 0;
    while (linux.errno(linux.waitpid(@intCast(forked), &status, 0)) == .INTR) {}
    var failed: [1]u8 = undefined;
    while (true) {
        const rc = linux.read(pipe[0], &failed, failed.len);
        if (linux.errno(rc) == .INTR) continue;
        return if (rc == 0) {} else error.NotStarted;
    }
}

/// The child's part. Other threads may have held any lock at the fork, so from here on
/// there are only system calls.
fn detach(failure: linux.fd_t, program: [*:0]const u8, arguments: [*:null]const ?[*:0]const u8, environment: [*:null]const ?[*:0]const u8) noreturn {
    _ = linux.setsid();
    const again = linux.fork();
    // Its parent gone, the program belongs to init, which waits for it.
    if (again == 0) {
        execute(program, arguments, environment);
    }
    if (again == 0 or linux.errno(again) != .SUCCESS) _ = linux.write(failure, "x", 1);
    linux.exit_group(0);
}

/// Returns only when it failed.
fn execute(program: [*:0]const u8, arguments: [*:null]const ?[*:0]const u8, environment: [*:null]const ?[*:0]const u8) void {
    // The signals that the poll loop takes by descriptor are blocked in every thread.
    const none = linux.sigemptyset();
    _ = linux.sigprocmask(linux.SIG.SETMASK, &none, null);
    const nowhere = linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
    if (linux.errno(nowhere) != .SUCCESS) return;
    for (0..3) |standard| _ = linux.dup2(@intCast(nowhere), @intCast(standard));
    if (linux.errno(linux.close_range(3, std.math.maxInt(linux.fd_t), .{ .UNSHARE = false, .CLOEXEC = true })) != .SUCCESS) return;
    _ = linux.execve(program, arguments, environment);
}

const testing = std.testing;

/// Waits for `name`, which the script moves into place when it is complete.
fn written(directory: std.Io.Dir, name: []const u8, buffer: []u8) ![]const u8 {
    for (0..500) |_| {
        return directory.readFile(testing.io, name, buffer) catch |err| switch (err) {
            error.FileNotFound => {
                try testing.io.sleep(.fromMilliseconds(10), .awake);
                continue;
            },
            else => return err,
        };
    }
    return error.NothingWritten;
}

test "the program runs with its argument and token, no child of ours and with nothing inherited" {
    const io = testing.io;
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{
        .sub_path = "program",
        .data =
        \\#!/bin/sh
        \\cd "${0%/*}"
        \\for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ -e go ] || sleep 0.1; done
        \\[ -e go ] || exit
        \\for fd in 0 1 2; do standard="$standard$(readlink /proc/$$/fd/$fd) "; done
        \\for fd in /proc/$$/fd/*; do [ "$(readlink "$fd")" = "$LEAKING" ] && leaked=leaked; done
        \\{
        \\  echo "$1 $XDG_ACTIVATION_TOKEN ${WAYLAND_SOCKET-none} $standard$leaked"
        \\  grep SigBlk /proc/self/status
        \\} > part
        \\mv part told
        \\
        ,
        .flags = .{ .permissions = .executable_file },
    });
    const directory = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(directory);
    const path = try std.fs.path.join(gpa, &.{ directory, "program" });
    defer gpa.free(path);
    var environment: std.process.Environ.Map = .init(gpa);
    defer environment.deinit();
    try environment.put("PATH", "/usr/bin:/bin");
    try environment.put("WAYLAND_SOCKET", "7");
    try environment.put("XDG_ACTIVATION_TOKEN", "ours");
    // Not close-on-exec, as a library may leave one.
    var leaking: [2]linux.fd_t = undefined;
    try testing.expectEqual(.SUCCESS, linux.errno(linux.pipe2(&leaking, .{})));
    defer for (leaking) |fd| {
        _ = linux.close(fd);
    };
    var name: [64]u8 = undefined;
    var target: [64]u8 = undefined;
    const link = try std.fmt.bufPrintSentinel(&name, "/proc/self/fd/{d}", .{leaking[0]}, 0);
    const length = linux.readlink(link, &target, target.len);
    try testing.expectEqual(.SUCCESS, linux.errno(length));
    try environment.put("LEAKING", target[0..length]);
    var blocked = linux.sigemptyset();
    linux.sigaddset(&blocked, .TERM);
    var before: linux.sigset_t = undefined;
    _ = linux.sigprocmask(linux.SIG.BLOCK, &blocked, &before);
    defer _ = linux.sigprocmask(linux.SIG.SETMASK, &before, null);

    try launch(gpa, path, "search", "token-1", &environment);
    // It waits for this, and `launch` has not waited for it.
    try tmp.dir.writeFile(io, .{ .sub_path = "go", .data = "" });
    var buffer: [1024]u8 = undefined;
    try testing.expectEqualStrings("search token-1 none /dev/null /dev/null /dev/null \nSigBlk:\t0000000000000000\n", try written(tmp.dir, "told", &buffer));
    var status: i32 = 0;
    try testing.expectEqual(.CHILD, linux.errno(linux.waitpid(-1, &status, linux.W.NOHANG)));

    try tmp.dir.deleteFile(io, "told");
    try launch(gpa, path, "settings", "", &environment);
    try testing.expect(std.mem.startsWith(u8, try written(tmp.dir, "told", &buffer), "settings  none "));
}

test "a program that is missing is told" {
    var environment: std.process.Environ.Map = .init(testing.allocator);
    defer environment.deinit();
    try testing.expectError(error.NotStarted, launch(testing.allocator, "/nonexistent/utadashi-settings", "settings", "", &environment));
}
