const std = @import("std");
const modules = @import("tools/modules.zig");

/// Wayland protocols the overlay speaks, as `wayland-scanner` input.
const protocols = [_]struct { name: []const u8, path: []const u8, in_tree: bool = false }{
    .{ .name = "xdg-shell", .path = "stable/xdg-shell/xdg-shell.xml" },
    .{ .name = "viewporter", .path = "stable/viewporter/viewporter.xml" },
    .{ .name = "fractional-scale-v1", .path = "staging/fractional-scale/fractional-scale-v1.xml" },
    // cursor-shape refers to the tablet tool, so its interface has to be there to link.
    .{ .name = "tablet-v2", .path = "stable/tablet/tablet-v2.xml" },
    .{ .name = "cursor-shape-v1", .path = "staging/cursor-shape/cursor-shape-v1.xml" },
    .{ .name = "ext-background-effect-v1", .path = "staging/ext-background-effect/ext-background-effect-v1.xml" },
    .{ .name = "xdg-activation-v1", .path = "staging/xdg-activation/xdg-activation-v1.xml" },
    .{ .name = "xdg-output-unstable-v1", .path = "unstable/xdg-output/xdg-output-unstable-v1.xml" },
    // From plasma-wayland-protocols, which only KDE systems install.
    .{ .name = "blur", .path = "protocols/blur.xml", .in_tree = true },
    .{ .name = "wlr-layer-shell-unstable-v1", .path = "protocols/wlr-layer-shell-unstable-v1.xml", .in_tree = true },
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const main = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    // build.zig.zon is the one place the version is written.
    const options = b.addOptions();
    options.addOption([]const u8, "version", @import("build.zig.zon").version);
    main.addOptions("build_options", options);
    const test_step = b.step("test", "Run the unit tests");

    var built: [modules.all.len]*std.Build.Module = undefined;
    for (modules.all, 0..) |row, i| {
        built[i] = createModule(b, row, target, optimize);
        main.addImport(row.name, built[i]);
        const tests = b.addTest(.{ .name = row.name, .root_module = built[i] });
        const run_tests = b.addRunArtifact(tests);
        if (std.mem.eql(u8, row.name, "paint")) {
            // Where fontconfig looks for its `fonts.conf` first.
            run_tests.setCwd(b.path("."));
            run_tests.setEnvironmentVariable("FONTCONFIG_PATH", "tests/data");
        }
        test_step.dependOn(&run_tests.step);
    }
    for (modules.all, 0..) |row, i| {
        for (row.imports) |import| built[i].addImport(import, built[indexOf(import)]);
    }

    addPlayerTests(b, &built, test_step, target, optimize);
    addSettings(b, &built, test_step, target, optimize);

    const exe = b.addExecutable(.{ .name = "utadashi", .root_module = main });
    b.installArtifact(exe);
    // The program finds them from its own place, so a build in zig-out has its icons.
    b.installDirectory(.{ .source_dir = b.path("assets/icons"), .install_dir = .prefix, .install_subdir = "share/icons" });
    b.installDirectory(.{ .source_dir = b.path("assets/applications"), .install_dir = .prefix, .install_subdir = "share/applications" });
    b.installDirectory(.{ .source_dir = b.path("assets/metainfo"), .install_dir = .prefix, .install_subdir = "share/metainfo" });
    installLicences(b);
    // No test reaches `main.zig`: compiling the program is what checks it.
    test_step.dependOn(&exe.step);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run utadashi").dependOn(&run.step);

    const checker = b.createModule(.{
        .root_source_file = b.path("tools/check.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
    });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "check", .root_module = checker })).step);
    const check = b.addRunArtifact(b.addExecutable(.{ .name = "check", .root_module = checker }));
    check.setCwd(b.path("."));
    check.has_side_effects = true;
    b.step("check", "Check module boundaries, sizes and design tokens").dependOn(&check.step);
}

/// The licences of the two programs and of what is compiled into them.
fn installLicences(b: *std.Build) void {
    const directory = "share/licenses/utadashi";
    b.installFile("LICENSE", directory ++ "/LICENSE");
    b.installFile("vendor/nanoui/LICENSE", directory ++ "/nanoui/LICENSE");
    b.installFile("vendor/nanoui/THIRD_PARTY_NOTICES.md", directory ++ "/nanoui/THIRD_PARTY_NOTICES.md");
    // The notices link to their texts by these relative paths.
    for ([_]struct { from: []const u8, to: []const u8 }{
        .{ .from = "LICENSES", .to = directory },
        .{ .from = "packaging/licenses", .to = directory },
        .{ .from = "vendor/nanoui/third_party/licenses", .to = directory ++ "/nanoui/third_party/licenses" },
    }) |texts| {
        b.installDirectory(.{ .source_dir = b.path(texts.from), .install_dir = .prefix, .install_subdir = texts.to });
    }
}

