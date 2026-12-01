const std = @import("std");

/// fabrum's `platform` option; see `fabrum.app.platform.Option`.
pub const Platform = enum { native, gtk, web, qt, sdl, none };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const platform = b.option(Platform, "platform", "What hosts fabrum.app: native (the default: AppKit on macOS, the browser on wasm32-freestanding), gtk, web, qt, sdl, or none for the app's own host with drawn widgets") orelse .native;
    const quartz = b.option(bool, "quartz", "Include fabrum.render.Quartz, to draw into CGContexts with any platform on macOS. The AppKit platform always has it, as its canvas; elsewhere it is off unless asked for, so none links nothing") orelse false;
    const cairo = b.option(bool, "cairo", "Include fabrum.render.Cairo, to draw into cairo_t contexts with any platform (links Cairo and Pango through pkg-config). The GTK platform always has it, as its canvas") orelse false;
    const direct2d = b.option(bool, "direct2d", "Include Direct2D on Windows; native Windows always includes it") orelse false;
    var features: Features = .init(platform, quartz, cairo, direct2d, target);
    features.phase_timings = b.option(bool, "phase_timings", "Compile CPU phase timing instrumentation into fabrum") orelse false;

    // Library / module
    const mod = b.addModule("fabrum", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    mod.addOptions("fabrum_options", features.options(b));
    features.addSources(b, mod);
    addSegmentation(b, mod, target, optimize);

    // Coverage flag detection: zig build test -Dcoverage
    const code_coverage_requested = b.option(bool, "coverage", "Run tests under kcov") orelse false;

    const mod_tests = b.addTest(.{
        .root_module = mod,
    });
    if (features.win32) mod_tests.win32_manifest = b.path("src/app/platform/win32/windows.manifest");

    const test_step = b.step("test", "Run tests");
    if (code_coverage_requested) {
        const kcov = b.addSystemCommand(&.{ "kcov", "coverage" });
        kcov.addArtifactArg(mod_tests);
        kcov.step.dependOn(&mod_tests.step);
        test_step.dependOn(&kcov.step);
    } else {
        const run_mod_tests = b.addRunArtifact(mod_tests);
        test_step.dependOn(&run_mod_tests.step);
    }

    addCompileErrorTests(b, test_step, target, optimize);
    if (features.gtk) {
        const invalid_window = b.addObject(.{
            .name = "compile-error-overlay-window",
            .root_module = b.createModule(.{
                .root_source_file = b.path("test/compile_errors/overlay_window_gtk.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "fabrum", .module = mod }},
            }),
        });
        invalid_window.expect_errors = .{ .contains = "window policy 'activation' is unsupported by the built-in 'gtk' host" };
        test_step.dependOn(&invalid_window.step);
    }
    addExamples(b, test_step, mod, features, target, optimize);
    addWeb(b, test_step, optimize);
    const palette_tests = b.addTest(.{ .root_module = b.createModule(.{ .root_source_file = b.path("src/app/platform/win32/palette.zig"), .target = target, .optimize = optimize }) });
    b.step("test-win32-palette", "Test Win32 color policy without a desktop").dependOn(&b.addRunArtifact(palette_tests).step);
    if (target.result.os.tag == .windows) {
        const font_probe = b.addExecutable(.{
            .name = "win32-font-lifetime",
            .root_module = b.createModule(.{
                .root_source_file = b.path("test/win32_font_lifetime.zig"),
                .target = target,
                .optimize = optimize,
            }),
        });
        inline for (.{ "gdi32", "user32" }) |lib|
            font_probe.root_module.linkSystemLibrary(lib, .{ .use_pkg_config = .no });
        const run_fonts = b.addRunArtifact(font_probe);
        run_fonts.has_side_effects = true;
        test_step.dependOn(&run_fonts.step);
        b.step("test-win32-fonts", "Verify GDI font lifetime independently of the host, without windows").dependOn(&run_fonts.step);
    }

    addBench(b, features, target);

    // Explicit opt-in: this executable opens native windows and exercises
    // their event loop, input routing, close guards and teardown.
    const window_tests = b.step("test-windows", "Run native multi-window integration tests (requires a desktop)");
    const win32_overlays = if (features.win32) b.addExecutable(.{
        .name = "native-win32-overlay-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/native_win32_overlays.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "fabrum", .module = mod }},
        }),
        .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
    }) else null;
    if (win32_overlays) |exe| {
        exe.root_module.addCSourceFiles(.{ .files = &.{ "test/win32_png_probe.cpp", "test/win32_overlay_probe.cpp" }, .language = .cpp, .flags = &.{"-std=c++17"} });
        b.step("build-win32-overlays", "Compile Win32 overlay regressions without opening windows").dependOn(&exe.step);
    }
    if (features.appkit or features.gtk or features.win32) {
        const exe = b.addExecutable(.{
            .name = "native-window-tests",
            .root_module = b.createModule(.{
                .root_source_file = b.path("test/native_windows.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "fabrum", .module = mod }},
            }),
        });
        const single = b.addExecutable(.{
            .name = "native-single-window-tests",
            .root_module = b.createModule(.{
                .root_source_file = b.path("test/native_single_window.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "fabrum", .module = mod }},
            }),
        });
        if (features.win32) {
            exe.win32_manifest = b.path("src/app/platform/win32/windows.manifest");
            single.win32_manifest = b.path("src/app/platform/win32/windows.manifest");
        }
        const timed = b.addExecutable(.{
            .name = "native-timed-frames-tests",
            .root_module = b.createModule(.{
                .root_source_file = b.path("test/native_timed_frames.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "fabrum", .module = mod }},
            }),
        });
        if (features.win32) timed.win32_manifest = b.path("src/app/platform/win32/windows.manifest");
        const run = b.addRunArtifact(exe);
        const single_run = b.addRunArtifact(single);
        b.step("test-single-window", "Run the single-window native test (requires a desktop)").dependOn(&b.addRunArtifact(single).step);
        const timed_run = b.addRunArtifact(timed);
        timed_run.step.dependOn(&single_run.step);
        run.step.dependOn(&timed_run.step);
        if (features.appkit) {
            const input = b.addExecutable(.{
                .name = "native-appkit-input-tests",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("test/native_appkit_input.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "fabrum", .module = mod }},
                }),
            });
            const input_run = b.addRunArtifact(input);
            b.step("test-appkit-input", "Run key, input method and Edit menu tests for drawn content on AppKit (requires a desktop)").dependOn(&input_run.step);
            b.step("build-appkit-input", "Compile the AppKit input tests without opening windows").dependOn(&input.step);
            input_run.step.dependOn(&timed_run.step);
            run.step.dependOn(&input_run.step);
            const ax = b.addExecutable(.{
                .name = "native-appkit-a11y-tests",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("test/native_appkit_a11y.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "fabrum", .module = mod }},
                }),
            });
            const ax_run = b.addRunArtifact(ax);
            b.step("test-appkit-a11y", "Run the accessibility tree tests of drawn content on AppKit (requires a desktop)").dependOn(&ax_run.step);
            b.step("build-appkit-a11y", "Compile the AppKit accessibility tests without opening windows").dependOn(&ax.step);
            ax_run.step.dependOn(&input_run.step);
            run.step.dependOn(&ax_run.step);
        }
        if (features.win32) {
            var previous: *std.Build.Step = &single_run.step;
            const text_test = b.addExecutable(.{
                .name = "native-win32-text-tests",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("test/native_win32_text.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "fabrum", .module = mod }},
                }),
                .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
            });
            b.step("build-win32-text", "Compile native text entry and synthetic IME regressions without opening windows").dependOn(&text_test.step);
            const text_run = b.addRunArtifact(text_test);
            b.step("test-win32-text", "Run text services and synthetic IME regressions (requires a desktop)").dependOn(&text_run.step);
            const text_suite_run = b.addRunArtifact(text_test);
            text_suite_run.step.dependOn(previous);
            previous = &text_suite_run.step;
            const rendering_test = b.addExecutable(.{
                .name = "native-win32-rendering-tests",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("test/native_win32_rendering.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "fabrum", .module = mod }},
                }),
                .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
            });
            const rendering_run = b.addRunArtifact(rendering_test);
            rendering_run.step.dependOn(previous);
            previous = &rendering_run.step;
            const rendering_step = b.step("test-win32-rendering", "Run Win32 layer pixels, HWND ordering and recovery tests (requires a desktop)");
            rendering_step.dependOn(&rendering_run.step);
            b.step("build-win32-rendering", "Compile Win32 rendering regressions without opening windows").dependOn(&rendering_test.step);
            const capture_test = b.addExecutable(.{
                .name = "native-win32-capture-tests",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("test/native_win32_capture.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "fabrum", .module = mod }},
                }),
                .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
            });
            capture_test.root_module.addCSourceFiles(.{ .files = &.{"test/win32_png_probe.cpp"}, .language = .cpp, .flags = &.{"-std=c++17"} });
            b.step("build-win32-capture", "Compile client capture and bounded canvas regressions without opening windows").dependOn(&capture_test.step);
            b.step("test-win32-capture", "Run client capture and bounded canvas regressions (requires a desktop)").dependOn(&b.addRunArtifact(capture_test).step);
            const capture_suite = b.addRunArtifact(capture_test);
            capture_suite.step.dependOn(previous);
            previous = &capture_suite.step;
            const scrolling_test = b.addExecutable(.{
                .name = "native-win32-scrolling-tests",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("test/native_win32_scrolling.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "fabrum", .module = mod }},
                }),
                .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
            });
            const scrolling_run = b.addRunArtifact(scrolling_test);
            scrolling_run.step.dependOn(previous);
            previous = &scrolling_run.step;
            b.step("test-win32-scrolling", "Run Win32 native scrolling geometry and lifecycle tests (requires a desktop)").dependOn(&scrolling_run.step);
            b.step("build-win32-scrolling", "Compile Win32 native scrolling regression without opening windows").dependOn(&scrolling_test.step);
            const drawn_scroll_test = b.addExecutable(.{
                .name = "native-win32-drawn-scroll-tests",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("test/native_win32_drawn_scroll.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "fabrum", .module = mod }},
                }),
                .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
            });
            const drawn_scroll_run = b.addRunArtifact(drawn_scroll_test);
            drawn_scroll_run.step.dependOn(previous);
            previous = &drawn_scroll_run.step;
            b.step("test-win32-drawn-scroll", "Run Win32 drawn/native canvas wheel bubbling regression (requires a desktop)").dependOn(&drawn_scroll_run.step);
            const a11y_test = b.addExecutable(.{
                .name = "native-win32-a11y-tests",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("test/native_win32_a11y.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "fabrum", .module = mod }},
                }),
                .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
            });
            a11y_test.root_module.addCSourceFiles(.{ .files = &.{"test/win32_a11y_probe.cpp"}, .language = .cpp, .flags = &.{"-std=c++17"} });
            a11y_test.root_module.linkSystemLibrary("uiautomationcore", .{ .use_pkg_config = .no });
            b.step("build-win32-a11y", "Compile the UI Automation client test of drawn content without opening windows").dependOn(&a11y_test.step);
            b.step("test-win32-a11y", "Run the UI Automation client test of drawn content (requires a desktop)").dependOn(&b.addRunArtifact(a11y_test).step);
            const services_test = b.addExecutable(.{
                .name = "native-win32-services-tests",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("test/native_win32_services.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "fabrum", .module = mod }},
                }),
                .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
            });
            b.step("build-win32-services", "Compile Win32 chooser and popup service regressions").dependOn(&services_test.step);
            b.step("test-win32-services", "Run Win32 chooser and popup service regressions (requires a desktop)").dependOn(&b.addRunArtifact(services_test).step);
            const services_suite = b.addRunArtifact(services_test);
            services_suite.step.dependOn(previous);
            previous = &services_suite.step;
            const metrics_test = b.addExecutable(.{
                .name = "native-win32-metrics-tests",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("test/native_win32_metrics.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "fabrum", .module = mod }},
                }),
                .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
            });
            b.step("build-win32-metrics", "Compile Win32 native sizing and label regressions").dependOn(&metrics_test.step);
            b.step("test-win32-metrics", "Run Win32 native sizing and label regressions (requires a desktop)").dependOn(&b.addRunArtifact(metrics_test).step);
            const metrics_suite = b.addRunArtifact(metrics_test);
            metrics_suite.step.dependOn(previous);
            previous = &metrics_suite.step;
            const theme_test = b.addExecutable(.{
                .name = "native-win32-theme-tests",
                .root_module = b.createModule(.{ .root_source_file = b.path("test/native_win32_theme.zig"), .target = target, .optimize = optimize, .imports = &.{.{ .name = "fabrum", .module = mod }} }),
                .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
            });
            b.step("build-win32-theme", "Compile Win32 palette, font and theme refresh regression").dependOn(&theme_test.step);
            b.step("test-win32-theme", "Run Win32 theme/font regression (requires a desktop)").dependOn(&b.addRunArtifact(theme_test).step);
            const theme_suite = b.addRunArtifact(theme_test);
            theme_suite.step.dependOn(previous);
            previous = &theme_suite.step;
            const widgets_test = b.addExecutable(.{
                .name = "native-win32-widgets-tests",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("test/native_win32_widgets.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "fabrum", .module = mod }},
                }),
                .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
            });
            b.step("build-win32-widgets", "Compile the switch, search, spinner and DPI regression without opening windows").dependOn(&widgets_test.step);
            b.step("test-win32-widgets", "Run the switch, search, spinner and synthetic DPI regression (requires a desktop)").dependOn(&b.addRunArtifact(widgets_test).step);
            const widgets_suite_run = b.addRunArtifact(widgets_test);
            widgets_suite_run.step.dependOn(previous);
            previous = &widgets_suite_run.step;
            const controls_test = b.addExecutable(.{
                .name = "native-win32-controls-tests",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("test/native_win32_controls.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "fabrum", .module = mod }},
                }),
                .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
            });
            const controls_run = b.addRunArtifact(controls_test);
            // The targeted command runs only controls. Sequence the desktop
            // suite through a separate run step so opt-in targets stay focused.
            const controls_step = b.step("test-win32-controls", "Run Win32 native control notification and lifecycle tests (requires a desktop)");
            b.step("build-win32-controls", "Compile Win32 native controls regression without opening windows").dependOn(&controls_test.step);
            const controls_suite_run = b.addRunArtifact(controls_test);
            controls_suite_run.step.dependOn(previous);
            previous = &controls_suite_run.step;
            var controls_previous: *std.Build.Step = &controls_run.step;
            for ([_][]const u8{ "--response-close", "--response-quit", "--modal-stack" }) |arg| {
                const response_run = b.addRunArtifact(controls_test);
                response_run.addArg(arg);
                response_run.step.dependOn(controls_previous);
                controls_previous = &response_run.step;
                const response_suite_run = b.addRunArtifact(controls_test);
                response_suite_run.addArg(arg);
                response_suite_run.step.dependOn(previous);
                previous = &response_suite_run.step;
            }
            controls_step.dependOn(controls_previous);
            for ([_]bool{ false, true }) |guarded| {
                const close_options = b.addOptions();
                close_options.addOption(bool, "guarded", guarded);
                const close_test = b.addExecutable(.{
                    .name = if (guarded) "native-win32-guarded-close-test" else "native-win32-close-test",
                    .root_module = b.createModule(.{
                        .root_source_file = b.path("test/native_win32_close.zig"),
                        .target = target,
                        .optimize = optimize,
                        .imports = &.{.{ .name = "fabrum", .module = mod }},
                    }),
                    .win32_manifest = b.path("src/app/platform/win32/windows.manifest"),
                });
                close_test.root_module.addOptions("close_options", close_options);
                const close_run = b.addRunArtifact(close_test);
                close_run.step.dependOn(previous);
                previous = &close_run.step;
            }
            const overlay_suite = b.addRunArtifact(win32_overlays.?);
            requireWin32OverlayCompletion(overlay_suite);
            overlay_suite.step.dependOn(previous);
            previous = &overlay_suite.step;
            run.step.dependOn(previous);
        }
        window_tests.dependOn(&run.step);
    } else {
        window_tests.dependOn(&b.addFail("test-windows requires -Dplatform=native on macOS or Windows, or -Dplatform=gtk").step);
    }

    if (features.gtk) {
        const fixture = b.addExecutable(.{
            .name = "gtk-validate-fixture",
            .root_module = b.createModule(.{
                .root_source_file = b.path("test/gtk_linux_fixture.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "fabrum", .module = mod }},
            }),
        });
        const a11y_fixture = b.addExecutable(.{
            .name = "gtk-a11y-fixture",
            .root_module = b.createModule(.{
                .root_source_file = b.path("test/gtk_a11y_fixture.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "fabrum", .module = mod }},
            }),
        });
        const fixture_step = b.step("gtk-validate-fixture", "Build the programs that tools/linux/validate.sh drives");
        fixture_step.dependOn(&b.addInstallArtifact(fixture, .{}).step);
        fixture_step.dependOn(&b.addInstallArtifact(a11y_fixture, .{}).step);
    }

    const overlay_tests = b.step("test-overlays", "Run native overlay integration tests (requires a desktop)");
    if (win32_overlays) |exe| {
        const run = b.addRunArtifact(exe);
        requireWin32OverlayCompletion(run);
        run.addPassthruArgs();
        overlay_tests.dependOn(&run.step);
    } else if (features.appkit or features.gtk) {
        const exe = b.addExecutable(.{
            .name = "native-overlay-tests",
            .root_module = b.createModule(.{
                .root_source_file = b.path("test/native_overlays.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "fabrum", .module = mod }},
            }),
        });
        overlay_tests.dependOn(&b.addRunArtifact(exe).step);
    } else {
        overlay_tests.dependOn(&b.addFail("test-overlays requires -Dplatform=native on macOS or Windows, or -Dplatform=gtk").step);
    }

    // the snippets in docs/ that aren't quoted from examples/, as tests
    const doc_snippets = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("test/compile/doc_snippets.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "fabrum", .module = mod }},
    }) });
    test_step.dependOn(&b.addRunArtifact(doc_snippets).step);

    const guide_docs = b.addOptions();
    guide_docs.addOption([]const u8, "multiple_windows", @embedFile("docs/guides/multiple-windows.md"));
    guide_docs.addOption([]const u8, "overlay_windows", @embedFile("docs/guides/overlay-windows.md"));
    guide_docs.addOption([]const u8, "README", @embedFile("docs/guides/README.md"));
    guide_docs.addOption([]const u8, "components", @embedFile("docs/guides/components.md"));
    guide_docs.addOption([]const u8, "concurrency", @embedFile("docs/guides/concurrency.md"));
    guide_docs.addOption([]const u8, "custom_content", @embedFile("docs/guides/custom-content.md"));
    guide_docs.addOption([]const u8, "first_app", @embedFile("docs/guides/first-app.md"));
    guide_docs.addOption([]const u8, "hosting", @embedFile("docs/guides/hosting.md"));
    guide_docs.addOption([]const u8, "layout", @embedFile("docs/guides/layout.md"));
    guide_docs.addOption([]const u8, "services", @embedFile("docs/guides/services.md"));
    guide_docs.addOption([]const u8, "testing", @embedFile("docs/guides/testing.md"));
    guide_docs.addOption([]const u8, "timers_and_animation", @embedFile("docs/guides/timers-and-animation.md"));
    guide_docs.addOption([]const u8, "virtual_lists", @embedFile("docs/guides/virtual-lists.md"));
    guide_docs.addOption([]const u8, "widgets_and_input", @embedFile("docs/guides/widgets-and-input.md"));
    guide_docs.addOption([]const u8, "writing_a_platform", @embedFile("docs/guides/writing-a-platform.md"));
    guide_docs.addOption([]const u8, "writing_a_renderer", @embedFile("docs/guides/writing-a-renderer.md"));

    const guide_snippets = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("test/compile/guide_snippets.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "fabrum", .module = mod }},
    }) });
    guide_snippets.root_module.addOptions("guide_docs", guide_docs);
    test_step.dependOn(&b.addRunArtifact(guide_snippets).step);

    // Exercise the first-app build as a consumer, using this checkout instead
    // of fetching it. Toolkit entry points compile but never open a window.
    const guide_project = b.addSystemCommand(&.{
        b.graph.zig_exe,                        "build",                              "test",      "--build-file",
        "test/compile/guide_project/build.zig", b.fmt("-Dplatform={t}", .{platform}), "--summary", "all",
    });
    test_step.dependOn(&guide_project.step);
}

