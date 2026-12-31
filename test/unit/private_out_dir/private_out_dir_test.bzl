"""Analysis tests for the `--out-dir` of rustc actions.

rustc names its temporaries (`*.rcgu.o` and friends) after the crate and writes
them into `--out-dir`. Crates with the same name in one package must not share
that directory, or unsandboxed actions delete each other's temporaries.
"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:util.bzl", "util")
load("//rust:defs.bzl", "rust_binary", "rust_library")
load("//test/unit:common.bzl", "get_bin_dir_from_action")

def _action(target, mnemonic):
    return [action for action in target.actions if action.mnemonic == mnemonic][0]

def _output(target):
    executable = target[DefaultInfo].files_to_run.executable
    return executable or [f for f in target[DefaultInfo].files.to_list() if f.extension == "rlib"][0]

def _out_dirs(action):
    return [arg[len("--out-dir="):] for arg in action.argv if arg.startswith("--out-dir=")]

def _argv_dirname(action, file):
    """`file.dirname` as it appears in `action.argv`, also under path mapping."""
    return "{}/{}".format(get_bin_dir_from_action(action), file.short_path.rpartition("/")[0])

def _expect_private_out_dir(env, target):
    """Checks that `target`'s `Rustc` action links to its output and has a private `--out-dir`.

    Returns:
        str: The action's `--out-dir`.
    """
    action = _action(target, "Rustc")
    output = _output(target)
    env.expect.that_collection(action.argv).contains("--emit=link={}/{}".format(_argv_dirname(action, output), output.basename))
    env.expect.that_collection(_out_dirs(action)).has_size(1)
    parent, _, leaf = _out_dirs(action)[0].rpartition("/")

    # Directly under the output root and named after a hash, so neither the
    # package path nor a long or nested target name pushes rustc's temporaries
    # past `MAX_PATH` on Windows.
    env.expect.that_str(parent).equals(get_bin_dir_from_action(action) + "/_rustc")
    env.expect.that_bool(leaf.isdigit()).equals(True)
    return _out_dirs(action)[0]

def _same_crate_name_test_impl(env, targets):
    out_dirs = [
        _expect_private_out_dir(env, target)
        for target in [targets.bin_a, targets.bin_b, targets.lib, targets.nested_bin]
    ]

    bin_a_action = _action(targets.bin_a, "Rustc")
    env.expect.that_collection(bin_a_action.argv).contains(
        "--emit=dep-info={}/same_name.d".format(_argv_dirname(bin_a_action, _output(targets.bin_a))),
    )
    env.expect.that_collection(out_dirs).contains_exactly({out_dir: None for out_dir in out_dirs}.keys())

def _same_crate_name_test(name):
    util.helper_target(
        rust_binary,
        name = name + "_bin_a",
        srcs = ["main.rs"],
        crate_name = "same_name",
        edition = "2021",
    )
    util.helper_target(
        rust_binary,
        name = name + "_bin_b",
        srcs = ["main.rs"],
        crate_name = "same_name",
        edition = "2021",
    )
    util.helper_target(
        rust_library,
        name = name + "_lib",
        srcs = ["lib.rs"],
        crate_name = "same_name",
        edition = "2021",
    )

    # A `/` in the name puts the output in a subdirectory of the package.
    util.helper_target(
        rust_binary,
        name = name + "_nested/bin",
        srcs = ["main.rs"],
        crate_name = "same_name",
        edition = "2021",
    )

    analysis_test(
        name = name,
        targets = {
            "bin_a": name + "_bin_a",
            "bin_b": name + "_bin_b",
            "lib": name + "_lib",
            "nested_bin": name + "_nested/bin",
        },
        impl = _same_crate_name_test_impl,
    )

def _pipelined_metadata_test_impl(env, target):
    rlib = _output(target)
    rustc = _action(target, "Rustc")
    env.expect.that_collection(_out_dirs(rustc)).has_size(1)
    env.expect.that_str(_out_dirs(rustc)[0].rpartition("/")[0]).equals(get_bin_dir_from_action(rustc) + "/_rustc")

    # The metadata action writes its `.rmeta` into `--out-dir` by name.
    metadata = _action(target, "RustcMetadata")
    env.expect.that_collection(_out_dirs(metadata)).contains_exactly([_argv_dirname(metadata, rlib)])

def _pipelined_metadata_test(name):
    util.helper_target(
        rust_library,
        name = name + "_lib",
        srcs = ["lib.rs"],
        edition = "2021",
    )

    analysis_test(
        name = name,
        target = name + "_lib",
        impl = _pipelined_metadata_test_impl,
        config_settings = {
            str(Label("//rust/settings:pipelined_compilation")): True,
        },
    )

def private_out_dir_test_suite(name):
    """Analysis tests for the `--out-dir` of rustc actions.

    Args:
        name: the test suite name
    """
    test_suite(
        name = name,
        tests = [
            _pipelined_metadata_test,
            _same_crate_name_test,
        ],
    )
