# Copyright 2026 The Bazel Authors. All rights reserved.
# SPDX-License-Identifier: Apache-2.0

"""Tests for label-aware crate_universe platform templates."""

load("@rules_testing//lib:analysis_test.bzl", "test_suite")
load("@rules_testing//lib:unit_test.bzl", "unit_test")

# buildifier: disable=bzl-visibility
load("//crate_universe/private:generate_utils.bzl", "resolve_platforms_template")

def _legacy_template_test_impl(env):
    template = "@custom_platforms//settings:{triple}"
    env.expect.that_str(resolve_platforms_template(template, None)).equals(template)

def _legacy_template_test(name):
    unit_test(name = name, impl = _legacy_template_test_impl)

def _resolved_label_test_impl(env):
    for label in [
        Label("//test/unit/platforms_template:BUILD.bazel"),
        Label("@platforms//cpu:x86_64"),
    ]:
        for template, package, name in [
            ("//settings:cfg_{triple}", "settings", "cfg_aarch64"),
            ("//settings/{triple}:config", "settings/aarch64", "config"),
        ]:
            template = resolve_platforms_template(template, label)
            resolved = Label(template.replace("{triple}", "aarch64"))
            env.expect.that_str(resolved.repo_name).equals(label.repo_name)
            env.expect.that_str(resolved.package).equals(package)
            env.expect.that_str(resolved.name).equals(name)

def _resolved_label_test(name):
    unit_test(name = name, impl = _resolved_label_test_impl)

def platforms_template_test_suite(name):
    """Create tests for legacy templates and caller-resolved repository identities."""
    test_suite(
        name = name,
        tests = [_legacy_template_test, _resolved_label_test],
    )