/// The native event loop exits the process directly. A zero exit alone must
/// not accept an early WM_QUIT that bypasses the final teardown assertions.
fn requireWin32OverlayCompletion(run: *std.Build.Step.Run) void {
    run.has_side_effects = true; // Desktop assertions must execute on every run.
    run.expectExitCode(0);
    run.expectStdErrEqual("native-win32-overlays PASS (root source alpha, real mouse routing, native policy flags, lifecycle; DWM shadow appearance not measured)\n");
}

/// The programs in `examples/`: `zig build examples` builds them all into
/// `zig-out/bin`, `zig build run-<name>` runs one, and `zig build test`
/// runs their tests, so they can't rot. Examples that need a window are
/// only built with a toolkit platform; their tests run everywhere.
fn addExamples(b: *std.Build, test_step: *std.Build.Step, mod: *std.Build.Module, features: Features, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    const examples_step = b.step("examples", "Build the examples in examples/ into zig-out/bin");
    const has_window = features.appkit or features.gtk or features.win32;
    const examples = [_]struct { name: []const u8, source: []const u8, needs_window: bool = false }{
        .{ .name = "counter", .source = "examples/counter.zig", .needs_window = true },
        .{ .name = "windows", .source = "examples/windows.zig", .needs_window = true },
        .{ .name = "overlay", .source = "examples/overlay.zig", .needs_window = true },
        .{ .name = "long-list", .source = "examples/long_list.zig", .needs_window = true },
        .{ .name = "grid", .source = "examples/grid.zig", .needs_window = true },
        .{ .name = "tasks", .source = "examples/tasks.zig" },
        .{ .name = "stream", .source = "examples/stream.zig", .needs_window = true },
        .{ .name = "headless", .source = "examples/headless.zig" },
        .{ .name = "layout-only", .source = "examples/layout_only.zig" },
    };
    for (examples) |example| {
        const module = b.createModule(.{
            .root_source_file = b.path(example.source),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "fabrum", .module = mod }},
        });
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module })).step);

        if (example.needs_window and !has_window) continue;
        if (std.mem.eql(u8, example.name, "overlay") and !features.appkit and !features.gtk and !features.win32) continue;
        const exe = b.addExecutable(.{ .name = example.name, .root_module = module });
        if (features.win32) exe.win32_manifest = b.path("src/app/platform/win32/windows.manifest");
        examples_step.dependOn(&b.addInstallArtifact(exe, .{}).step);
        const run = b.addRunArtifact(exe);
        run.addPassthruArgs();
        b.step(b.fmt("run-{s}", .{example.name}), b.fmt("Build and run examples/{s}", .{std.fs.path.basename(example.source)})).dependOn(&run.step);
    }
}

