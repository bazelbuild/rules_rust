"""The standard library of a toolchain is fetched from a repository of its own.

The registered toolchain's standard library, the execution platform's
included, must not come from the compiler repository: one repository rule
downloads its archives one after the other, so rustc and rust-std would be
fetched serially rather than in parallel.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

_StdRepositoriesInfo = provider(
    doc = "The repositories the standard library of the resolved `rust_toolchain` comes from.",
    fields = {"repositories": "list[str]: The canonical names of the repositories holding `libstd`."},
)

def _is_libstd(file):
    # `libstd-<hash>.rlib` and the static library linked in its place.
    return file.basename.removeprefix("lib").startswith("std-")

def _std_repositories_impl(ctx):
    toolchain = ctx.toolchains[Label("//rust:toolchain_type")]
    repositories = {}
    for linker_input in toolchain.libstd_and_allocator_ccinfo.linking_context.linker_inputs.to_list():
        for library in linker_input.libraries:
            for file in [library.static_library, library.pic_static_library]:
                if file and _is_libstd(file):
                    repositories[file.owner.repo_name] = True
    return [_StdRepositoriesInfo(repositories = sorted(repositories))]

_std_repositories = rule(
    doc = "Reports where the standard library of the resolved `rust_toolchain` comes from.",
    implementation = _std_repositories_impl,
    toolchains = [str(Label("//rust:toolchain_type"))],
)

def _std_repository_test_impl(ctx):
    env = analysistest.begin(ctx)
    repositories = analysistest.target_under_test(env)[_StdRepositoriesInfo].repositories
    asserts.equals(env, 1, len(repositories), "`libstd` must come from one repository, got {}".format(repositories))
    for repository in repositories:
        asserts.true(
            env,
            repository.endswith("_std"),
            "`libstd` must come from the toolchain's `_std` repository, not {}".format(repository),
        )
    return analysistest.end(env)

std_repository_test = analysistest.make(_std_repository_test_impl)

def std_repository_test_suite(name):
    """Entry-point macro called from the BUILD file.

    Args:
        name (str): The name of the test suite.
    """
    _std_repositories(
        name = "std_repositories",
        tags = ["manual"],
    )

    std_repository_test(
        name = "std_repository_test",
        target_under_test = ":std_repositories",
    )

    native.test_suite(
        name = name,
        tests = [":std_repository_test"],
    )
