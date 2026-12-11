"""Unittest to verify location expansion in rustc flags"""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_doc_test", "rust_library", "rust_test")

def _location_expansion_rustc_flags_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")

    # Because target `rustc_flags` use location macros, the action does
    # not advertise `supports-path-mapping`, so file paths remain at their
    # configuration-specific `ctx.bin_dir` locations.
    base = "@${pwd}/" + env.ctx.bin_dir.path + "/test/unit/location_expansion/"

    # All four forms must be prefixed with @${pwd}/ so that process_wrapper
    # can resolve them to absolute paths at run time. Each form references a
    # distinct generated file so every assertion targets a unique path.
    action.contains_at_least_args([
        env.ctx.bin_dir.path + "/test/unit/location_expansion/mylibrary.rs",
        base + "flag_execpath.data",
        base + "flag_execpaths.data",
        base + "flag_location.data",
        base + "flag_locations.data",
    ])

def _location_expansion_rustc_env_test_impl(env, target):
    action = env.expect.that_target(target).action_named("Rustc")

    # Sanity-check: `$(execpaths ...)` in `rustc_env` is expanded at
    # analysis time and surfaces as a configuration-specific path in
    # the env value. The build-time guard against path-mapping
    # mismatches lives in `mylibrary_env` itself: it pulls the env
    # path in via `include_bytes!(env!("MY_DATA"))`, so any path under
    # `--experimental_output_paths=strip` that doesn't match the
    # sandbox layout fails the build — see the comment in
    # `mylibrary_env.rs`.
    expected = "${pwd}/" + env.ctx.bin_dir.path + "/test/unit/location_expansion/flag_execpaths.data"
    action.env().contains_at_least({
        "MY_DATA": expected,
    })

def _location_expansion_build_script_env_test_impl(env, target):
    action = env.expect.that_target(target).action_named("CargoBuildScriptRun")
    expected = "${pwd}/" + env.ctx.bin_dir.path + "/test/unit/location_expansion/flag_execpaths.data"
    action.env().contains_at_least({
        "MY_DATA": expected,
    })

def _location_expansion_doc_test_env_test_impl(env, target):
    # `rust_doc_test` has no `rustc_env` of its own; the expanded value
    # arrives through `CrateInfo` as a literal output path, which is why
    # the rustdoc actions must not advertise `supports-path-mapping`. That
    # is not visible at analysis time, so the build-time guard is the doc
    # test itself: `mylibrary_env` reads the env path with `include_bytes!`,
    # which fails under `--experimental_output_paths=strip` if an action
    # were mapped. Both the legacy writer and the compiled actions carry it.
    actions = [action for action in target.actions if action.mnemonic.startswith("Rustdoc")]
    env.expect.where(
        detail = "Expected rustdoc actions, got {}".format([a.mnemonic for a in target.actions]),
    ).that_int(len(actions)).is_greater_than(0)
    expected = "${pwd}/" + env.ctx.bin_dir.path + "/test/unit/location_expansion/flag_execpaths.data"
    for action in actions:
        env.expect.that_action(action).env().contains_at_least({
            "MY_DATA": expected,
        })

def _define_test_targets():
    for suffix in ("execpath", "execpaths", "location", "locations"):
        write_file(
            name = "flag_generator_" + suffix,
            out = "flag_" + suffix + ".data",
            content = [
                "--cfg=test_flag",
                "",
            ],
            newline = "unix",
        )

    rust_library(
        name = "mylibrary",
        srcs = ["mylibrary.rs"],
        edition = "2018",
        rustc_flags = [
            "@$(execpath :flag_generator_execpath)",
            "@$(execpaths :flag_generator_execpaths)",
            "@$(location :flag_generator_location)",  # buildifier: disable=make-location
            "@$(locations :flag_generator_locations)",  # buildifier: disable=make-location
        ],
        compile_data = [
            ":flag_generator_execpath",
            ":flag_generator_execpaths",
            ":flag_generator_location",
            ":flag_generator_locations",
        ],
    )

    # A library whose location expansion lives ONLY in `rustc_env` (not
    # in `rustc_flags`). Exercises the path-mapping interaction with
    # rustc_env specifically.
    rust_library(
        name = "mylibrary_env",
        srcs = ["mylibrary_env.rs"],
        edition = "2018",
        rustc_env = {
            "MY_DATA": "$(execpaths :flag_generator_execpaths)",
        },
        compile_data = [
            ":flag_generator_execpaths",
        ],
    )

    # Same shape as `mylibrary_env` but built through `rust_test`, which
    # takes a different `crate_info.rustc_env` code path — see
    # `mytest_env.rs` for the details of why PR #4117 doesn't cover it.
    rust_test(
        name = "mytest_env",
        srcs = ["mytest_env.rs"],
        edition = "2018",
        rustc_env = {
            "MY_DATA": "$(execpaths :flag_generator_execpaths)",
        },
        compile_data = [
            ":flag_generator_execpaths",
        ],
    )

    rust_doc_test(
        name = "mylibrary_env_doc_test",
        crate = ":mylibrary_env",
        # Legacy doctests require directory runfiles on Windows (#1156).
        target_compatible_with = select({
            "@platforms//os:windows": ["@platforms//:incompatible"],
            "//conditions:default": [],
        }),
    )

    cargo_build_script(
        name = "mybuildscript",
        srcs = ["build_script.rs"],
        edition = "2018",
        data = [":flag_generator_execpaths"],
        build_script_env = {
            "MY_DATA": "$(execpaths :flag_generator_execpaths)",
        },
    )

def _location_expansion_rustc_flags_test(name):
    analysis_test(
        name = name,
        impl = _location_expansion_rustc_flags_test_impl,
        target = ":mylibrary",
    )

def _location_expansion_rustc_env_test(name):
    analysis_test(
        name = name,
        impl = _location_expansion_rustc_env_test_impl,
        target = ":mylibrary_env",
    )

def _location_expansion_build_script_env_test(name):
    analysis_test(
        name = name,
        impl = _location_expansion_build_script_env_test_impl,
        target = ":mybuildscript",
    )

def _location_expansion_doc_test_env_test(name):
    analysis_test(
        name = name,
        impl = _location_expansion_doc_test_env_test_impl,
        target = ":mylibrary_env_doc_test",
    )

def location_expansion_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    _define_test_targets()

    test_suite(
        name = name,
        tests = [
            _location_expansion_rustc_flags_test,
            _location_expansion_rustc_env_test,
            _location_expansion_build_script_env_test,
            _location_expansion_doc_test_env_test,
        ],
    )
