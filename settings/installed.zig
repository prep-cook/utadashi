//! The fonts of this computer: the families that can show lyrics, and the faces for English.

const std = @import("std");
const ui = @import("nanoui").ui;
const c = @import("c");
const theme = @import("theme.zig");
const FontName = @import("preferences").FontName;

/// The families with every letter of `text`, by name, each once. The caller frees them with
/// `arena`. None when fontconfig has no memory.
pub fn families(arena: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    const letters = c.FcCharSetCreate() orelse return error.OutOfMemory;
    defer c.FcCharSetDestroy(letters);
    var points = (try std.unicode.Utf8View.init(text)).iterator();
    while (points.nextCodepoint()) |point| _ = c.FcCharSetAddChar(letters, point);
    const pattern = c.FcPatternCreate() orelse return error.OutOfMemory;
    defer c.FcPatternDestroy(pattern);
    _ = c.FcPatternAddCharSet(pattern, c.FC_CHARSET, letters);
    const wanted = c.FcObjectSetBuild(c.FC_FAMILY, @as(?[*:0]const u8, null)) orelse return error.OutOfMemory;
    defer c.FcObjectSetDestroy(wanted);
    const fonts = c.FcFontList(null, pattern, wanted) orelse return error.OutOfMemory;
    defer c.FcFontSetDestroy(fonts);

    var names: std.ArrayList([]const u8) = .empty;
    for (0..@intCast(fonts.*.nfont)) |i| {
        var name: [*c]c.FcChar8 = undefined;
        // The first is the English one, where a font has more.
        if (c.FcPatternGetString(fonts.*.fonts[i], c.FC_FAMILY, 0, &name) != c.FcResultMatch) continue;
        // One that cannot be a setting cannot be chosen.
        const family = FontName.from(std.mem.span(@as([*:0]const u8, @ptrCast(name)))) catch continue;
        try names.append(arena, try arena.dupe(u8, family.slice()));
    }
    std.mem.sort([]const u8, names.items, {}, before);
    var count: usize = 0;
    for (names.items) |name| {
        if (count > 0 and std.mem.eql(u8, names.items[count - 1], name)) continue;
        names.items[count] = name;
        count += 1;
    }
    return names.items[0..count];
}

/// Gives nanoui the faces of `theme.latin` by their files. The index of fonts that nanoui
/// keeps from its first start on leaves out their widths, so that it would take a condensed one.
/// TODO: remove this once a nanoui that keeps the widths is in vendor/.
pub fn registerLatin(gpa: std.mem.Allocator, io: std.Io) !void {
    for (theme.weights) |weight| {
        const pattern = c.FcPatternCreate() orelse return error.OutOfMemory;
        defer c.FcPatternDestroy(pattern);
        _ = c.FcPatternAddString(pattern, c.FC_FAMILY, theme.latin_family);
        _ = c.FcPatternAddInteger(pattern, c.FC_WEIGHT, c.FcWeightFromOpenType(weight));
        _ = c.FcPatternAddInteger(pattern, c.FC_WIDTH, c.FC_WIDTH_NORMAL);
        _ = c.FcPatternAddInteger(pattern, c.FC_SLANT, c.FC_SLANT_ROMAN);
        _ = c.FcConfigSubstitute(null, pattern, c.FcMatchPattern);
        c.FcDefaultSubstitute(pattern);
        var result: c.FcResult = undefined;
        const font = c.FcFontMatch(null, pattern, &result) orelse return error.OutOfMemory;
        defer c.FcPatternDestroy(font);
        var name: [*c]c.FcChar8 = undefined;
        if (c.FcPatternGetString(font, c.FC_FAMILY, 0, &name) != c.FcResultMatch) return;
        // Without that family it answers with another one.
        if (!std.mem.eql(u8, std.mem.span(@as([*:0]const u8, @ptrCast(name))), theme.latin_family)) return;
        if (c.FcPatternGetString(font, c.FC_FILE, 0, &name) != c.FcResultMatch) return;
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, std.mem.span(@as([*:0]const u8, @ptrCast(name))), gpa, .limited(theme.font_bytes));
        defer gpa.free(bytes);
        try ui.registerFontFace(gpa, .{ .family = theme.latin, .bytes = bytes, .weight = .{ weight, weight } });
    }
}

fn before(_: void, a: []const u8, b: []const u8) bool {
    return switch (std.ascii.orderIgnoreCase(a, b)) {
        .lt => true,
        .gt => false,
        .eq => std.mem.lessThan(u8, a, b),
    };
}

test "the families are in order, each once, and only those with the letters" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const latin = try families(arena, "a");
    for (latin[0..latin.len -| 1], 1..) |name, i| try std.testing.expect(before({}, name, latin[i]));
    // No font has a letter of the last private plane's end.
    try std.testing.expectEqual(0, (try families(arena, "\u{10FFFD}")).len);
}
