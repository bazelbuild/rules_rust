# Copyright 2026 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Run existing Rust tests under Miri using Bazel-managed tools and standard library.

In MODULE.bazel, use the `miri` extension, call `miri.toolchain()`, expose its
`rust_miri` repository, and register `@rust_miri//:toolchain`. The ordinary Rust
extension must provide the same nightly for native build scripts and proc macros.
The Miri extension defaults to the rules_rust nightly date.

`miri_test(name = "tests_miri", crate = ":tests")` interprets an existing
`rust_test`. It accepts driver options in `miri_flags` and libtest options in
`args`, and supports Bazel's `--test_filter` and `--test_arg`.
"""

load("//rust/private:miri.bzl", _miri_test = "miri_test", _rust_miri_toolchain = "rust_miri_toolchain")
load("//rust/private:miri_repository.bzl", _miri = "miri")

miri = _miri
miri_test = _miri_test
rust_miri_toolchain = _rust_miri_toolchain
