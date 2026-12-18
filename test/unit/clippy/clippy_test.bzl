"""Unittest to verify properties of clippy rules"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//rust:defs.bzl", "rust_clippy_aspect")
load("//test/unit:common.bzl", "assert_argv_contains", "assert_argv_contains_prefix_suffix")

def _find_clippy_action(actions):
    for action in actions:
        if action.mnemonic == "Clippy":
            return action
    fail("Failed to find Clippy action")

def _clippy_aspect_action_has_flag_impl(ctx, flags, *, prefix_suffix_flags = []):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    clippy_action = _find_clippy_action(target.actions)

    # Ensure each flag is present in the clippy action
    for flag in flags:
        assert_argv_contains(
            env,
            clippy_action,
            flag,
        )
    for (prefix, suffix) in prefix_suffix_flags:
        assert_argv_contains_prefix_suffix(env, clippy_action, prefix, suffix)

    clippy_checks = target[OutputGroupInfo].clippy_checks.to_list()
    if len(clippy_checks) != 1:
        fail("clippy_checks is only expected to contain 1 file")

    # Ensure the arguments to generate the marker file are present in
    # the clippy action. Under `--experimental_output_paths=strip`,
    # Bazel rewrites `File`-typed argv entries to the mapped
    # `bazel-out/cfg/bin/...` prefix because the action advertises
    # `supports-path-mapping`.
    expected_short_path = clippy_checks[0].short_path.lstrip("./")
    found = False
    for idx in range(len(clippy_action.argv) - 1):
        if (
            clippy_action.argv[idx] == "--touch-file" and
            clippy_action.argv[idx + 1].startswith("bazel-out/") and
            clippy_action.argv[idx + 1].endswith(expected_short_path)
        ):
            found = True
            break
    asserts.true(
        env,
        found,
        "Expected `--touch-file bazel-out/cfg/bin/<...>{}` in {}".format(expected_short_path, clippy_action.argv),
    )

    return analysistest.end(env)

def _binary_clippy_aspect_action_has_warnings_flag_test_impl(ctx):
    return _clippy_aspect_action_has_flag_impl(
        ctx,
        ["-Dwarnings"],
    )

def _library_clippy_aspect_action_has_warnings_flag_test_impl(ctx):
    return _clippy_aspect_action_has_flag_impl(
        ctx,
        ["-Dwarnings"],
    )

def _test_clippy_aspect_action_has_warnings_flag_test_impl(ctx):
    return _clippy_aspect_action_has_flag_impl(
        ctx,
        [
            "-Dwarnings",
            "--test",
        ],
    )

_CLIPPY_EXPLICIT_FLAGS = [
    "-Dwarnings",
    "-A",
    "clippy::needless_return",
]

_CLIPPY_INDIVIDUALLY_ADDED_EXPLICIT_FLAGS = [
    "-A",
    "clippy::new_without_default",
    "-A",
    "clippy::needless_range_loop",
]

def _clippy_aspect_with_explicit_flags_test_impl(ctx):
    return _clippy_aspect_action_has_flag_impl(
        ctx,
        _CLIPPY_EXPLICIT_FLAGS + _CLIPPY_INDIVIDUALLY_ADDED_EXPLICIT_FLAGS,
    )

def _clippy_aspect_uses_dep_metadata_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    clippy_action = _find_clippy_action(target.actions)
    names = [f.basename for f in clippy_action.inputs.to_list()]
    asserts.true(
        env,
        any([n.startswith("libok_library-") and n.endswith(".rmeta") for n in names]),
        "Expected the dependency's .rmeta in the clippy inputs: {}".format(names),
    )
    asserts.false(
        env,
        any([n.startswith("libok_library-") and n.endswith(".rlib") for n in names]),
        "Expected no dependency .rlib in the clippy inputs: {}".format(names),
    )

    return analysistest.end(env)

def _clippy_aspect_writes_own_rmeta_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    # Without a sandbox the `.rmeta` of the metadata action is already there, read-only.
    clippy_action = _find_clippy_action(target.actions)
    metadata = [a for a in target.actions if a.mnemonic == "RustcMetadata"][0].outputs.to_list()
    emitted = [a for a in clippy_action.argv if a.startswith("--emit=metadata=")]
    asserts.equals(env, 1, len(emitted))
    asserts.true(env, "/_clippy_rmeta/" in emitted[0], "Expected clippy to emit its own .rmeta: {}".format(emitted))
    asserts.equals(env, [], [f for f in clippy_action.outputs.to_list() if f in metadata])
    asserts.false(
        env,
        any([emitted[0].endswith("=" + f.path) for f in metadata]),
        "Expected clippy not to write the .rmeta of the metadata action: {}".format(emitted),
    )

    return analysistest.end(env)

def make_clippy_aspect_unittest(impl, **kwargs):
    return analysistest.make(
        impl,
        extra_target_under_test_aspects = [rust_clippy_aspect],
        **kwargs
    )

binary_clippy_aspect_action_has_warnings_flag_test = make_clippy_aspect_unittest(_binary_clippy_aspect_action_has_warnings_flag_test_impl)
library_clippy_aspect_action_has_warnings_flag_test = make_clippy_aspect_unittest(_library_clippy_aspect_action_has_warnings_flag_test_impl)
test_clippy_aspect_action_has_warnings_flag_test = make_clippy_aspect_unittest(_test_clippy_aspect_action_has_warnings_flag_test_impl)
clippy_aspect_with_explicit_flags_test = make_clippy_aspect_unittest(
    _clippy_aspect_with_explicit_flags_test_impl,
    config_settings = {
        str(Label("//rust/settings:clippy_flag")): _CLIPPY_INDIVIDUALLY_ADDED_EXPLICIT_FLAGS,
        str(Label("//rust/settings:clippy_flags")): _CLIPPY_EXPLICIT_FLAGS,
    },
)

clippy_aspect_uses_dep_metadata_test = make_clippy_aspect_unittest(
    _clippy_aspect_uses_dep_metadata_test_impl,
    config_settings = {
        str(Label("//rust/settings:pipelined_compilation")): True,
    },
)

clippy_aspect_writes_own_rmeta_test = make_clippy_aspect_unittest(
    _clippy_aspect_writes_own_rmeta_test_impl,
    config_settings = {
        str(Label("//rust/settings:pipelined_compilation")): True,
    },
)

clippy_aspect_without_clippy_error_format_test = make_clippy_aspect_unittest(
    lambda ctx: _clippy_aspect_action_has_flag_impl(
        ctx,
        ["--error-format=short"],
    ),
    config_settings = {
        str(Label("//rust/settings:error_format")): "short",
        str(Label("//rust/settings:clippy_error_format")): "json",
        str(Label("//rust/settings:incompatible_change_clippy_error_format")): False,
    },
)

clippy_aspect_with_clippy_error_format_test = make_clippy_aspect_unittest(
    lambda ctx: _clippy_aspect_action_has_flag_impl(
        ctx,
        ["--error-format=json"],
    ),
    config_settings = {
        str(Label("//rust/settings:error_format")): "short",
        str(Label("//rust/settings:clippy_error_format")): "json",
        str(Label("//rust/settings:incompatible_change_clippy_error_format")): True,
    },
)

clippy_aspect_with_output_diagnostics_test = make_clippy_aspect_unittest(
    lambda ctx: _clippy_aspect_action_has_flag_impl(
        ctx,
        ["--error-format=json", "--output-file"],
        prefix_suffix_flags = [("", "/ok_library.clippy.diagnostics")],
    ),
    config_settings = {
        str(Label("//rust/settings:clippy_output_diagnostics")): True,
    },
)

def clippy_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): Name of the macro.
    """

    binary_clippy_aspect_action_has_warnings_flag_test(
        name = "binary_clippy_aspect_action_has_warnings_flag_test",
        target_under_test = Label("//test/clippy:ok_binary"),
    )
    library_clippy_aspect_action_has_warnings_flag_test(
        name = "library_clippy_aspect_action_has_warnings_flag_test",
        target_under_test = Label("//test/clippy:ok_library"),
    )
    test_clippy_aspect_action_has_warnings_flag_test(
        name = "test_clippy_aspect_action_has_warnings_flag_test",
        target_under_test = Label("//test/clippy:ok_test"),
    )

    clippy_aspect_with_explicit_flags_test(
        name = "binary_clippy_aspect_with_explicit_flags_test",
        target_under_test = Label("//test/clippy:ok_binary"),
    )
    clippy_aspect_with_explicit_flags_test(
        name = "library_clippy_aspect_with_explicit_flags_test",
        target_under_test = Label("//test/clippy:ok_library"),
    )
    clippy_aspect_with_explicit_flags_test(
        name = "test_clippy_aspect_with_explicit_flags_test",
        target_under_test = Label("//test/clippy:ok_test"),
    )

    clippy_aspect_without_clippy_error_format_test(
        name = "clippy_aspect_without_clippy_error_format_test",
        target_under_test = Label("//test/clippy:ok_library"),
    )
    clippy_aspect_with_clippy_error_format_test(
        name = "clippy_aspect_with_clippy_error_format_test",
        target_under_test = Label("//test/clippy:ok_library"),
    )

    clippy_aspect_with_output_diagnostics_test(
        name = "clippy_aspect_with_output_diagnostics_test",
        target_under_test = Label("//test/clippy:ok_library"),
    )

    clippy_aspect_uses_dep_metadata_test(
        name = "clippy_aspect_uses_dep_metadata_test",
        target_under_test = Label("//test/clippy:ok_binary_with_dep"),
    )

    clippy_aspect_writes_own_rmeta_test(
        name = "clippy_aspect_writes_own_rmeta_test",
        target_under_test = Label("//test/clippy:ok_library"),
    )

    native.test_suite(
        name = name,
        tests = [
            ":binary_clippy_aspect_action_has_warnings_flag_test",
            ":library_clippy_aspect_action_has_warnings_flag_test",
            ":test_clippy_aspect_action_has_warnings_flag_test",
            ":binary_clippy_aspect_with_explicit_flags_test",
            ":library_clippy_aspect_with_explicit_flags_test",
            ":test_clippy_aspect_with_explicit_flags_test",
            ":clippy_aspect_without_clippy_error_format_test",
            ":clippy_aspect_with_clippy_error_format_test",
            ":clippy_aspect_with_output_diagnostics_test",
            ":clippy_aspect_uses_dep_metadata_test",
            ":clippy_aspect_writes_own_rmeta_test",
        ],
    )
