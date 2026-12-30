const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Library
    const mod = b.addModule("libslsk", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const test_step = b.step("test", "Run all tests");

    // Library tests
    const lib_tests = b.addTest(.{
        .root_module = mod,
    });

    const run_lib_tests = b.addRunArtifact(lib_tests);

    test_step.dependOn(&run_lib_tests.step);

    // Example client
    const client = b.addExecutable(.{
        .name = "slsk",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/client.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "libslsk", .module = mod },
            },
        }),
    });

    // Client tests
    const client_tests = b.addTest(.{
        .root_module = client.root_module,
    });

    const run_client_tests = b.addRunArtifact(client_tests);
    test_step.dependOn(&run_client_tests.step);

    // Build client
    const install_client = b.addInstallArtifact(client, .{});

    b.step("client", "Build the example client")
        .dependOn(&install_client.step);

    // Run client
    const run_client = b.addRunArtifact(client);
    run_client.addPassthruArgs();

    b.step("run", "Run the example client")
        .dependOn(&run_client.step);
}
