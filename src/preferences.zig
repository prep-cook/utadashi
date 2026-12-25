//! The settings a person chooses, one change to them, and what is shown while a change
//! is tried out. The output, the lock, autostart and KWin's blur live elsewhere.

const std = @import("std");
const types = @import("types");
const text = @import("text");

/// Which script Chinese lyrics are shown in. `as_is` leaves them as the provider has them.
pub const Script = enum { system, traditional, simplified, as_is };

/// The language of the panel, tray and menu.
pub const Language = enum {
    system,
    en,
    zh_tw,
    zh_cn,

    pub fn resolve(self: Language, system: text.Language) text.Language {
        return switch (self) {
            .system => system,
            .en => .en,
            .zh_tw => .zh_tw,
            .zh_cn => .zh_cn,
        };
    }
};

/// One online source, asked or not.
pub const Source = struct { provider: types.Provider, enabled: bool = true };

/// Every online source once, in the order they are asked.
pub const Sources = [4]Source;

/// `listed` with every source it does not name, switched on, right after the last of
/// those that come before it in the default order: how a file written before a source
/// existed is read. `OutOfRange`: one is there twice, or is not an online source.
pub fn completeSources(listed: []const Source) error{OutOfRange}!Sources {
    const defaults = (Settings{}).sources;
    var all: Sources = undefined;
    // With one too many in `listed`, those missing do not all fit.
    var list: std.ArrayList(Source) = .initBuffer(&all);
    list.appendSliceBounded(listed) catch return error.OutOfRange;
    for (defaults, 0..) |missing, i| {
        if (names(list.items, missing.provider)) continue;
        var place: usize = 0;
        for (list.items, 1..) |source, after| {
            if (names(defaults[0..i], source.provider)) place = after;
        }
        list.insertBounded(place, missing) catch return error.OutOfRange;
    }
    return all;
}

fn names(list: []const Source, provider: types.Provider) bool {
    for (list) |source| {
        if (source.provider == provider) return true;
    }
    return false;
}