/// What goes into one `fabrum` module: its platform, and the renderers
/// that come with fabrum.
/// The web build: `zig build web` installs each web example into
/// `zig-out/web/<name>/` (`index.html`, `fabrum.js`, `controls.js`, `text.js`, `a11y.js` and `<name>.wasm`, with
/// relative URLs only, so the folder works under any path prefix), and
/// `zig build test-web-node` runs the module in Node, with no browser.
fn addWeb(b: *std.Build, test_step: *std.Build.Step, optimize: std.builtin.OptimizeMode) void {
    const wasm = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    // a debug build of wasm is large and slow to load: small unless asked
    const web_optimize: std.builtin.OptimizeMode = if (optimize == .debug) .small else optimize;
    const fabrum = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = wasm,
        .optimize = web_optimize,
    });
    const features: Features = .init(.native, false, false, false, wasm);
    fabrum.addOptions("fabrum_options", features.options(b));
    features.addSources(b, fabrum);
    addSegmentation(b, fabrum, wasm, web_optimize);

    const web_step = b.step("web", "Build the web examples into zig-out/web (wasm32-freestanding, with the page script)");
    const examples = [_]struct { name: []const u8, title: []const u8, source: []const u8, page: []const u8, data: []const []const u8 = &.{} }{
        .{ .name = "counter", .title = "Counter", .source = "examples/counter_web.zig", .page = "examples/web/counter.html" },
        .{ .name = "form", .title = "Form", .source = "examples/form_web.zig", .page = "examples/web/form.html" },
        .{ .name = "long_list", .title = "Long list", .source = "examples/long_list_web.zig", .page = "examples/web/long_list.html" },
        .{ .name = "transcript", .title = "Transcript", .source = "examples/transcript_web.zig", .page = "examples/web/transcript.html" },
        .{ .name = "services", .title = "Services", .source = "examples/services_web.zig", .page = "examples/web/services.html" },
        .{ .name = "grid", .title = "Grid", .source = "examples/grid_web.zig", .page = "examples/web/grid.html" },
        .{ .name = "fetch", .title = "Fetch", .source = "examples/fetch_web.zig", .page = "examples/web/fetch.html", .data = &.{"examples/web/fetch/data.json"} },
        .{ .name = "stream", .title = "Stream", .source = "examples/stream_web.zig", .page = "examples/web/stream.html" },
        .{ .name = "phone", .title = "Phone", .source = "examples/phone_web.zig", .page = "examples/web/phone.html" },
    };
    // the PWA files are made from templates by a tool that runs on the build machine
    const pack = b.addExecutable(.{
        .name = "web_pack",
        .root_module = b.createModule(.{
            .root_source_file = b.path("build/web_pack.zig"),
            .target = b.graph.host,
        }),
    });
    const web_dir = "src/app/platform/web/";
    // what each example's folder gets as it is, next to its page and module
    const shared = [_][]const u8{ "fabrum.js", "controls.js", "text.js", "services.js", "tasks.js", "input.js", "a11y.js", "pwa/pwa.js", "pwa/icon-192.png", "pwa/icon-512.png" };
    // the whole site, as a directory in the build cache: installed into zig-out/web,
    // and served by the browser tests
    const site = b.addWriteFiles();
    _ = site.addCopyFile(b.path("examples/web/index.html"), "index.html");
    var counter_wasm: ?std.Build.LazyPath = null;
    var form_wasm: ?std.Build.LazyPath = null;
    var transcript_wasm: ?std.Build.LazyPath = null;
    var grid_wasm: ?std.Build.LazyPath = null;
    var fetch_wasm: ?std.Build.LazyPath = null;
    var stream_wasm: ?std.Build.LazyPath = null;
    for (examples) |example| {
        const exe = b.addExecutable(.{
            .name = example.name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(example.source),
                .target = wasm,
                .optimize = web_optimize,
                .imports = &.{.{ .name = "fabrum", .module = fabrum }},
            }),
        });
        // a module without `main`: the page script calls its exports
        exe.entry = .disabled;
        exe.rdynamic = true;
        // `zig build test` also checks that each web example compiles
        test_step.dependOn(&exe.step);
        _ = site.addCopyFile(exe.getEmittedBin(), b.fmt("{s}/{s}.wasm", .{ example.name, example.name }));
        _ = site.addCopyFile(b.path(example.page), b.fmt("{s}/index.html", .{example.name}));

        const run = b.addRunArtifact(pack);
        const generated = run.addOutputDirectoryArg(b.fmt("web-pwa-{s}", .{example.name}));
        run.addArg(example.title);
        run.addFileArg(b.path(web_dir ++ "pwa/sw.js"));
        run.addFileArg(b.path(web_dir ++ "pwa/manifest.webmanifest"));
        // the files that the service worker caches: the page and everything that it loads
        run.addPrefixedFileArg("index.html=", b.path(example.page));
        run.addFileArg(exe.getEmittedBin());
        for (shared) |file| {
            const source = b.path(b.fmt("{s}{s}", .{ web_dir, file }));
            run.addFileArg(source);
            _ = site.addCopyFile(source, b.fmt("{s}/{s}", .{ example.name, std.fs.path.basename(file) }));
        }
        // data files that the page loads: next to the page, and cached by the service worker
        for (example.data) |file| {
            const source = b.path(file);
            run.addFileArg(source);
            _ = site.addCopyFile(source, b.fmt("{s}/{s}", .{ example.name, std.fs.path.basename(file) }));
        }
        _ = site.addCopyDirectory(generated, example.name, .{});
        if (std.mem.eql(u8, example.name, "counter")) counter_wasm = exe.getEmittedBin();
        if (std.mem.eql(u8, example.name, "form")) form_wasm = exe.getEmittedBin();
        if (std.mem.eql(u8, example.name, "transcript")) transcript_wasm = exe.getEmittedBin();
        if (std.mem.eql(u8, example.name, "grid")) grid_wasm = exe.getEmittedBin();
        if (std.mem.eql(u8, example.name, "fetch")) fetch_wasm = exe.getEmittedBin();
        if (std.mem.eql(u8, example.name, "stream")) stream_wasm = exe.getEmittedBin();
    }
    web_step.dependOn(&b.addInstallDirectory(.{ .source_dir = site.getDirectory(), .install_dir = .{ .custom = "web" }, .install_subdir = "" }).step);

    const node_step = b.step("test-web-node", "Run the web modules in Node, without a browser: the counter's frame loop and command buffer, the form's DOM controls on a fake DOM, the grid's rows, and async imports (needs node)");
    const node = b.addSystemCommand(&.{"node"});
    node.addFileArg(b.path("test/web/node_test.mjs"));
    node.addFileArg(b.path("src/app/platform/web/fabrum.js"));
    node.addFileArg(counter_wasm.?);
    node_step.dependOn(&node.step);

    // browser tests: Playwright in .tools/web-test (installed once by setup.mjs)
    const setup = b.addSystemCommand(&.{"node"});
    setup.addFileArg(b.path("test/web/setup.mjs"));
    const setup_step = b.step("test-web-setup", "Install Playwright and its browsers into .tools/web-test (needs node and npm)");
    setup_step.dependOn(&setup.step);
    const browser_step = b.step("test-web", "Run the web examples in Chromium, Firefox and WebKit (Playwright; FABRUM_WEB_ENGINES=chromium,... chooses engines)");
    const browsers = b.addSystemCommand(&.{"node"});
    browsers.addFileArg(b.path("test/web/web_test.mjs"));
    browsers.addDirectoryArg(site.getDirectory());
    browsers.step.dependOn(&setup.step);
    browser_step.dependOn(&browsers.step);
    const controls_node = b.addSystemCommand(&.{"node"});
    controls_node.addFileArg(b.path("test/web/controls_test.mjs"));
    controls_node.addFileArg(b.path("src/app/platform/web/fabrum.js"));
    controls_node.addFileArg(form_wasm.?);
    node_step.dependOn(&controls_node.step);
    const a11y_node = b.addSystemCommand(&.{"node"});
    a11y_node.addFileArg(b.path("test/web/a11y_test.mjs"));
    a11y_node.addFileArg(b.path("src/app/platform/web/fabrum.js"));
    a11y_node.addFileArg(form_wasm.?);
    node_step.dependOn(&a11y_node.step);
    const grid_node = b.addSystemCommand(&.{"node"});
    grid_node.addFileArg(b.path("test/web/grid_test.mjs"));
    grid_node.addFileArg(b.path("src/app/platform/web/fabrum.js"));
    grid_node.addFileArg(grid_wasm.?);
    node_step.dependOn(&grid_node.step);
    const tasks_node = b.addSystemCommand(&.{"node"});
    tasks_node.addFileArg(b.path("test/web/tasks_test.mjs"));
    tasks_node.addFileArg(b.path("src/app/platform/web/fabrum.js"));
    tasks_node.addFileArg(fetch_wasm.?);
    node_step.dependOn(&tasks_node.step);
    const streams_node = b.addSystemCommand(&.{"node"});
    streams_node.addFileArg(b.path("test/web/streams_test.mjs"));
    streams_node.addFileArg(b.path("src/app/platform/web/fabrum.js"));
    streams_node.addFileArg(stream_wasm.?);
    node_step.dependOn(&streams_node.step);
    const text_node = b.addSystemCommand(&.{"node"});
    text_node.addFileArg(b.path("test/web/text_test.mjs"));
    text_node.addFileArg(b.path("src/app/platform/web/fabrum.js"));
    text_node.addFileArg(transcript_wasm.?);
    node_step.dependOn(&text_node.step);

    const input_node = b.addSystemCommand(&.{"node"});
    input_node.addFileArg(b.path("test/web/input_test.mjs"));
    input_node.addFileArg(b.path("src/app/platform/web/input.js"));
    node_step.dependOn(&input_node.step);

    // browser tests of DOM text: Playwright in .tools/web-test (see the test file)
    const text_browser = b.addSystemCommand(&.{"node"});
    text_browser.addFileArg(b.path("test/web/text_browser_test.mjs"));
    text_browser.addDirectoryArg(site.getDirectory());
    text_browser.step.dependOn(&setup.step);
    const text_browser_step = b.step("test-web-text", "Test rich text as DOM text in Chromium, Firefox and WebKit with Playwright (installs Playwright like test-web)");
    text_browser_step.dependOn(&text_browser.step);
    // `test-web` is the whole browser suite: the examples and the DOM text
    browser_step.dependOn(&text_browser.step);

    // inline text entry on touch devices: Chromium (Pixel 7) and WebKit (iPhone 15)
    const touch_browser = b.addSystemCommand(&.{"node"});
    touch_browser.addFileArg(b.path("test/web/touch_test.mjs"));
    touch_browser.addDirectoryArg(site.getDirectory());
    touch_browser.step.dependOn(&setup.step);
    const touch_step = b.step("test-web-touch", "Test inline text entry with touch device profiles (Playwright; installs it like test-web)");
    touch_step.dependOn(&touch_browser.step);
    browser_step.dependOn(&touch_browser.step);

    // inline text entry on a desktop profile: Chromium, Firefox and WebKit
    const desktop_browser = b.addSystemCommand(&.{"node"});
    desktop_browser.addFileArg(b.path("test/web/desktop_text_test.mjs"));
    desktop_browser.addDirectoryArg(site.getDirectory());
    desktop_browser.step.dependOn(&setup.step);
    const desktop_step = b.step("test-web-desktop", "Test inline text entry in desktop browsers (Playwright; installs it like test-web)");
    desktop_step.dependOn(&desktop_browser.step);
    browser_step.dependOn(&desktop_browser.step);
}

