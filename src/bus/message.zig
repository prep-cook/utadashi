//! A received D-Bus message and a cursor over its arguments.

const std = @import("std");
const c = @import("c");

/// Borrowed from libdbus for the duration of a callback, as are all strings read from it.
pub const Message = struct {
    raw: *c.DBusMessage,

    pub fn isError(self: Message) bool {
        return c.dbus_message_get_type(self.raw) == c.DBUS_MESSAGE_TYPE_ERROR;
    }

    pub fn isSignal(self: Message, interface: [:0]const u8, member: [:0]const u8) bool {
        return c.dbus_message_is_signal(self.raw, interface.ptr, member.ptr) != 0;
    }

    pub fn isMethodCall(self: Message, interface: [:0]const u8, member: [:0]const u8) bool {
        return c.dbus_message_is_method_call(self.raw, interface.ptr, member.ptr) != 0;
    }

    /// Whether this is the error reply `name`.
    pub fn isNamedError(self: Message, name: [:0]const u8) bool {
        return c.dbus_message_is_error(self.raw, name.ptr) != 0;
    }

    /// Whether the arguments are of exactly these types, which callers are not trusted to send.
    pub fn hasSignature(self: Message, signature: [:0]const u8) bool {
        return c.dbus_message_has_signature(self.raw, signature.ptr) != 0;
    }

    /// The object a method call or a signal names.
    pub fn path(self: Message) ?[]const u8 {
        return if (c.dbus_message_get_path(self.raw)) |p| std.mem.span(p) else null;
    }

    /// The name of an error reply.
    pub fn errorName(self: Message) ?[]const u8 {
        return if (c.dbus_message_get_error_name(self.raw)) |n| std.mem.span(n) else null;
    }

    /// The unique name of the connection that sent it.
    pub fn sender(self: Message) ?[]const u8 {
        return if (c.dbus_message_get_sender(self.raw)) |s| std.mem.span(s) else null;
    }

    pub fn reader(self: Message) Reader {
        var result: Reader = .{ .iter = undefined };
        // False only means there are no arguments, which the iterator also reports.
        _ = c.dbus_message_iter_init(self.raw, &result.iter);
        return result;
    }
};

/// Reads arguments in order. Each read moves on, and returns null when the
/// argument is missing or has another type, since senders are not trusted.
pub const Reader = struct {
    iter: c.DBusMessageIter,

    fn kind(self: *Reader) c_int {
        return c.dbus_message_iter_get_arg_type(&self.iter);
    }

    pub fn done(self: *Reader) bool {
        return self.kind() == c.DBUS_TYPE_INVALID;
    }

    pub fn skip(self: *Reader) void {
        _ = c.dbus_message_iter_next(&self.iter);
    }

    fn basic(self: *Reader, comptime T: type) T {
        var value: T = undefined;
        c.dbus_message_iter_get_basic(&self.iter, @ptrCast(&value));
        return value;
    }

    /// A string or an object path.
    pub fn string(self: *Reader) ?[]const u8 {
        defer self.skip();
        return switch (self.kind()) {
            c.DBUS_TYPE_STRING, c.DBUS_TYPE_OBJECT_PATH => std.mem.span(self.basic([*:0]const u8)),
            else => null,
        };
    }

    /// Any integer type; null when the value does not fit.
    pub fn int(self: *Reader) ?i64 {
        defer self.skip();
        return switch (self.kind()) {
            c.DBUS_TYPE_INT16 => self.basic(i16),
            c.DBUS_TYPE_UINT16 => self.basic(u16),
            c.DBUS_TYPE_INT32 => self.basic(i32),
            c.DBUS_TYPE_UINT32 => self.basic(u32),
            c.DBUS_TYPE_INT64 => self.basic(i64),
            c.DBUS_TYPE_UINT64 => std.math.cast(i64, self.basic(u64)),
            else => null,
        };
    }

    pub fn boolean(self: *Reader) ?bool {
        defer self.skip();
        return if (self.kind() == c.DBUS_TYPE_BOOLEAN) self.basic(c.dbus_bool_t) != 0 else null;
    }

    pub fn float(self: *Reader) ?f64 {
        defer self.skip();
        return if (self.kind() == c.DBUS_TYPE_DOUBLE) self.basic(f64) else null;
    }

    /// Steps into an array, variant, struct or dictionary entry.
    pub fn enter(self: *Reader) ?Reader {
        defer self.skip();
        switch (self.kind()) {
            c.DBUS_TYPE_ARRAY, c.DBUS_TYPE_VARIANT, c.DBUS_TYPE_STRUCT, c.DBUS_TYPE_DICT_ENTRY => {},
            else => return null,
        }
        var inner: Reader = .{ .iter = undefined };
        c.dbus_message_iter_recurse(&self.iter, &inner.iter);
        return inner;
    }

    /// Writes the arguments that are left as one line, for tests and logs: strings in
    /// quotes, arrays in [], structs in (), dictionary entries in {} and variants as <>.
    pub fn dump(self: *Reader, out: *std.Io.Writer) std.Io.Writer.Error!void {
        var first = true;
        while (!self.done()) {
            if (!first) try out.writeAll(" ");
            first = false;
            const brackets: *const [2]u8 = switch (self.kind()) {
                c.DBUS_TYPE_ARRAY => "[]",
                c.DBUS_TYPE_STRUCT => "()",
                c.DBUS_TYPE_DICT_ENTRY => "{}",
                c.DBUS_TYPE_VARIANT => "<>",
                c.DBUS_TYPE_STRING, c.DBUS_TYPE_OBJECT_PATH => {
                    try out.print("\"{s}\"", .{self.string().?});
                    continue;
                },
                c.DBUS_TYPE_BOOLEAN => {
                    try out.print("{}", .{self.boolean().?});
                    continue;
                },
                else => {
                    if (self.int()) |number| try out.print("{d}", .{number}) else try out.writeAll("?");
                    continue;
                },
            };
            var inner = self.enter().?;
            try out.writeByte(brackets[0]);
            try inner.dump(out);
            try out.writeByte(brackets[1]);
        }
    }
};

