const std = @import("std");

pub fn build(builder: *std.Build) void {
    const target = builder.standardTargetOptions(.{});
    const optimize = builder.standardOptimizeOption(.{});

    const window_dependency = builder.dependency("window", .{
        .target = target,
        .optimize = optimize,
    });
    const gfx_dependency = builder.dependency("gfx", .{
        .target = target,
        .optimize = optimize,
    });

    const module = builder.addModule("kumiki", .{
        .root_source_file = builder.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{
                .name = "window",
                .module = window_dependency.module("window"),
            },
            .{
                .name = "gfx",
                .module = gfx_dependency.module("gfx"),
            },
        },
    });

    const unit_tests = builder.addTest(.{
        .root_module = module,
    });
    const run_unit_tests = builder.addRunArtifact(unit_tests);

    const test_step = builder.step("test", "Run unit tests");
    test_step.dependOn(&run_unit_tests.step);

    if (!builder.isRoot()) return;
    const zlinter = builder.lazyImport(@This(), "zlinter") orelse return;

    const lint_step = builder.step("lint", "Run linter");
    lint_step.dependOn(step: {
        var linter = zlinter.builder(builder, .{});
        linter.addPaths(.{
            .include_dirs = &.{builder.path("src")},
            .include_files = &.{
                builder.path("build.zig"),
                builder.path("build.zig.zon"),
            },
        });
        inline for (std.enums.values(zlinter.BuiltinLintRule)) |rule| {
            if (rule == .declaration_naming) {
                linter.addRule(.{ .builtin = rule }, .{
                    .decl_name_min_len = .off,
                });
            } else if (rule == .field_naming) {
                linter.addRule(.{ .builtin = rule }, .{
                    .error_field_min_len = .off,
                    .enum_field_min_len = .off,
                    .struct_field_min_len = .off,
                    .union_field_min_len = .off,
                });
            } else if (rule == .require_braces) {
                linter.addRule(.{ .builtin = rule }, .{
                    .if_statement = .off,
                    .for_statement = .off,
                    .catch_statement = .off,
                });
            } else if (rule == .require_doc_comment) {
                linter.addRule(.{ .builtin = rule }, .{
                    .public_severity = .off,
                });
            } else {
                linter.addRule(.{ .builtin = rule }, .{});
            }
        }

        break :step linter.build();
    });
}
