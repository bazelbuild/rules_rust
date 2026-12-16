"""SDK runtime library regressions for issue #4298."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")

def _runtime_libraries_impl(env, target):
    env.expect.that_collection(
        [file.basename for file in target[DefaultInfo].files.to_list()],
    ).contains_exactly(env.ctx.attr.expected)

def llvm_runtime_libraries_test(*, name, library, expected):
    """Tests that a library target provides the expected runtime library basenames.

    Args:
        name: Name of the test target.
        library: Target under test whose DefaultInfo files are checked.
        expected: Expected file basenames.
    """
    analysis_test(
        name = name,
        impl = _runtime_libraries_impl,
        target = library,
        attrs = {
            "expected": attr.string_list(),
        },
        attr_values = {
            "expected": expected,
        },
    )
