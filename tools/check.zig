//! `zig build check`: the project rules that the compiler does not enforce.

const std = @import("std");
const modules = @import("modules.zig");
const Ast = std.zig.Ast;

const max_file_lines = 600;
const max_function_lines = 80;
const max_file_bytes = 1 << 20;

const Finding = struct { line: usize, message: []const u8 };

/// How the headers of each library in the module table begin.
const headers = [_]struct { library: []const u8, starts: []const []const u8 }{
    .{ .library = "expat", .starts = &.{"expat"} },
    .{ .library = "opencc", .starts = &.{"opencc/"} },
    .{ .library = "dbus-1", .starts = &.{"dbus/"} },
    .{ .library = "libcurl", .starts = &.{"curl/"} },
    .{ .library = "sqlite3", .starts = &.{"sqlite3"} },
    .{ .library = "pangocairo", .starts = &.{ "pango/", "cairo" } },
    .{ .library = "freetype2", .starts = &.{"freetype/"} },
    .{ .library = "fontconfig", .starts = &.{"fontconfig/"} },
    .{ .library = "wayland-client", .starts = &.{"wayland-"} },
};
/// `build.zig` generates these, for Wayland.
const protocol_header = "-client-protocol.h";

/// Where sizes and colours live: the files of a module, and the one that may name them.
const token_files = [_]struct { module: []const u8, file: []const u8 }{
    .{ .module = "paint/", .file = "paint/tokens.zig" },
    .{ .module = "settings/", .file = "settings/theme.zig" },
};
/// The strokes of the icons, numbers of a drawing and not of the layout.
const drawing_file = "paint/icons.zig";

pub fn main(init: std.process.Init) !void {
    const in_src = try checkFolder(init, "src", "");
    const in_settings = try checkFolder(init, "settings", "settings/");
    if (!in_src or !in_settings) std.process.exit(1);
}

/// Whether nothing was found in `folder`. `prefix` makes its files those of a module.
fn checkFolder(init: std.process.Init, folder: []const u8, prefix: []const u8) !bool {
    const arena = init.arena.allocator();
    var dir = try std.Io.Dir.cwd().openDir(init.io, folder, .{ .iterate = true });
    defer dir.close(init.io);
    var walker = try dir.walk(arena);
    var clean = true;
    while (try walker.next(init.io)) |entry| {
        if (entry.kind != .file or !(std.mem.endsWith(u8, entry.path, ".zig") or std.mem.endsWith(u8, entry.path, ".h"))) continue;
        const text = try dir.readFileAlloc(init.io, entry.path, arena, .limited(max_file_bytes));
        const path = try std.mem.concat(arena, u8, &.{ prefix, entry.path });
        for (try checkSource(arena, path, try arena.dupeSentinel(u8, text, 0))) |finding| {
            clean = false;
            std.debug.print("{s}/{s}:{d}: {s}\n", .{ folder, entry.path, finding.line, finding.message });
        }
    }
    return clean;
}

/// `path` is relative to `src/`, or begins with `settings/`.
fn checkSource(arena: std.mem.Allocator, path: []const u8, source: [:0]const u8) ![]const Finding {
    if (std.mem.endsWith(u8, path, ".h")) return checkHeader(arena, path, source);
    var tree = try Ast.parse(arena, source, .{});
    var checker: Checker = .{ .arena = arena, .path = path, .tree = &tree };
    const lines = std.mem.countScalar(u8, source, '\n');
    if (lines > max_file_lines) try checker.report(max_file_lines, "file has {d} lines, the limit is {d}", .{ lines, max_file_lines });
    try checker.functions();
    try checker.tokens();
    return checker.findings.items;
}

/// A module's `c.h` is where its libraries come in, so it may include no other's.
fn checkHeader(arena: std.mem.Allocator, path: []const u8, source: []const u8) ![]const Finding {
    var findings: std.ArrayList(Finding) = .empty;
    const libraries: []const []const u8 = if (modules.find(moduleName(path))) |module| module.libraries else &.{};
    var rows = std.mem.splitScalar(u8, source, '\n');
    var line: usize = 0;
    while (rows.next()) |row| {
        line += 1;
        const directive = std.mem.cutPrefix(u8, std.mem.trim(u8, row, " \t\r"), "#") orelse continue;
        const named = std.mem.cutPrefix(u8, std.mem.trimStart(u8, directive, " \t"), "include") orelse continue;
        const header = std.mem.trim(u8, named, " \t<>\"");
        if (!brought(libraries, header)) {
            const message = try std.fmt.allocPrint(arena, "module '{s}' may not include '{s}'", .{ moduleName(path), header });
            try findings.append(arena, .{ .line = line, .message = message });
        }
    }
    return findings.items;
}

fn brought(libraries: []const []const u8, header: []const u8) bool {
    for (libraries) |library| {
        if (std.mem.eql(u8, library, "wayland-client") and std.mem.endsWith(u8, header, protocol_header)) return true;
        for (headers) |known| {
            if (!std.mem.eql(u8, known.library, library)) continue;
            for (known.starts) |start| {
                if (std.mem.startsWith(u8, header, start)) return true;
            }
        }
    }
    return false;
}