const Features = struct {
    platform: Platform,
    phase_timings: bool = false,
    /// AppKit, for `native` on macOS.
    appkit: bool,
    /// GTK 4, for `gtk` anywhere and `native` on Linux.
    gtk: bool,
    win32: bool,
    direct2d: bool,
    /// `fabrum.render.Quartz`: always with AppKit, whose canvas it is, and
    /// on macOS when asked for. Off otherwise, so that `none` links nothing
    /// and cross-builds for macOS without the SDK's frameworks.
    quartz: bool,
    /// `fabrum.render.Cairo`: always with GTK, whose canvas it is, and
    /// when asked for.
    cairo: bool,
    /// The browser platform, on `wasm32-freestanding`. It has its own
    /// canvas, `fabrum.render.Canvas2D`.
    web: bool,

    fn init(platform: Platform, quartz: bool, cairo: bool, direct2d: bool, target: std.Build.ResolvedTarget) Features {
        const macos = target.result.os.tag == .macos;
        const appkit = platform == .native and macos;
        const gtk = platform == .gtk or (platform == .native and target.result.os.tag == .linux);
        const windows = target.result.os.tag == .windows;
        const win32 = platform == .native and windows;
        const web = platform == .web or (platform == .native and target.result.cpu.arch.isWasm());
        return .{ .platform = platform, .appkit = appkit, .gtk = gtk, .win32 = win32, .web = web, .direct2d = win32 or (direct2d and windows), .quartz = appkit or (quartz and macos), .cairo = gtk or cairo };
    }

    fn options(self: Features, b: *std.Build) *std.Build.Step.Options {
        const o = b.addOptions();
        o.addOption([]const u8, "platform", @tagName(self.platform));
        o.addOption(bool, "quartz", self.quartz);
        o.addOption(bool, "cairo", self.cairo);
        o.addOption(bool, "direct2d", self.direct2d);
        o.addOption(bool, "canvas2d", self.web);
        o.addOption(bool, "phase_timings", self.phase_timings);
        return o;
    }

    /// Adds the sources and system libraries of the features to `mod`.
    /// `none` on its own links nothing.
    fn addSources(self: Features, b: *std.Build, mod: *std.Build.Module) void {
        if (self.win32) {
            mod.link_libc = true;
            const bindings = b.addTranslateC(.{
                .root_source_file = b.path("src/app/platform/win32/windows.h"),
                .target = mod.resolved_target.?,
                .optimize = mod.optimize.?,
            });
            mod.addImport("win32_c", bindings.createModule());
            mod.addCSourceFiles(.{
                .root = b.path("src/app/platform/win32"),
                .files = &.{ "file_dialog.cpp", "a11y.cpp" },
                .language = .cpp,
                .flags = &.{ "-std=c++17", "-fexceptions" },
            });
            mod.link_libcpp = true;
            for ([_][]const u8{ "user32", "gdi32", "comctl32", "comdlg32", "imm32", "ole32", "oleaut32", "uuid", "dwmapi", "uxtheme", "uiautomationcore" }) |lib|
                mod.linkSystemLibrary(lib, .{ .use_pkg_config = .no });
        }
        if (self.direct2d) {
            mod.addCSourceFiles(.{
                .root = b.path("src/render/direct2d"),
                .files = &.{"direct2d.cpp"},
                .language = .cpp,
                .flags = &.{ "-std=c++17", "-fexceptions" },
            });
            mod.link_libcpp = true;
            for ([_][]const u8{ "d2d1", "dwrite", "user32", "gdi32", "windowscodecs", "ole32", "uuid" }) |lib|
                mod.linkSystemLibrary(lib, .{ .use_pkg_config = .no });
        }
        if (self.quartz) {
            // plain C: Core Graphics and Core Text, and Core Foundation,
            // which both are built on; no AppKit, so it draws without a window
            mod.addCSourceFiles(.{
                .root = b.path("src/render/quartz"),
                .files = &.{ "text.c", "draw.c" },
                .language = .c,
            });
            mod.linkFramework("CoreFoundation", .{});
            mod.linkFramework("CoreGraphics", .{});
            mod.linkFramework("CoreText", .{});
        }
        if (self.appkit) {
            mod.addCSourceFiles(.{
                .root = b.path("src/app/platform/appkit"),
                .files = &.{"shell.m"},
                .language = .objective_c,
                .flags = &.{"-fobjc-arc"},
            });
            mod.linkFramework("AppKit", .{});
            // UTType, for the file chooser's filters
            mod.linkFramework("UniformTypeIdentifiers", .{});
        }
        // Cairo, Pango and GTK come through pkg-config (with Homebrew's
        // GTK on macOS, Homebrew's pkgconf must be first on PATH, so the
        // private requirements of its .pc files resolve). Each library is
        // named once: gtk4 brings pangocairo and cairo with it, and dyld
        // refuses a dylib linked twice.
        if (self.cairo) {
            mod.addCSourceFiles(.{
                .root = b.path("src/render/cairo"),
                .files = &.{"draw.c"},
                .language = .c,
            });
            mod.link_libc = true;
            if (!self.gtk) linkPkgConfig(b, mod, "pangocairo");
        }
        if (self.gtk) {
            mod.addCSourceFiles(.{
                .root = b.path("src/app/platform/gtk"),
                .files = &.{"shell.c"},
                .language = .c,
            });
            mod.link_libc = true;
            linkPkgConfig(b, mod, "gtk4");
        }
    }
};

