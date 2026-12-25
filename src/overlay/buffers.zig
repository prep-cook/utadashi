//! Shared-memory buffers. The compositor reads one until it sends
//! `wl_buffer.release`, so only a released one may be drawn into again.

const std = @import("std");
const types = @import("types");
const c = @import("c");

const bytes_per_pixel = 4;

pub const Buffer = struct {
    proxy: *c.wl_buffer,
    memory: []align(std.heap.page_size_min) u8,
    size: types.Size,
    busy: bool = false,

    pub fn create(shm: *c.wl_shm, size: types.Size) !Buffer {
        const stride = size.width * bytes_per_pixel;
        const length = stride * size.height;
        const fd = try std.posix.memfd_create("utadashi", std.os.linux.MFD.CLOEXEC);
        defer _ = std.c.close(fd);
        if (std.c.ftruncate(fd, length) != 0) return error.SharedMemoryUnavailable;
        const memory = try std.posix.mmap(null, length, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        errdefer std.posix.munmap(memory);
        const pool = c.wl_shm_create_pool(shm, fd, @intCast(length)) orelse return error.OutOfMemory;
        defer c.wl_shm_pool_destroy(pool);
        const proxy = c.wl_shm_pool_create_buffer(pool, 0, @intCast(size.width), @intCast(size.height), @intCast(stride), c.WL_SHM_FORMAT_ARGB8888) orelse return error.OutOfMemory;
        return .{ .proxy = proxy, .memory = memory, .size = size };
    }

    pub fn destroy(self: *Buffer) void {
        c.wl_buffer_destroy(self.proxy);
        std.posix.munmap(self.memory);
    }

    pub fn canvas(self: *Buffer, scale: u32) types.Canvas {
        return .{
            .pixels = self.memory,
            .width = self.size.width,
            .height = self.size.height,
            .stride = self.size.width * bytes_per_pixel,
            .scale = @as(f64, @floatFromInt(scale)) / 120,
        };
    }
};

/// One on screen, one queued, one to draw into.
pub const Buffers = struct {
    slots: [3]?Buffer = @splat(null),

    /// A buffer the compositor is not reading. Call it only when one is `available`.
    /// The slots must not move afterwards: the release listener points into them.
    pub fn take(self: *Buffers, shm: *c.wl_shm, size: types.Size) !*Buffer {
        const slot = &self.slots[pick(&self.slots, size).?];
        if (slot.*) |*buffer| {
            if (std.meta.eql(buffer.size, size)) return buffer;
            buffer.destroy();
            slot.* = null;
        }
        slot.* = try .create(shm, size);
        _ = c.wl_buffer_add_listener(slot.*.?.proxy, &listener, &slot.*.?);
        return &slot.*.?;
    }

    pub fn available(self: *const Buffers) bool {
        for (self.slots) |slot| {
            if (slot == null or !slot.?.busy) return true;
        }
        return false;
    }

    /// Safe while the compositor still reads them: it keeps its own mapping.
    pub fn deinit(self: *Buffers) void {
        for (&self.slots) |*slot| {
            if (slot.*) |*buffer| buffer.destroy();
            slot.* = null;
        }
    }
};

/// Prefers a buffer that already fits, then an unused slot, then one to replace.
fn pick(slots: []const ?Buffer, size: types.Size) ?usize {
    var best: ?usize = null;
    for (slots, 0..) |slot, i| {
        const buffer = slot orelse {
            if (best == null or slots[best.?] != null) best = i;
            continue;
        };
        if (buffer.busy) continue;
        if (std.meta.eql(buffer.size, size)) return i;
        if (best == null) best = i;
    }
    return best;
}

const listener: c.struct_wl_buffer_listener = .{ .release = onRelease };

fn onRelease(data: ?*anyopaque, _: ?*c.wl_buffer) callconv(.c) void {
    const buffer: *Buffer = @ptrCast(@alignCast(data));
    buffer.busy = false;
}

fn fake(width: u32, busy: bool) Buffer {
    return .{ .proxy = undefined, .memory = &.{}, .size = .{ .width = width, .height = 10 }, .busy = busy };
}

test "a buffer is reused only after release" {
    const want: types.Size = .{ .width = 100, .height = 10 };
    try std.testing.expectEqual(2, pick(&.{ fake(100, true), null, fake(100, false) }, want));
    try std.testing.expectEqual(1, pick(&.{ fake(100, true), null, fake(100, true) }, want));
    try std.testing.expectEqual(null, pick(&.{ fake(100, true), fake(100, true), fake(100, true) }, want));
}

test "a buffer of another size is replaced last" {
    const want: types.Size = .{ .width = 100, .height = 10 };
    try std.testing.expectEqual(1, pick(&.{ fake(50, false), null, null }, want));
    try std.testing.expectEqual(1, pick(&.{ fake(100, true), fake(50, false), fake(100, true) }, want));
}