/// The program of the settings and search windows. Only this one has nanoui in it.
fn addSettings(
    b: *std.Build,
    built: []const *std.Build.Module,
    test_step: *std.Build.Step,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) void {
    // Its own build file would fetch an HTTP library, which nothing here calls.
    const nanoui = b.createModule(.{
        .root_source_file = b.path("vendor/nanoui/src/nanoui.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const options = b.addOptions();
    options.addOption(bool, "portable", false);
    options.addOption(bool, "in_rt", false);
    options.addOption(bool, "tester_shares_caches", true);
    options.addOption([]const u8, "version", "0.16.2");
    nanoui.addOptions("build_options", options);

    const settings = b.createModule(.{
        .root_source_file = b.path("settings/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    for (modules.settings.imports) |name| {
        settings.addImport(name, if (std.mem.eql(u8, name, "nanoui")) nanoui else built[indexOf(name)]);
    }
    _ = addLibraries(b, settings, "settings/c.h", modules.settings.libraries, target, optimize);
    const exe = b.addExecutable(.{ .name = "utadashi-settings", .root_module = settings });
    b.installArtifact(exe);
    test_step.dependOn(&exe.step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "settings", .root_module = settings })).step);
}

/// The tests of `player` over a private bus, and the fake player they drive.
fn addPlayerTests(
    b: *std.Build,
    built: []const *std.Build.Module,
    test_step: *std.Build.Step,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) void {
    const fake = b.createModule(.{
        .root_source_file = b.path("tests/fake_player.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    // The bus module's translation of dbus.h: one file cannot be two modules.
    fake.addImport("c", built[indexOf("bus")].import_table.get("c").?);
    fake.addImport("bus", built[indexOf("bus")]);
    const helper = b.addExecutable(.{ .name = "fake-player", .root_module = fake });
    b.step("fake-player", "Build the fake MPRIS player into zig-out/bin").dependOn(&b.addInstallArtifact(helper, .{}).step);

    const tests = b.createModule(.{ .root_source_file = b.path("tests/player_test.zig"), .target = target, .optimize = optimize });
    for ([_][]const u8{ "bus", "player", "lyrics" }) |name| tests.addImport(name, built[indexOf(name)]);
    const options = b.addOptions();
    options.addOptionPath("fake_player", helper.getEmittedBin());
    tests.addOptions("options", options);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "player-bus", .root_module = tests })).step);
}

fn indexOf(name: []const u8) usize {
    for (modules.all, 0..) |row, i| {
        if (std.mem.eql(u8, row.name, name)) return i;
    }
    std.debug.panic("tools/modules.zig imports unknown module '{s}'", .{name});
}

fn createModule(
    b: *std.Build,
    row: modules.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) *std.Build.Module {
    const root = if (row.single_file) b.fmt("src/{s}.zig", .{row.name}) else b.fmt("src/{0s}/{0s}.zig", .{row.name});
    const module = b.createModule(.{
        .root_source_file = b.path(root),
        .target = target,
        .optimize = optimize,
        .link_libc = row.libraries.len > 0,
    });
    if (row.libraries.len == 0) return module;

    const c = addLibraries(b, module, b.fmt("src/{s}/c.h", .{row.name}), row.libraries, target, optimize);
    if (std.mem.eql(u8, row.name, "overlay")) addProtocols(b, module, c);
    return module;
}

/// Links `libraries` and makes `header`, which includes theirs, the module's "c".
fn addLibraries(
    b: *std.Build,
    module: *std.Build.Module,
    header: []const u8,
    libraries: []const []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) *std.Build.Step.TranslateC {
    const c = b.addTranslateC(.{ .root_source_file = b.path(header), .target = target, .optimize = optimize });
    for (libraries) |library| {
        c.linkSystemLibrary(library, .{});
        module.linkSystemLibrary(library, .{});
    }
    module.addImport("c", c.createModule());
    return c;
}

fn addProtocols(b: *std.Build, module: *std.Build.Module, c: *std.Build.Step.TranslateC) void {
    const system_dir = "/usr/share/wayland-protocols";
    for (protocols) |protocol| {
        const xml: std.Build.LazyPath = if (protocol.in_tree)
            b.path(protocol.path)
        else
            .{ .cwd_relative = b.fmt("{s}/{s}", .{ system_dir, protocol.path }) };

        const header = b.addSystemCommand(&.{ "wayland-scanner", "client-header" });
        header.addFileArg(xml);
        c.addIncludePath(header.addOutputFileArg(b.fmt("{s}-client-protocol.h", .{protocol.name})).dirname());

        const code = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
        code.addFileArg(xml);
        module.addCSourceFile(.{ .file = code.addOutputFileArg(b.fmt("{s}-protocol.c", .{protocol.name})) });
    }
}