/// A font family's name, held by value so that settings cross threads without owners.
pub const FontName = struct {
    bytes: [capacity]u8 = @splat(0),
    len: u8 = 0,

    const capacity = 128;

    /// `InvalidFont`: empty, too long, not UTF-8 or holding a NUL.
    pub fn from(name: []const u8) error{InvalidFont}!FontName {
        if (name.len == 0 or name.len > capacity) return error.InvalidFont;
        if (!std.unicode.utf8ValidateSlice(name) or std.mem.findScalar(u8, name, 0) != null) return error.InvalidFont;
        var result: FontName = .{ .len = @intCast(name.len) };
        @memcpy(result.bytes[0..name.len], name);
        return result;
    }

    pub fn slice(self: *const FontName) []const u8 {
        return self.bytes[0..self.len];
    }

    pub fn jsonStringify(self: *const FontName, writer: anytype) !void {
        try writer.write(self.slice());
    }

    pub fn jsonParse(gpa: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !FontName {
        const name = try std.json.innerParse([]const u8, gpa, source, options);
        return from(name) catch error.UnexpectedToken;
    }

    pub fn jsonParseFromValue(gpa: std.mem.Allocator, source: std.json.Value, options: std.json.ParseOptions) !FontName {
        const name = try std.json.innerParseFromValue([]const u8, gpa, source, options);
        return from(name) catch error.UnexpectedToken;
    }
};

pub const Settings = struct {
    font: FontName = FontName.from((types.Style{}).font) catch unreachable,
    size: f32 = (types.Style{}).size,
    /// Colours are 0xRRGGBB: the sung part, the part not sung yet and the card.
    accent: u24 = (types.Style{}).accent,
    text: u24 = (types.Style{}).text,
    background: u24 = (types.Style{}).background,
    material: types.Material = (types.Style{}).material,
    opacity: f32 = (types.Style{}).opacity,
    radius: f32 = (types.Style{}).radius,
    width: f32 = (types.Style{}).width,
    fixed_width: bool = (types.Style{}).fixed_width,
    /// Whether a translation is shown under the line.
    translation: bool = true,
    /// Whether the previous and the next line are shown around it.
    context: bool = false,
    script: Script = .system,
    sources: Sources = .{ .{ .provider = .netease }, .{ .provider = .kugou }, .{ .provider = .qqmusic }, .{ .provider = .lrclib } },
    language: Language = .system,
    /// How many milliseconds earlier the lyrics of every song are shown; later when negative.
    overall_shift: i32 = 0,

    /// The most `overall_shift` is either way, and what one press changes it by.
    pub const shift_limit = 5000;
    pub const shift_step = 100;

    /// What a lookup needs to know. A person who chose a Chinese interface reads that script,
    /// whatever the system's language.
    pub fn search(self: Settings) Search {
        const script: Script = if (self.script != .system) self.script else switch (self.language) {
            .zh_tw => .traditional,
            .zh_cn => .simplified,
            .system, .en => .system,
        };
        return .{ .sources = self.sources, .script = script };
    }

    /// How the panel is drawn. The font name is borrowed from `self`.
    pub fn style(self: *const Settings) types.Style {
        return .{
            .font = self.font.slice(),
            .size = self.size,
            .background = self.background,
            .text = self.text,
            .accent = self.accent,
            .opacity = self.opacity,
            .material = self.material,
            .radius = self.radius,
            .width = self.width,
            .fixed_width = self.fixed_width,
        };
    }

    /// Whether every number is in its range and every online source is there once.
    pub fn valid(self: Settings) bool {
        // Written so that a NaN fails too.
        if (!(self.size >= types.Style.size_min and self.size <= types.Style.size_max)) return false;
        if (!(self.opacity >= 0 and self.opacity <= 1)) return false;
        if (!(self.radius >= 0 and self.radius <= 1)) return false;
        if (!(self.width >= types.Style.width_min and self.width <= types.Style.width_max)) return false;
        if (self.overall_shift < -shift_limit or self.overall_shift > shift_limit) return false;
        var seen: std.EnumSet(types.Provider) = .empty;
        for (self.sources) |source| {
            if (source.provider == .local or seen.contains(source.provider)) return false;
            seen.insert(source.provider);
        }
        return true;
    }
};

/// The part of the settings that travels with each lookup.
pub const Search = struct {
    sources: Sources = (Settings{}).sources,
    script: Script = .system,
};

/// One changed field, named as in `Settings`.
pub const Change = union(enum) {
    font: FontName,
    size: f32,
    accent: u24,
    text: u24,
    background: u24,
    material: types.Material,
    opacity: f32,
    radius: f32,
    width: f32,
    fixed_width: bool,
    translation: bool,
    context: bool,
    script: Script,
    sources: Sources,
    language: Language,
    overall_shift: i32,

    fn apply(self: Change, settings: *Settings) void {
        switch (self) {
            inline else => |value, tag| @field(settings, @tagName(tag)) = value,
        }
    }
};

/// The committed settings, which are the only ones ever written, and the changes being
/// tried out on top of them.
pub const Preferences = struct {
    committed: Settings,
    /// The committed settings with the previews on top. Borrowed by what is drawn.
    shown: Settings,

    pub fn init(saved: Settings) Preferences {
        return .{ .committed = saved, .shown = saved };
    }

    /// Shows `change` without keeping it.
    pub fn preview(self: *Preferences, change: Change) error{OutOfRange}!void {
        try check(change);
        change.apply(&self.shown);
    }

    /// Keeps `change`, which ends the preview of its field.
    pub fn commit(self: *Preferences, change: Change) error{OutOfRange}!void {
        try check(change);
        change.apply(&self.committed);
        change.apply(&self.shown);
    }

    /// Ends every preview: the window closed in the middle of one.
    pub fn drop(self: *Preferences) void {
        self.shown = self.committed;
    }

    fn check(change: Change) error{OutOfRange}!void {
        var tried: Settings = .{};
        change.apply(&tried);
        if (!tried.valid()) return error.OutOfRange;
    }
};

const testing = std.testing;

test "a preview shows but is not committed, by a later commit of another field either" {
    var preferences: Preferences = .init(.{});
    try preferences.preview(.{ .accent = 0x123456 });
    try testing.expectEqual(0x123456, preferences.shown.accent);
    // The wheel commits the size while the colour is being tried out.
    try preferences.commit(.{ .size = 48 });
    try testing.expectEqual((Settings{}).accent, preferences.committed.accent);
    try testing.expectEqual(48, preferences.committed.size);
    try testing.expectEqual(0x123456, preferences.shown.accent);
    try testing.expectEqual(48, preferences.shown.size);
}

test "a commit replaces the preview of its field, and two commits keep both" {
    var preferences: Preferences = .init(.{});
    try preferences.preview(.{ .size = 60 });
    try preferences.commit(.{ .size = 50 });
    try testing.expectEqual(50, preferences.shown.size);
    try preferences.commit(.{ .opacity = 0.25 });
    try testing.expectEqual(50, preferences.committed.size);
    try testing.expectEqual(0.25, preferences.committed.opacity);
}

test "dropped previews show the committed values again" {
    var preferences: Preferences = .init(.{});
    try preferences.commit(.{ .size = 50 });
    try preferences.preview(.{ .size = 60 });
    try preferences.preview(.{ .translation = false });
    preferences.drop();
    try testing.expectEqualDeep(preferences.committed, preferences.shown);
    try testing.expectEqual(50, preferences.shown.size);
}

test "a change out of range is refused and nothing moves" {
    var preferences: Preferences = .init(.{});
    const twice: Sources = .{ .{ .provider = .netease }, .{ .provider = .netease }, .{ .provider = .qqmusic }, .{ .provider = .lrclib } };
    const local: Sources = .{ .{ .provider = .netease }, .{ .provider = .local }, .{ .provider = .qqmusic }, .{ .provider = .lrclib } };
    for ([_]Change{
        .{ .size = 15 },
        .{ .size = 97 },
        .{ .size = std.math.nan(f32) },
        .{ .opacity = 1.5 },
        .{ .opacity = -0.1 },
        .{ .radius = 1.01 },
        .{ .radius = -0.01 },
        .{ .radius = std.math.nan(f32) },
        .{ .width = 0.91 },
        .{ .width = 0.09 },
        .{ .width = std.math.nan(f32) },
        .{ .sources = twice },
        .{ .sources = local },
        .{ .overall_shift = 5001 },
        .{ .overall_shift = -5001 },
    }) |change| {
        try testing.expectError(error.OutOfRange, preferences.commit(change));
        try testing.expectError(error.OutOfRange, preferences.preview(change));
    }
    try testing.expectEqualDeep(Settings{}, preferences.shown);
}

test "a source that a list does not name goes after those before it, switched on" {
    const kugou: Source = .{ .provider = .kugou };
    const netease: Source = .{ .provider = .netease };
    const lrclib: Source = .{ .provider = .lrclib };
    const qqmusic: Source = .{ .provider = .qqmusic };
    const netease_off: Source = .{ .provider = .netease, .enabled = false };
    const cases = [_]struct { listed: []const Source, all: Sources }{
        .{ .listed = &.{ netease, kugou, lrclib }, .all = .{ netease, kugou, qqmusic, lrclib } },
        .{ .listed = &.{ lrclib, kugou, netease_off }, .all = .{ lrclib, kugou, netease_off, qqmusic } },
        .{ .listed = &.{ qqmusic, lrclib, netease, kugou }, .all = .{ qqmusic, lrclib, netease, kugou } },
        .{ .listed = &.{lrclib}, .all = .{ netease, kugou, qqmusic, lrclib } },
        .{ .listed = &.{}, .all = (Settings{}).sources },
    };
    for (cases) |case| try testing.expectEqual(case.all, try completeSources(case.listed));
    for ([_][]const Source{
        &.{ netease, netease, lrclib },
        &.{ netease, .{ .provider = .local }, lrclib },
        &.{ netease, kugou, qqmusic, lrclib, lrclib },
    }) |listed| try testing.expectError(error.OutOfRange, completeSources(listed));
}

test "the style is drawn from the settings, and the system's language stands in for none" {
    var settings: Settings = .{ .font = try .from("Noto Sans"), .size = 30, .accent = 1, .text = 2, .background = 3, .opacity = 0.5, .material = .clear, .radius = 0.25, .width = 0.5, .fixed_width = true };
    const style = settings.style();
    try testing.expectEqualStrings("Noto Sans", style.font);
    try testing.expectEqualDeep(types.Style{ .font = style.font, .size = 30, .accent = 1, .text = 2, .background = 3, .opacity = 0.5, .material = .clear, .radius = 0.25, .width = 0.5, .fixed_width = true }, style);
    try testing.expectEqual(.zh_tw, Language.system.resolve(.zh_tw));
    try testing.expectEqual(.zh_cn, Language.zh_cn.resolve(.zh_tw));
    try testing.expectError(error.InvalidFont, FontName.from(""));
    try testing.expectError(error.InvalidFont, FontName.from("a\x00b"));
    try testing.expectError(error.InvalidFont, FontName.from(&@as([129]u8, @splat('x'))));
}

test "a Chinese interface asks for its script, unless one is chosen" {
    const cases = [_]struct { Script, Language, Script }{
        .{ .system, .system, .system },
        .{ .system, .en, .system },
        .{ .system, .zh_tw, .traditional },
        .{ .system, .zh_cn, .simplified },
        .{ .as_is, .zh_tw, .as_is },
        .{ .simplified, .zh_tw, .simplified },
    };
    for (cases) |case| {
        const settings: Settings = .{ .script = case[0], .language = case[1] };
        try testing.expectEqual(case[2], settings.search().script);
    }
}
