"""Analysis test for rust_analyzer_aspect on a crate that aliases a dependency with a many-path graph."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_rust//rust:defs.bzl", "rust_analyzer_aspect", "rust_library")

# buildifier: disable=bzl-visibility
load("@rules_rust//rust/private:providers.bzl", "RustAnalyzerInfo")

def dependency_lattice(name, depth):
    """Declares `depth` layers of two crates, each depending on both crates of the layer below.

    A crate in the top layer reaches the bottom by 2**(depth - 1) paths through
    only 2 * depth crates, so anything that walks the graph per path instead of
    per crate shows up as exponential analysis time.

    Args:
        name: Prefix of the crates; the top layer is `<name>_<depth - 1>_a` and `_b`.
        depth: Number of layers.
    """
    for layer in range(depth):
        for side in ["a", "b"]:
            crate = "{}_{}_{}".format(name, layer, side)

            # A root file per crate: rules_rust derives a crate's ID from its
            # root module, so crates sharing one root would merge into one.
            write_file(
                name = crate + "_rs",
                out = crate + ".rs",
                content = ["//! A crate of the lattice. Only its dependencies matter.", ""],
            )
            rust_library(
                name = crate,
                srcs = [":" + crate + "_rs"],
                edition = "2021",
                deps = [] if layer == 0 else [
                    ":{}_{}_a".format(name, layer - 1),
                    ":{}_{}_b".format(name, layer - 1),
                ],
            )

def _aliases_dep_graph_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    # Reaching this point at all is most of the test: analysis of the target
    # under the aspect must not grow with the number of paths through the
    # aliased dependency's graph.
    aliases = target[RustAnalyzerInfo].spec["aliases"]
    asserts.equals(env, ["renamed"], aliases.values())

    return analysistest.end(env)

aliases_dep_graph_test = analysistest.make(
    _aliases_dep_graph_test_impl,
    extra_target_under_test_aspects = [rust_analyzer_aspect],
)