const Checker = struct {
    arena: std.mem.Allocator,
    path: []const u8,
    tree: *Ast,
    findings: std.ArrayList(Finding) = .empty,

    fn report(self: *Checker, line: usize, comptime format: []const u8, args: anytype) !void {
        const message = try std.fmt.allocPrint(self.arena, format, args);
        try self.findings.append(self.arena, .{ .line = line, .message = message });
    }

    fn lineOf(self: *Checker, token: Ast.TokenIndex) usize {
        return self.tree.tokenLocation(0, token).line + 1;
    }

    fn functions(self: *Checker) !void {
        for (0..self.tree.nodes.len) |i| {
            const node: Ast.Node.Index = @fromBackingInt(@intCast(i));
            if (self.tree.nodeTag(node) != .fn_decl) continue;
            const first = self.lineOf(self.tree.firstToken(node));
            const length = self.lineOf(self.tree.lastToken(node)) - first + 1;
            if (length > max_function_lines) {
                try self.report(first, "function has {d} lines, the limit is {d}", .{ length, max_function_lines });
            }
        }
    }

    fn tokens(self: *Checker) !void {
        const tags = self.tree.tokens.items(.tag);
        const token_file = for (token_files) |known| {
            if (std.mem.startsWith(u8, self.path, known.module)) break known.file;
        } else self.path;
        const sizes_allowed = std.mem.eql(u8, self.path, token_file) or std.mem.eql(u8, self.path, drawing_file);
        for (tags, 0..) |tag, i| {
            const token: Ast.TokenIndex = @intCast(i);
            switch (tag) {
                .builtin => try self.builtin(tags, token),
                .keyword_catch => if (std.mem.startsWith(std.zig.Token.Tag, tags[i + 1 ..], &.{ .l_brace, .r_brace })) {
                    try self.report(self.lineOf(token), "error discarded by an empty catch", .{});
                },
                .number_literal => if (!sizes_allowed and !self.inTest(token)) try self.number(token, token_file),
                else => {},
            }
        }
    }

    fn builtin(self: *Checker, tags: []const std.zig.Token.Tag, token: Ast.TokenIndex) !void {
        const name = self.tree.tokenSlice(token);
        if (std.mem.eql(u8, name, "@cImport")) {
            return self.report(self.lineOf(token), "include C headers in the module's c.h, not with @cImport", .{});
        }
        if (!std.mem.eql(u8, name, "@import") or tags[token + 2] != .string_literal) return;
        const target = std.mem.trim(u8, self.tree.tokenSlice(token + 2), "\"");
        if (!try self.importAllowed(target)) {
            try self.report(self.lineOf(token), "module '{s}' may not import '{s}'", .{ moduleName(self.path), target });
        }
    }

    fn importAllowed(self: *Checker, target: []const u8) !bool {
        if (std.mem.eql(u8, target, "std") or std.mem.eql(u8, target, "builtin")) return true;
        const name = moduleName(self.path);
        const is_file = std.mem.endsWith(u8, target, ".zig");
        if (std.mem.eql(u8, name, "main")) return !is_file or (std.mem.eql(u8, self.path, "main.zig") and std.mem.eql(u8, target, "app.zig"));
        const module = modules.find(name) orelse return false;
        if (is_file) {
            if (module.single_file) return false;
            const directory = std.fs.path.dirnamePosix(self.path) orelse return false;
            const resolved = try std.fs.path.resolvePosix(self.arena, &.{ directory, target });
            return std.mem.eql(u8, moduleName(resolved), name);
        }
        if (std.mem.eql(u8, target, "c")) return module.libraries.len > 0;
        for (module.imports) |import| {
            if (std.mem.eql(u8, import, target)) return true;
        }
        return false;
    }

    /// 0, 1 and 2 are arithmetic. Anything else is a size, a ratio or a colour of `token_file`.
    fn number(self: *Checker, token: Ast.TokenIndex, token_file: []const u8) !void {
        const text = self.tree.tokenSlice(token);
        for ([_][]const u8{ "0", "1", "2", "0.0", "1.0", "2.0" }) |plain| {
            if (std.mem.eql(u8, text, plain)) return;
        }
        try self.report(self.lineOf(token), "'{s}' belongs in {s}", .{ text, token_file });
    }

    /// In a test, or in a file that has nothing else.
    fn inTest(self: *Checker, token: Ast.TokenIndex) bool {
        if (std.mem.startsWith(u8, std.fs.path.basename(self.path), "tests")) return true;
        for (self.tree.rootDecls()) |node| {
            if (self.tree.nodeTag(node) != .test_decl) continue;
            if (self.tree.firstToken(node) <= token and token <= self.tree.lastToken(node)) return true;
        }
        return false;
    }
};

fn moduleName(path: []const u8) []const u8 {
    // The one other file of `main`.
    if (std.mem.eql(u8, path, "app.zig")) return "main";
    const end = std.mem.findScalar(u8, path, '/') orelse return std.mem.cutSuffix(u8, path, ".zig") orelse path;
    return path[0..end];
}

