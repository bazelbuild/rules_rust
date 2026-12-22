"""Bazel capabilities used by rules_rust."""

load("@bazel_skylib//lib:versions.bzl", "versions")

def _bazel_features_repository_impl(ctx):
    ctx.file("BUILD.bazel", 'exports_files(["features.bzl"])')
    ctx.file("features.bzl", "SUPPORTS_RESOURCE_DICT = %r\n" % versions.is_at_least("9.3.0", versions.get()))

bazel_features_repository = repository_rule(
    implementation = _bazel_features_repository_impl,
    local = True,
)