/// Links `package` as `pkg-config --cflags --libs` describes it. Zig's own
/// pkg-config support stops at a flag it does not know, and Ubuntu's
/// `gtk4.pc` has some on x86_64 (`-mfpmath=sse -msse -msse2`, from
/// graphene). Only the include and library paths, the libraries, the
/// frameworks and the macros reach the build here: they are all that
/// linking needs.
fn linkPkgConfig(b: *std.Build, mod: *std.Build.Module, package: []const u8) void {
    var code: u8 = 0;
    const output = b.runAllowFail(&.{ "pkg-config", "--cflags", "--libs", package }, &code, .ignore) catch {
        // Without the package, leave the error to the steps that need it:
        // Zig's own pkg-config link fails only when such a step is built, so
        // `zig build web` works on a machine with no GTK.
        mod.linkSystemLibrary(package, .{ .use_pkg_config = .force });
        return;
    };
    var words = std.mem.splitScalar(u8, output, ' ');
    var flags: std.ArrayList([]const u8) = .empty;
    // pkg-config separates flags with spaces and escapes a space in a path
    // with a backslash
    var pending: std.ArrayList(u8) = .empty;
    while (words.next()) |word| {
        const text = std.mem.trim(u8, word, "\t\r\n");
        if (text.len == 0 and pending.items.len == 0) continue;
        if (std.mem.endsWith(u8, text, "\\")) {
            pending.appendSlice(b.allocator, text[0 .. text.len - 1]) catch @panic("OOM");
            pending.append(b.allocator, ' ') catch @panic("OOM");
            continue;
        }
        pending.appendSlice(b.allocator, text) catch @panic("OOM");
        if (pending.items.len > 0) flags.append(b.allocator, pending.toOwnedSlice(b.allocator) catch @panic("OOM")) catch @panic("OOM");
    }
    var index: usize = 0;
    while (index < flags.items.len) : (index += 1) {
        const flag = flags.items[index];
        if (std.mem.eql(u8, flag, "-framework") and index + 1 < flags.items.len) {
            index += 1;
            mod.linkFramework(flags.items[index], .{});
            continue;
        }
        if (flag.len < 2 or flag[0] != '-' or std.mem.indexOfScalar(u8, "ILlD", flag[1]) == null) continue;
        // a value may follow its flag as the next word: `-I /usr/include`
        const value = if (flag.len > 2) flag[2..] else if (index + 1 < flags.items.len) blk: {
            index += 1;
            break :blk flags.items[index];
        } else continue;
        switch (flag[1]) {
            'I' => mod.addSystemIncludePath(.{ .cwd_relative = value }),
            'L' => mod.addLibraryPath(.{ .cwd_relative = value }),
            'l' => mod.linkSystemLibrary(value, .{ .use_pkg_config = .no }),
            'D' => {
                const eql = std.mem.indexOfScalar(u8, value, '=');
                mod.addCMacro(value[0 .. eql orelse value.len], if (eql) |i| value[i + 1 ..] else "1");
            },
            else => {},
        }
    }
}

