//! The SQLite connection and typed statements, so no caller counts binds and columns.

const std = @import("std");
const c = @import("c");

pub const Error = error{ DatabaseCorrupt, DatabaseUnwritable, DatabaseFailed, OutOfMemory, TooLong };

pub const Db = struct {
    handle: *c.sqlite3,
    /// The thread that may touch the database, which is the one that opened it.
    owner: std.Thread.Id,

    pub fn open(path: [:0]const u8) Error!Db {
        var handle: ?*c.sqlite3 = null;
        const flags = c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_CREATE;
        const code = c.sqlite3_open_v2(path, &handle, flags, null);
        // SQLite hands out a handle even when the open fails, and it must be closed.
        errdefer _ = c.sqlite3_close(handle);
        try check(code);
        return .{ .handle = handle.?, .owner = std.Thread.getCurrentId() };
    }

    pub fn close(self: Db) void {
        std.debug.assert(std.Thread.getCurrentId() == self.owner);
        // Every statement is finalized where it was prepared, so this cannot be busy.
        std.debug.assert(c.sqlite3_close(self.handle) == c.SQLITE_OK);
    }

    /// Runs one or more statements that take no values.
    pub fn exec(self: Db, sql: [:0]const u8) Error!void {
        std.debug.assert(std.Thread.getCurrentId() == self.owner);
        try check(c.sqlite3_exec(self.handle, sql, null, null, null));
    }

    /// Undoes an open transaction. It is for error paths, which already carry the failure.
    pub fn rollback(self: Db) void {
        // It fails only when SQLite has rolled back by itself.
        _ = c.sqlite3_exec(self.handle, "ROLLBACK", null, null, null);
    }

    /// Prepares `sql` and binds `args` to its parameters in order. Text is not
    /// copied, so it must outlive the statement.
    pub fn query(self: Db, sql: [:0]const u8, args: anytype) Error!Statement {
        std.debug.assert(std.Thread.getCurrentId() == self.owner);
        var handle: ?*c.sqlite3_stmt = null;
        try check(c.sqlite3_prepare_v2(self.handle, sql, -1, &handle, null));
        const statement: Statement = .{ .handle = handle.? };
        errdefer statement.deinit();
        inline for (args, 1..) |arg, index| try statement.bind(index, arg);
        return statement;
    }

    /// `query` for a statement whose rows nobody reads.
    pub fn run(self: Db, sql: [:0]const u8, args: anytype) Error!void {
        const statement = try self.query(sql, args);
        defer statement.deinit();
        while (try statement.next()) {}
    }
};

pub const Statement = struct {
    handle: *c.sqlite3_stmt,

    pub fn deinit(self: Statement) void {
        // The result repeats the error that `next` already returned.
        _ = c.sqlite3_finalize(self.handle);
    }

    /// True when there is a row to read.
    pub fn next(self: Statement) Error!bool {
        const code = c.sqlite3_step(self.handle);
        try check(code);
        return code == c.SQLITE_ROW;
    }

    /// Text stays valid until the next call of `next`. An enum is stored by name.
    pub fn get(self: Statement, comptime T: type, column: c_int) Error!T {
        switch (@typeInfo(T)) {
            .optional => |optional| {
                if (c.sqlite3_column_type(self.handle, column) == c.SQLITE_NULL) return null;
                return try self.get(optional.child, column);
            },
            .bool => return c.sqlite3_column_int(self.handle, column) != 0,
            .int => return @intCast(c.sqlite3_column_int64(self.handle, column)),
            .float => return @floatCast(c.sqlite3_column_double(self.handle, column)),
            .@"enum" => return std.meta.stringToEnum(T, try self.get([]const u8, column)) orelse
                error.DatabaseCorrupt,
            else => {
                comptime std.debug.assert(T == []const u8);
                const text = c.sqlite3_column_text(self.handle, column) orelse return error.OutOfMemory;
                return text[0..@intCast(c.sqlite3_column_bytes(self.handle, column))];
            },
        }
    }

    fn bind(self: Statement, index: c_int, value: anytype) Error!void {
        switch (@typeInfo(@TypeOf(value))) {
            .null => try check(c.sqlite3_bind_null(self.handle, index)),
            .optional => if (value) |present| {
                try self.bind(index, present);
            } else {
                try check(c.sqlite3_bind_null(self.handle, index));
            },
            .bool => try check(c.sqlite3_bind_int(self.handle, index, @intFromBool(value))),
            .int, .comptime_int => try check(c.sqlite3_bind_int64(self.handle, index, @intCast(value))),
            .float, .comptime_float => try check(c.sqlite3_bind_double(self.handle, index, value)),
            .@"enum" => try self.bind(index, @as([]const u8, @tagName(value))),
            else => {
                const text: []const u8 = value;
                // The length keeps NUL bytes. A null destructor is SQLITE_STATIC.
                try check(c.sqlite3_bind_text64(self.handle, index, text.ptr, text.len, null, c.SQLITE_UTF8));
            },
        }
    }
};

fn check(code: c_int) Error!void {
    // The low byte is the primary result code.
    switch (code & 0xff) {
        c.SQLITE_OK, c.SQLITE_ROW, c.SQLITE_DONE => {},
        c.SQLITE_CORRUPT, c.SQLITE_NOTADB => return error.DatabaseCorrupt,
        c.SQLITE_CANTOPEN, c.SQLITE_READONLY, c.SQLITE_PERM, c.SQLITE_FULL => return error.DatabaseUnwritable,
        c.SQLITE_NOMEM => return error.OutOfMemory,
        c.SQLITE_TOOBIG => return error.TooLong,
        else => return error.DatabaseFailed,
    }
}