fn expectFindings(path: []const u8, source: [:0]const u8, expected: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const findings = try checkSource(arena.allocator(), path, source);
    try std.testing.expectEqual(expected.len, findings.len);
    for (expected, findings) |text, finding| try std.testing.expectEqualStrings(text, finding.message);
}

fn repeat(comptime text: []const u8, comptime count: usize) [:0]const u8 {
    var result: [:0]const u8 = "";
    for (0..count) |_| result = result ++ text;
    return result;
}

test "a module imports only what its row lists" {
    try expectFindings("timeline.zig", "const a = @import(\"types\");", &.{});
    try expectFindings("timeline.zig", "const a = @import(\"bus\");", &.{"module 'timeline' may not import 'bus'"});
    try expectFindings("session.zig", "const a = @import(\"c\");", &.{"module 'session' may not import 'c'"});
    try expectFindings("stray.zig", "const a = @import(\"types\");", &.{"module 'stray' may not import 'types'"});
}

test "a file import stays inside its module" {
    try expectFindings("lyrics/match/title.zig", "const a = @import(\"../lrc.zig\");", &.{});
    try expectFindings("lyrics/lrc.zig", "const a = @import(\"../bus/bus.zig\");", &.{"module 'lyrics' may not import '../bus/bus.zig'"});
    try expectFindings("timeline.zig", "const a = @import(\"bus/bus.zig\");", &.{"module 'timeline' may not import 'bus/bus.zig'"});
    try expectFindings("main.zig", "const a = @import(\"app.zig\");", &.{});
    try expectFindings("app.zig", "const a = @import(\"bus\");", &.{});
    try expectFindings("main.zig", "const a = @import(\"bus/bus.zig\");", &.{"module 'main' may not import 'bus/bus.zig'"});
}

test "paint keeps its sizes in tokens.zig, and its drawings in icons.zig" {
    try expectFindings("paint/line.zig", "const pad = 12;", &.{"'12' belongs in paint/tokens.zig"});
    try expectFindings("paint/tokens.zig", "const pad = 12;", &.{});
    try expectFindings("paint/icons.zig", "const x = 12;", &.{});
    try expectFindings("settings/icons.zig", "const x = 12;", &.{"'12' belongs in settings/theme.zig"});
    try expectFindings("paint/line.zig", "const half = 1.0 / 2.0;\ntest {\n    _ = 12;\n}", &.{});
}

test "the settings program keeps its sizes in theme.zig and has nanoui for itself" {
    try expectFindings("settings/button.zig", "const pad = 12;", &.{"'12' belongs in settings/theme.zig"});
    try expectFindings("settings/button.zig", "const ink = .hex(0xffffff);", &.{"'0xffffff' belongs in settings/theme.zig"});
    try expectFindings("settings/theme.zig", "const pad = 12;", &.{});
    try expectFindings("settings/tests_window.zig", "const x = 12;", &.{});
    try expectFindings("settings/main.zig", "const a = @import(\"nanoui\");\nconst b = @import(\"text\");\nconst c = @import(\"theme.zig\");", &.{});
    try expectFindings("settings/main.zig", "const a = @import(\"control\");", &.{"module 'settings' may not import 'control'"});
    try expectFindings("settings/main.zig", "const a = @import(\"../src/bus/bus.zig\");", &.{"module 'settings' may not import '../src/bus/bus.zig'"});
    try expectFindings("scene/scene.zig", "const a = @import(\"nanoui\");", &.{"module 'scene' may not import 'nanoui'"});
}

test "discarded errors and @cImport are refused" {
    try expectFindings("bus/bus.zig", "fn f() void {\n    g() catch {};\n}", &.{"error discarded by an empty catch"});
    try expectFindings("bus/bus.zig", "const c = @cImport({});", &.{"include C headers in the module's c.h, not with @cImport"});
}

test "a c.h includes only what the module's libraries bring" {
    try expectFindings("paint/c.h", "#include <pango/pangocairo.h>\n", &.{});
    try expectFindings("paint/c.h", "// <sqlite3.h>\n#include <sqlite3.h>\n", &.{"module 'paint' may not include 'sqlite3.h'"});
    try expectFindings("overlay/c.h", "#include <wayland-client.h>\n#include \"blur-client-protocol.h\"\n", &.{});
    try expectFindings("lyrics/c.h", "  #  include <expat.h>\n#include <opencc/opencc.h>\n#include <curl/curl.h>", &.{"module 'lyrics' may not include 'curl/curl.h'"});
    try expectFindings("scene/c.h", "#include <cairo.h>\n", &.{"module 'scene' may not include 'cairo.h'"});
}

test "long functions and files are refused" {
    try expectFindings("text.zig", "fn f() void {\n" ++ comptime repeat("    g();\n", 79) ++ "}\n", &.{"function has 81 lines, the limit is 80"});
    try expectFindings("text.zig", comptime repeat("// line\n", 601), &.{"file has 601 lines, the limit is 600"});
}