/// Gives `mod` zg's grapheme and word segmentation (UAX #29), fabrum's one
/// external dependency: `app.TextEditor` moves and deletes by grapheme and
/// by word with it. Only code that edits text pulls its tables in.
fn addSegmentation(b: *std.Build, mod: *std.Build.Module, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    const zg = b.dependency("zg", .{ .target = target, .optimize = optimize });
    mod.addImport("Graphemes", zg.module("Graphemes"));
    mod.addImport("Words", zg.module("Words"));
}

/// Programs that must not compile, with the error they must give: they
/// check fabrum's compile-time errors, which no test can reach at run time.
fn addCompileErrorTests(b: *std.Build, test_step: *std.Build.Step, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    // as in `fabrum.app.platform.remedy`
    const remedy = "build fabrum with -Dplatform=none (`.platform = .none`) to host the app yourself with drawn widgets";
    const linux = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .linux });
    const macos = b.resolveTargetQuery(.{ .cpu_arch = .aarch64, .os_tag = .macos });
    const cases = [_]struct { name: []const u8, source: []const u8, platform: Platform, target: ?std.Build.ResolvedTarget = null, expect: []const u8 }{
        // platforms that don't exist yet say so as soon as `fabrum.app` is used
        .{ .name = "qt", .source = "app_on_platform.zig", .platform = .qt, .expect = "fabrum: the qt platform is not implemented yet; " ++ remedy },
        .{ .name = "sdl", .source = "app_on_platform.zig", .platform = .sdl, .expect = "fabrum: the sdl platform is not implemented yet; " ++ remedy },
        // the web platform exists only for wasm
        .{ .name = "web-native-target", .source = "app_on_platform.zig", .platform = .web, .target = linux, .expect = "fabrum: the web platform needs a wasm target (wasm32-freestanding), and this build is for x86_64; " ++ remedy },
        .{ .name = "task-context", .source = "task_without_context.zig", .platform = .none, .expect = "app task: first parameter must be *app.Task" },
        .{ .name = "task-container", .source = "task_owning_container.zig", .platform = .none, .expect = "pass a slice or borrow a synchronized object with a single pointer instead" },
        .{ .name = "task-map", .source = "task_owning_map.zig", .platform = .none, .expect = "pass a slice or borrow a synchronized object with a single pointer instead" },
        .{ .name = "task-arena", .source = "task_owning_arena.zig", .platform = .none, .expect = "pass a slice or borrow a synchronized object with a single pointer instead" },
        .{ .name = "appkit-widget-on-none", .source = "appkit_widget_on_none.zig", .platform = .none, .expect = "fabrum.app.platform.appkit isn't in this build: fabrum's platform is .none (option .none); check `fabrum.app.platform.kind` before using it" },
        // a renderer used with a surface it doesn't accept
        .{ .name = "surface", .source = "wrong_surface.zig", .platform = .none, .expect = "fabrum: the renderer wrong_surface.PixelsOnly doesn't draw into .cg_context surfaces; it accepts .pixels" },
        // Quartz outside AppKit only when asked for
        .{ .name = "quartz", .source = "quartz_not_built.zig", .platform = .none, .target = macos, .expect = "fabrum.render.Quartz isn't available: build fabrum with -Dquartz=true (`.quartz = true`) to draw with it on the none platform" },
        .{ .name = "overlay-floating", .source = "overlay_floating_gtk.zig", .platform = .none, .expect = "window policy 'level' is unsupported by the built-in 'gtk' host" },
        .{ .name = "overlay-activation", .source = "overlay_never_gtk.zig", .platform = .none, .expect = "window policy 'activation' is unsupported by the built-in 'gtk' host" },
        .{ .name = "overlay-placement", .source = "overlay_positioned_gtk.zig", .platform = .none, .expect = "window policy 'placement' is unsupported by the built-in 'gtk' host" },
        .{ .name = "overlay-shadow", .source = "overlay_shadow_gtk.zig", .platform = .none, .expect = "window policy 'shadow' is unsupported by the built-in 'gtk' host" },
        .{ .name = "overlay-pointer-decorations", .source = "overlay_pointer_decorations_gtk.zig", .platform = .none, .expect = "window policy 'pointer = passthrough' requires 'decorations = none' on the built-in 'gtk' host" },
        .{ .name = "overlay-no-host", .source = "overlay_none_host.zig", .platform = .none, .expect = "window policy 'decorations' is unsupported by the built-in 'none' host" },
    };
    for (cases) |case| {
        const program = objectWithFabrum(b, b.fmt("compile-error-{s}", .{case.name}), b.fmt("test/compile_errors/{s}", .{case.source}), case.platform, case.target orelse target, optimize);
        // `contains` matches the end of an error's line
        program.expect_errors = .{ .contains = case.expect };
        test_step.dependOn(&program.step);
    }

    // Native Windows is supported, so its namespace must compile successfully.
    const windows = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows });
    const decorated_transparent = objectWithFabrum(b, "compile-error-win32-decorated-transparent", "test/compile_errors/overlay_transparent_decorated_win32.zig", .native, windows, optimize);
    decorated_transparent.expect_errors = .{ .contains = "transparent Win32 windows require decorations = none" };
    test_step.dependOn(&decorated_transparent.step);
    const native_windows = objectWithFabrum(b, "native-windows", "test/compile/native_windows.zig", .native, windows, optimize);
    test_step.dependOn(&native_windows.step);
    const policy_checks = b.step("check-win32-policies", "Compile Win32 policy type identity and expected invalid policy diagnostics without a desktop");
    policy_checks.dependOn(&native_windows.step);
    policy_checks.dependOn(&decorated_transparent.step);

    // layout alone builds for any OS with `none`, and links nothing
    for ([_]std.Build.ResolvedTarget{ linux, b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows }) }) |other| {
        const program = objectWithFabrum(b, b.fmt("layout-only-{t}", .{other.result.os.tag}), "test/compile/layout_only.zig", .none, other, optimize);
        test_step.dependOn(&program.step);
    }
}

