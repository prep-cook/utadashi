//! What the two programs say to each other, one JSON value per line, and the checks a
//! line passes before it is trusted. Both programs are built together, so a line that
//! is not exactly what this code would write is an error.

const std = @import("std");
const types = @import("types");
const preferences = @import("preferences");
const line_max = @import("stream.zig").line_max;

/// The windows of the settings program.
pub const Window = enum { settings, search };

/// Which window to open, or to bring to the front with `token`, which may be empty.
pub const Show = struct { window: Window, token: []const u8 };

/// KWin's range, as `store/kwin.zig` has it.
const blur_weakest = 1;
const blur_strongest = 15;

/// How many lines of a result are shown before it is chosen.
pub const preview_lines = 6;

/// From a window to the resident program.
pub const ToProgram = union(enum) {
    /// The first message of a connection, without which it is not heard.
    hello: Show,
    /// `commit` false shows the change without keeping it.
    change: struct { change: preferences.Change, commit: bool },
    /// The output's name, empty to let the compositor choose.
    output: []const u8,
    lock: bool,
    /// The panel goes back to its default place on the screen it is on.
    reset_position,
    autostart: bool,
    blur_strength: u8,
    /// One of the windows was closed while the other stays. A window that was closed says
    /// `hello` when it is shown again.
    closed: Window,
    // These are for `song`, the number that the last `song` message gave. One for another
    // song is dropped.
    /// The window counts `number` up, and the answers carry it.
    search: struct { song: u32, number: u32, title: []const u8, artist: []const u8 },
    /// `lyrics` is the `song` of a result.
    choose: struct { song: u32, lyrics: types.SongId },
    /// `path` is absolute.
    choose_file: struct { song: u32, path: []const u8 },
    no_lyrics: struct { song: u32 },

    fn valid(self: ToProgram) bool {
        return switch (self) {
            .change => |m| inRange(m.change),
            .blur_strength => |strength| strengthValid(strength),
            .choose_file => |file| pathValid(file.path),
            else => true,
        };
    }
};

pub const State = struct {
    /// The committed ones.
    settings: preferences.Settings,
    outputs: []const []const u8,
    /// The one in use, empty when there is none.
    output: []const u8,
    /// The logical width of the output the panel is on, or would be shown on. Null until the
    /// compositor has told it.
    output_width: ?u32,
    locked: bool,
    autostart: bool,
    /// Null when it is not available.
    blur_strength: ?u8,
    /// Whether the compositor blurs what is behind the panel.
    blurs: bool,

    /// The copy's strings live in `arena`.
    pub fn copy(self: State, arena: std.mem.Allocator) error{OutOfMemory}!State {
        const outputs = try arena.alloc([]const u8, self.outputs.len);
        for (outputs, self.outputs) |*name, output| name.* = try arena.dupe(u8, output);
        var result = self;
        result.outputs = outputs;
        result.output = try arena.dupe(u8, self.output);
        return result;
    }

    pub fn eql(self: State, other: State) bool {
        if (!std.mem.eql(u8, self.output, other.output) or self.outputs.len != other.outputs.len) return false;
        for (self.outputs, other.outputs) |left, right| if (!std.mem.eql(u8, left, right)) return false;
        // The rest holds no pointers.
        var rest = self;
        rest.output = other.output;
        rest.outputs = other.outputs;
        return std.meta.eql(rest, other);
    }
};

pub const Result = struct {
    song: types.SongId,
    title: []const u8,
    artist: []const u8,
    album: []const u8,
    duration: ?types.Ms,
    timing: enum { word, line },
    /// The first `preview_lines` of the lyrics, or fewer.
    lines: []const struct { start: types.Ms, text: []const u8 },
    in_use: bool,
};

/// From the resident program to a window.
pub const ToWindow = union(enum) {
    state: State,
    /// The track the search window is for, null when nothing plays. The same `number`
    /// again tells more about the same song. `cover` is an absolute path.
    song: struct { number: u32, track: ?types.Track, cover: ?[]const u8 },
    /// What one source found for the search of this number.
    results: struct { song: u32, search: u32, songs: []const Result },
    /// `incomplete`: a source could not be asked.
    searched: struct { song: u32, search: u32, incomplete: bool },
    show: Show,
    /// The song whose lyrics the track of the search window has now, null for none: sent
    /// when that changes. `Result.in_use` tells it as it was when the result was sent.
    in_use: ?types.SongId,
    /// The lyrics, the file or `no_lyrics` was saved for the song of that number.
    chosen: struct { song: u32 },
    /// It could not be saved.
    not_saved: struct { song: u32 },
    /// The file at `path` was not taken.
    file_refused: struct { song: u32, path: []const u8, reason: enum { unreadable, too_large, no_timed_lines } },
    /// Another settings program is connected and shows the window, so this one ends.
    busy,

    fn valid(self: ToWindow) bool {
        return switch (self) {
            .state => |state| state.settings.valid() and
                (state.blur_strength == null or strengthValid(state.blur_strength.?)),
            .song => |song| song.cover == null or pathValid(song.cover.?),
            .file_refused => |file| pathValid(file.path),
            .results => |results| for (results.songs) |result| {
                if (result.lines.len > preview_lines) break false;
            } else true,
            else => true,
        };
    }
};

fn inRange(change: preferences.Change) bool {
    var tried: preferences.Preferences = .init(.{});
    tried.preview(change) catch return false;
    return true;
}

fn strengthValid(strength: u8) bool {
    return strength >= blur_weakest and strength <= blur_strongest;
}

fn pathValid(path: []const u8) bool {
    return std.fs.path.isAbsolute(path) and std.mem.findScalar(u8, path, 0) == null;
}

/// Every string in `value` is UTF-8. JSON writes other bytes as an array of numbers,
/// which would be read back as they were.
fn textValid(value: anytype) bool {
    switch (@typeInfo(@TypeOf(value))) {
        .pointer => |pointer| {
            if (pointer.child == u8) return std.unicode.utf8ValidateSlice(value);
            for (value) |item| if (!textValid(item)) return false;
        },
        .optional => if (value) |inner| return textValid(inner),
        .@"struct" => |info| inline for (info.field_names) |name| {
            if (!textValid(@field(value, name))) return false;
        },
        .@"union" => switch (value) {
            inline else => |payload| return textValid(payload),
        },
        else => {},
    }
    return true;
}

pub const Error = error{ OutOfMemory, InvalidMessage };

/// The line for `message`, without its newline. The caller frees it.
pub fn encode(gpa: std.mem.Allocator, message: anytype) Error![]u8 {
    if (!textValid(message) or !message.valid()) return error.InvalidMessage;
    const line = try std.json.Stringify.valueAlloc(gpa, message, .{});
    if (line.len <= line_max) return line;
    gpa.free(line);
    return error.InvalidMessage;
}

/// Reads one line. The result owns its strings.
pub fn decode(comptime Message: type, gpa: std.mem.Allocator, line: []const u8) Error!std.json.Parsed(Message) {
    const parsed = std.json.parseFromSlice(Message, gpa, line, .{ .allocate = .alloc_always }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidMessage,
    };
    errdefer parsed.deinit();
    // The parser fills a missing field that has a default; writing the value again shows it.
    const again = try encode(parsed.arena.allocator(), parsed.value);
    if (!std.mem.eql(u8, again, line)) return error.InvalidMessage;
    return parsed;
}