/// A basic value, such as one that goes into a variant.
pub const Value = union(enum) {
    string: [:0]const u8,
    object_path: [:0]const u8,
    boolean: bool,
    int32: i32,
    uint32: u32,

    fn signature(self: Value) [:0]const u8 {
        return switch (self) {
            .string => "s",
            .object_path => "o",
            .boolean => "b",
            .int32 => "i",
            .uint32 => "u",
        };
    }
};

/// A message being built. Running out of memory is remembered and reported when it is posted.
pub const Draft = struct {
    /// Null when there was no memory for it.
    raw: ?*c.DBusMessage,
    failed: bool = false,

    /// Appends the arguments. The draft must not move while the writer is in use.
    pub fn writer(self: *Draft) Writer {
        var result: Writer = .{ .draft = self, .iter = undefined };
        if (self.raw) |raw| c.dbus_message_iter_init_append(raw, &result.iter) else self.failed = true;
        return result;
    }
};

pub const Container = enum { array, struct_, variant, entry };

/// Appends values to a `Draft` or to a container in it. After a failure it does
/// nothing. Strings must be UTF-8.
pub const Writer = struct {
    draft: *Draft,
    iter: c.DBusMessageIter,

    fn basic(self: *Writer, kind: c_int, value: *const anyopaque) void {
        if (self.draft.failed) return;
        if (c.dbus_message_iter_append_basic(&self.iter, kind, value) == 0) self.draft.failed = true;
    }

    pub fn string(self: *Writer, text: [:0]const u8) void {
        self.basic(c.DBUS_TYPE_STRING, @ptrCast(&text.ptr));
    }

    pub fn objectPath(self: *Writer, path: [:0]const u8) void {
        self.basic(c.DBUS_TYPE_OBJECT_PATH, @ptrCast(&path.ptr));
    }

    pub fn boolean(self: *Writer, value: bool) void {
        const wide: c.dbus_bool_t = @intFromBool(value);
        self.basic(c.DBUS_TYPE_BOOLEAN, &wide);
    }

    pub fn int32(self: *Writer, value: i32) void {
        self.basic(c.DBUS_TYPE_INT32, &value);
    }

    pub fn uint32(self: *Writer, value: u32) void {
        self.basic(c.DBUS_TYPE_UINT32, &value);
    }

    /// Starts a container, to be given to `close`. `signature` is that of an array's
    /// elements or of a variant's value, and null for a struct and a dictionary entry.
    pub fn open(self: *Writer, container: Container, signature: ?[:0]const u8) Writer {
        var inner: Writer = .{ .draft = self.draft, .iter = undefined };
        if (self.draft.failed) return inner;
        const kind = switch (container) {
            .array => c.DBUS_TYPE_ARRAY,
            .struct_ => c.DBUS_TYPE_STRUCT,
            .variant => c.DBUS_TYPE_VARIANT,
            .entry => c.DBUS_TYPE_DICT_ENTRY,
        };
        const elements: [*c]const u8 = if (signature) |s| s.ptr else null;
        if (c.dbus_message_iter_open_container(&self.iter, kind, elements, &inner.iter) == 0) self.draft.failed = true;
        return inner;
    }

    pub fn close(self: *Writer, inner: *Writer) void {
        if (self.draft.failed) return;
        if (c.dbus_message_iter_close_container(&self.iter, &inner.iter) == 0) self.draft.failed = true;
    }

    pub fn variant(self: *Writer, value: Value) void {
        var inner = self.open(.variant, value.signature());
        switch (value) {
            .string => |text| inner.string(text),
            .object_path => |path| inner.objectPath(path),
            .boolean => |flag| inner.boolean(flag),
            .int32 => |number| inner.int32(number),
            .uint32 => |number| inner.uint32(number),
        }
        self.close(&inner);
    }

    /// One entry of an `a{sv}`.
    pub fn property(self: *Writer, name: [:0]const u8, value: Value) void {
        var entry = self.open(.entry, null);
        entry.string(name);
        entry.variant(value);
        self.close(&entry);
    }
};