/// An object file built from `source`, which imports a `fabrum` built for
/// `platform`.
fn objectWithFabrum(b: *std.Build, name: []const u8, source: []const u8, platform: Platform, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
    const fabrum = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const features: Features = .init(platform, false, false, false, target);
    fabrum.addOptions("fabrum_options", features.options(b));
    features.addSources(b, fabrum);
    addSegmentation(b, fabrum, target, optimize);
    const root = b.createModule(.{
        .root_source_file = b.path(source),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "fabrum", .module = fabrum }},
    });
    // COFF cannot combine the Zig and multiple C++ units into one object.
    // A static archive still checks compilation without needing an entry point.
    if (features.win32) return b.addLibrary(.{ .name = name, .linkage = .static, .root_module = root });
    return b.addObject(.{ .name = name, .root_module = root });
}

/// `zig build bench`: the frame cost of long lists, in `ReleaseFast` whatever
/// `-Doptimize` says, with its own copy of the fabrum module.
fn addBench(b: *std.Build, features: Features, target: std.Build.ResolvedTarget) void {
    const optimize: std.builtin.OptimizeMode = .ReleaseFast;
    const mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    mod.addOptions("fabrum_options", features.options(b));
    features.addSources(b, mod);
    addSegmentation(b, mod, target, optimize);
    const step = b.step("bench", "Measure the frame cost of long lists, virtual lists, rich text, a grid and the accessibility tree (ReleaseFast; add -Dphase_timings=true for phases)");
    // one after the other, so that they do not disturb each other's times
    var previous: ?*std.Build.Step = null;
    inline for (.{ .{ "bench-long-list", "bench/long_list.zig" }, .{ "bench-virtual-list", "bench/virtual_list.zig" }, .{ "bench-rich-list", "bench/rich_list.zig" }, .{ "bench-grid", "bench/grid.zig" }, .{ "bench-accessibility", "bench/accessibility.zig" } }) |bench| {
        const exe = b.addExecutable(.{
            .name = bench[0],
            .root_module = b.createModule(.{
                .root_source_file = b.path(bench[1]),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "fabrum", .module = mod }},
            }),
        });
        const run = b.addRunArtifact(exe);
        run.has_side_effects = true;
        if (previous) |p| run.step.dependOn(p);
        previous = &run.step;
        step.dependOn(&run.step);
    }
}
