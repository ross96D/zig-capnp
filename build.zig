const std = @import("std");

// Although this function looks imperative, note that its job is to
// declaratively construct a build graph that will be executed by an external
// runner.
pub fn build(b: *std.Build) void {
    // Standard target options allows the person running `zig build` to choose
    // what target to build for. Here we do not override the defaults, which
    // means any target is allowed, and the default is native. Other options
    // for restricting supported target set are available.
    const target = b.standardTargetOptions(.{});

    // Standard optimization options allow the person running `zig build` to select
    // between Debug, ReleaseSafe, ReleaseFast, and ReleaseSmall. Here we do not
    // set a preferred release mode, allowing the user to decide how to optimize.
    const optimize = b.standardOptimizeOption(.{});
    const capnp_mod = b.addModule("capnp", .{
        .target = target,
        .optimize = optimize,
        // In this case the main source file is merely a path, however, in more
        // complicated build scripts, this could be a generated file.
        .root_source_file = b.path("src/capnp.zig"),
    });

    const point_example_mod = b.addModule("point", .{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("examples/common/generated/point.zig"),
        .imports = &.{
            .{ .name = "capnp", .module = capnp_mod },
        },
    });

    const capnp_rpc_mod = b.addModule("capnp_rpc", .{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("src/rpc/mod.zig"),
        .imports = &.{
            .{ .name = "capnp", .module = capnp_mod },
        },
    });

    const lib = b.addLibrary(.{
        .linkage = .static,
        .name = "zig-capnp",
        .root_module = capnp_mod,
    });

    // This declares intent for the library to be installed into the standard
    // location when the user invokes the "install" step (the default step when
    // running `zig build`).
    b.installArtifact(lib);

    const compiler_mod = b.addModule("capnpc", .{
        .target = target,
        .optimize = optimize,
        // In this case the main source file is merely a path, however, in more
        // complicated build scripts, this could be a generated file.
        .root_source_file = b.path("src/refactor.zig"),
        .imports = &.{
            .{ .name = "capnp", .module = capnp_mod },
        },
    });

    const compiler_exe = b.addExecutable(.{
        .name = "capnpc-zig",
        // In this case the main source file is merely a path, however, in more
        // complicated build scripts, this could be a generated file.
        .root_module = compiler_mod,
    });

    b.installArtifact(compiler_exe);

    const codegen_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("capnp-tests/codegen.zig"),
        .imports = &.{
            .{ .name = "capnp", .module = capnp_mod },
            .{ .name = "capnp_rpc", .module = capnp_rpc_mod },
        },
    });

    const codegen_tests_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("src/codegen_tests.zig"),
        .imports = &.{
            .{ .name = "capnp", .module = capnp_mod },
            .{ .name = "capnp_rpc", .module = capnp_rpc_mod },
            .{ .name = "capnpc", .module = compiler_mod },
            .{ .name = "codegen", .module = codegen_mod },
        },
    });

    const capnp_test_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("src/capnp_tests.zig"),
        .imports = &.{
            .{ .name = "capnp", .module = capnp_mod },
            .{ .name = "capnpc", .module = compiler_mod },
        },
    });

    const rpc_tests_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("src/rpc/rpc_tests.zig"),
        .imports = &.{
            .{ .name = "capnp", .module = capnp_mod },
        },
    });

    // Creates a step for unit testing. This only builds the test executable
    // but does not run it.
    const main_tests = b.addTest(.{
        .root_module = capnp_mod,
        .test_runner = .{
            .mode = .simple,
            .path = b.path("test_runner.zig"),
        },
    });

    const run_main_tests = b.addRunArtifact(main_tests);
    _ = run_main_tests;

    const compiler_tests = b.addTest(.{
        .root_module = compiler_mod,
        .test_runner = .{
            .mode = .simple,
            .path = b.path("test_runner.zig"),
        },
    });

    const run_compiler_tests = b.addRunArtifact(compiler_tests);
    _ = run_compiler_tests;

    const codegen_tests = b.addTest(.{
        .root_module = codegen_tests_mod,
        .test_runner = .{
            .mode = .simple,
            .path = b.path("test_runner.zig"),
        },
    });

    // The generated modules imported by capnp-tests/codegen.zig are not
    // checked into the repository. Generate only the missing artifacts before
    // compiling the codegen tests, and leave existing artifacts untouched.
    const generate_codegen = b.addSystemCommand(&.{ "bash", "codegen_zig.bash" });
    generate_codegen.addArtifactArg(compiler_exe);
    generate_codegen.setCwd(b.path("."));
    codegen_tests.step.dependOn(&generate_codegen.step);
    compiler_tests.step.dependOn(&generate_codegen.step);

    const run_codegen_tests = b.addRunArtifact(codegen_tests);
    _ = run_codegen_tests;

    const capnp_test = b.addTest(.{
        .root_module = capnp_test_mod,
        .test_runner = .{
            .mode = .simple,
            .path = b.path("test_runner.zig"),
        },
    });

    const run_capnp_test = b.addRunArtifact(capnp_test);
    _ = run_capnp_test;

    const rpc_tests = b.addTest(.{
        .root_module = rpc_tests_mod,
        .test_runner = .{
            .mode = .simple,
            .path = b.path("test_runner.zig"),
        },
    });

    const run_rpc_tests = b.addRunArtifact(rpc_tests);

    // ConnectionV2's tests are built but never run by `zig build test`, so that
    // the resulting binary can be loaded into a debugger:
    //
    //     zig build test-connection-v2
    //     raddbugger zig-out/bin/connection-v2-tests
    //
    // The module is rooted at src/rpc/tests/, which means that file may only
    // import files below that directory.
    const connection_v2_tests_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("src/rpc/rpc_tests.zig"),
        .strip = false,
        .imports = &.{
            .{ .name = "capnp", .module = capnp_mod },
        },
    });

    const connection_v2_tests = b.addTest(.{
        .name = "connection-v2-tests",
        .root_module = connection_v2_tests_mod,
        .test_runner = .{
            .mode = .simple,
            .path = b.path("test_runner.zig"),
        },
        .use_llvm = true,
    });

    const install_connection_v2_tests = b.addInstallBinFile(
        connection_v2_tests.getEmittedBin(),
        "connection-v2-tests",
    );

    const build_connection_v2_tests_step = b.step(
        "test-connection-v2",
        "Build the ConnectionV2 test binary without running it (for debuggers)",
    );
    build_connection_v2_tests_step.dependOn(&install_connection_v2_tests.step);

    const bench_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .root_source_file = b.path("src/bench/rpc.zig"),
        .imports = &.{
            .{ .name = "capnp", .module = capnp_mod },
            .{ .name = "capnp_rpc", .module = capnp_rpc_mod },
        },
    });

    const rpc_bench = b.addExecutable(.{
        .name = "rpc-bench",
        .root_module = bench_mod,
    });

    const run_rpc_bench = b.addRunArtifact(rpc_bench);
    const bench_step = b.step("bench", "Run RPC benchmarks");
    bench_step.dependOn(&run_rpc_bench.step);

    const example_build_message = b.addExecutable(.{
        .name = "example-build-message",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path("examples/build-message/main.zig"),
            .imports = &.{
                .{ .name = "capnp", .module = capnp_mod },
                .{ .name = "point", .module = point_example_mod },
            },
        }),
    });

    const example_packed_message = b.addExecutable(.{
        .name = "example-packed-message",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path("examples/packed-message/main.zig"),
            .imports = &.{
                .{ .name = "capnp", .module = capnp_mod },
                .{ .name = "point", .module = point_example_mod },
            },
        }),
    });

    const example_lists = b.addExecutable(.{
        .name = "example-point-list",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path("examples/point-list/main.zig"),
            .imports = &.{
                .{ .name = "capnp", .module = capnp_mod },
                .{ .name = "point", .module = point_example_mod },
            },
        }),
    });

    const example_rpc = b.addExecutable(.{
        .name = "example-rpc-echo",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path("examples/in-process-rpc-echo/main.zig"),
            .imports = &.{
                .{ .name = "capnp", .module = capnp_mod },
                .{ .name = "capnp_rpc", .module = capnp_rpc_mod },
            },
        }),
    });

    const example_rpc_pipeline = b.addExecutable(.{
        .name = "example-rpc-pipeline",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path("examples/rpc-pipeline/main_in_process.zig"),
            .imports = &.{
                .{ .name = "capnp", .module = capnp_mod },
                .{ .name = "capnp_rpc", .module = capnp_rpc_mod },
            },
        }),
    });

    const example_rpc_pipeline_client = b.addExecutable(.{
        .name = "example-rpc-pipeline-client",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path("examples/rpc-pipeline/main_client.zig"),
            .imports = &.{
                .{ .name = "capnp", .module = capnp_mod },
                .{ .name = "capnp_rpc", .module = capnp_rpc_mod },
            },
        }),
    });

    b.installArtifact(example_rpc_pipeline_client);
    const run_example_rpc_pipeline_client = b.addRunArtifact(example_rpc_pipeline_client);
    const run_rpc_pipeline_client_step = b.step("run-example-rpc-client", "Run the RPC pipeline client");
    run_rpc_pipeline_client_step.dependOn(&run_example_rpc_pipeline_client.step);

    const example_rpc_pipeline_server = b.addExecutable(.{
        .name = "example-rpc-pipeline-server",
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path("examples/rpc-pipeline/main_server.zig"),
            .imports = &.{
                .{ .name = "capnp", .module = capnp_mod },
                .{ .name = "capnp_rpc", .module = capnp_rpc_mod },
            },
        }),
    });

    b.installArtifact(example_rpc_pipeline_server);
    const run_example_rpc_pipeline_server = b.addRunArtifact(example_rpc_pipeline_server);
    const run_rpc_pipeline_server_step = b.step("run-example-rpc-server", "Run the RPC pipeline server");
    run_rpc_pipeline_server_step.dependOn(&run_example_rpc_pipeline_server.step);

    const examples_step = b.step("examples", "Build the example programs");
    examples_step.dependOn(&example_build_message.step);
    examples_step.dependOn(&example_packed_message.step);
    examples_step.dependOn(&example_lists.step);
    examples_step.dependOn(&example_rpc.step);
    examples_step.dependOn(&example_rpc_pipeline.step);
    examples_step.dependOn(&example_rpc_pipeline_client.step);
    examples_step.dependOn(&example_rpc_pipeline_server.step);

    const run_example_build_message = b.addRunArtifact(example_build_message);
    const run_build_message_step = b.step("run-example-build-message", "Run the build-message example");
    run_build_message_step.dependOn(&run_example_build_message.step);

    const run_example_packed_message = b.addRunArtifact(example_packed_message);
    const run_packed_message_step = b.step("run-example-packed-message", "Run the packed-message example");
    run_packed_message_step.dependOn(&run_example_packed_message.step);

    const run_example_lists = b.addRunArtifact(example_lists);
    const run_lists_step = b.step("run-example-point-list", "Run the point-list example");
    run_lists_step.dependOn(&run_example_lists.step);

    const run_example_rpc = b.addRunArtifact(example_rpc);
    const run_rpc_step = b.step("run-example-rpc-echo", "Run the RPC echo example");
    run_rpc_step.dependOn(&run_example_rpc.step);

    const run_example_rpc_pipeline = b.addRunArtifact(example_rpc_pipeline);
    const run_rpc_pipeline_step = b.step("run-example-rpc-pipeline", "Run the RPC pipeline example");
    run_rpc_pipeline_step.dependOn(&run_example_rpc_pipeline.step);

    // v2 runtime and codegen tests. These files import capnp_v2.zig and
    // schema_v2.zig directly, so they can be built without switching the main
    // `capnp` module away from capnp.zig.
    const capnp_v2_test = b.addTest(.{
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path("src/capnp_test_v2.zig"),
        }),
        .test_runner = .{
            .mode = .simple,
            .path = b.path("test_runner.zig"),
        },
    });
    const run_capnp_v2_test = b.addRunArtifact(capnp_v2_test);

    const compile_v2_test = b.addTest(.{
        .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .root_source_file = b.path("src/compile.zig"),
        }),
        .test_runner = .{
            .mode = .simple,
            .path = b.path("test_runner.zig"),
        },
    });
    const run_compile_v2_test = b.addRunArtifact(compile_v2_test);

    const test_v2_step = b.step("test-v2", "Run capnp_v2 runtime and codegen tests");
    test_v2_step.dependOn(&run_capnp_v2_test.step);
    test_v2_step.dependOn(&run_compile_v2_test.step);

    // This creates a build step. It will be visible in the `zig build --help` menu,
    // and can be selected like this: `zig build test`
    // This will evaluate the `test` step rather than the default, which is "install".
    const test_step = b.step("test", "Run library and codegen tests");
    // test_step.dependOn(&run_main_tests.step);
    // test_step.dependOn(&run_compiler_tests.step);
    // test_step.dependOn(&run_codegen_tests.step);
    // test_step.dependOn(&run_capnp_test.step);
    test_step.dependOn(&run_rpc_tests.step);
}
