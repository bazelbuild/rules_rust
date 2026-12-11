"""Unittest to verify location expansion in rustc flags"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//cargo:defs.bzl", "cargo_build_script")
load("//rust:defs.bzl", "rust_doc_test", "rust_library", "rust_test")
load("//test/unit:common.bzl", "assert_action_mnemonic", "assert_argv_contains", "assert_env_value")

def _find_action(tut, mnemonic):
    for action in tut.actions:
        if action.mnemonic == mnemonic:
            return action
    return None

def _location_expansion_rustc_flags_test(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = tut.actions[1]
    assert_action_mnemonic(env, action, "Rustc")

    # Because target `rustc_flags` use location macros, the action does
    # not advertise `supports-path-mapping`, so file paths remain at their
    # configuration-specific `ctx.bin_dir` locations.
    assert_argv_contains(env, action, ctx.bin_dir.path + "/test/unit/location_expansion/mylibrary.rs")

    # All four forms must be prefixed with @${pwd}/ so that process_wrapper
    # can resolve them to absolute paths at run time. Each form references a
    # distinct generated file so every assertion targets a unique path.
    base = "@${pwd}/" + ctx.bin_dir.path + "/test/unit/location_expansion/"
    assert_argv_contains(env, action, base + "flag_execpath.data")
    assert_argv_contains(env, action, base + "flag_execpaths.data")
    assert_argv_contains(env, action, base + "flag_location.data")
    assert_argv_contains(env, action, base + "flag_locations.data")
    return analysistest.end(env)

location_expansion_rustc_flags_test = analysistest.make(_location_expansion_rustc_flags_test)

def _location_expansion_rustc_env_test(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = _find_action(tut, "Rustc")
    if not action:
        fail("No Rustc action found")

    # Sanity-check: `$(execpaths ...)` in `rustc_env` is expanded at
    # analysis time and surfaces as a configuration-specific path in
    # the env value. The build-time guard against path-mapping
    # mismatches lives in `mylibrary_env` itself: it pulls the env
    # path in via `include_bytes!(env!("MY_DATA"))`, so any path under
    # `--experimental_output_paths=strip` that doesn't match the
    # sandbox layout fails the build — see the comment in
    # `mylibrary_env.rs`.
    expected = "${pwd}/" + ctx.bin_dir.path + "/test/unit/location_expansion/flag_execpaths.data"
    assert_env_value(env, action, "MY_DATA", expected)
    return analysistest.end(env)

location_expansion_rustc_env_test = analysistest.make(_location_expansion_rustc_env_test)

def _location_expansion_path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = _find_action(tut, "Rustc")
    if not action:
        fail("No Rustc action found")

    # Under `--experimental_output_paths=strip`, Bazel rewrites the `File`s in a
    # path mapped action's argv to `bazel-out/cfg/bin/...`. Analysis tests can't
    # transition on `--experimental_*` options, so this only checks mapping when
    # the build itself uses strip, as the path mapping CI jobs do.
    mapped = any([arg.startswith("bazel-out/cfg/bin/") or "=bazel-out/cfg/bin/" in arg for arg in action.argv])
    expected = ctx.attr.path_mapped and ctx.attr.output_paths_strip
    asserts.equals(env, expected, mapped, "Path mapped argv: {}".format(action.argv))
    return analysistest.end(env)

_location_expansion_path_mapping_test = analysistest.make(
    _location_expansion_path_mapping_test_impl,
    attrs = {
        "output_paths_strip": attr.bool(mandatory = True),
        "path_mapped": attr.bool(mandatory = True),
    },
)

def location_expansion_path_mapping_test(name, **kwargs):
    _location_expansion_path_mapping_test(
        name = name,
        output_paths_strip = select({
            ":output_paths_strip": True,
            "//conditions:default": False,
        }),
        **kwargs
    )

def _location_expansion_build_script_env_test(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    action = _find_action(tut, "CargoBuildScriptRun")
    expected = "${pwd}/" + ctx.bin_dir.path + "/test/unit/location_expansion/flag_execpaths.data"
    assert_env_value(env, action, "MY_DATA", expected)
    return analysistest.end(env)

location_expansion_build_script_env_test = analysistest.make(_location_expansion_build_script_env_test)

def _location_expansion_doc_test_env_test(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    # `rust_doc_test` has no `rustc_env` of its own; the expanded value
    # arrives through `CrateInfo` as a literal output path, which is why
    # the rustdoc actions must not advertise `supports-path-mapping`. That
    # is not visible at analysis time, so the build-time guard is the doc
    # test itself: `mylibrary_env` reads the env path with `include_bytes!`,
    # which fails under `--experimental_output_paths=strip` if an action
    # were mapped. Both the legacy writer and the compiled actions carry it.
    actions = [action for action in tut.actions if action.mnemonic.startswith("Rustdoc")]
    asserts.true(env, len(actions) > 0, "Expected rustdoc actions, got {}".format([a.mnemonic for a in tut.actions]))
    expected = "${pwd}/" + ctx.bin_dir.path + "/test/unit/location_expansion/flag_execpaths.data"
    for action in actions:
        assert_env_value(env, action, "MY_DATA", expected)
    return analysistest.end(env)

location_expansion_doc_test_env_test = analysistest.make(_location_expansion_doc_test_env_test)

def _location_expansion_test():
    native.config_setting(
        name = "output_paths_strip",
        values = {"experimental_output_paths": "strip"},
    )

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

    # Location expansion to a checked-in file, in both `rustc_flags` and
    # `rustc_env`, which doesn't need to turn path mapping off.
    rust_library(
        name = "mylibrary_source",
        srcs = ["mylibrary_source.rs"],
        edition = "2018",
        rustc_flags = ["@$(execpath source_flags.txt)"],
        rustc_env = {
            "MY_SOURCE": "$(execpath source_flags.txt)",
        },
        compile_data = ["source_flags.txt"],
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

    location_expansion_rustc_flags_test(
        name = "location_expansion_rustc_flags_test",
        target_under_test = ":mylibrary",
    )

    location_expansion_rustc_env_test(
        name = "location_expansion_rustc_env_test",
        target_under_test = ":mylibrary_env",
    )

    # Location expansion to a source file gives the same path in every
    # configuration, so the action stays path mapped. Expansion to a generated
    # file doesn't.
    location_expansion_path_mapping_test(
        name = "location_expansion_source_path_mapping_test",
        path_mapped = True,
        target_under_test = ":mylibrary_source",
    )

    location_expansion_path_mapping_test(
        name = "location_expansion_rustc_flags_path_mapping_test",
        path_mapped = False,
        target_under_test = ":mylibrary",
    )

    location_expansion_path_mapping_test(
        name = "location_expansion_rustc_env_path_mapping_test",
        path_mapped = False,
        target_under_test = ":mylibrary_env",
    )

    location_expansion_build_script_env_test(
        name = "location_expansion_build_script_env_test",
        target_under_test = ":mybuildscript",
    )

    location_expansion_doc_test_env_test(
        name = "location_expansion_doc_test_env_test",
        target_under_test = ":mylibrary_env_doc_test",
    )

def location_expansion_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name: Name of the macro.
    """
    _location_expansion_test()

    native.test_suite(
        name = name,
        tests = [
            ":location_expansion_rustc_flags_test",
            ":location_expansion_rustc_env_test",
            ":location_expansion_source_path_mapping_test",
            ":location_expansion_rustc_flags_path_mapping_test",
            ":location_expansion_rustc_env_path_mapping_test",
            ":location_expansion_build_script_env_test",
            ":location_expansion_doc_test_env_test",
        ],
    )
