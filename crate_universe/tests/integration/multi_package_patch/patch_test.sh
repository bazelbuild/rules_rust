#!/usr/bin/env bash
# Verifies that a `[patch.crates-io]` git override declared only in `pkg_a` is
# hoisted and applied to both `pkg_a` and `pkg_b`.
set -euo pipefail

cd "${BUILD_WORKSPACE_DIRECTORY}"

expected_error="cannot find value \`PATCHED\` in crate \`test_data_passing_crate\`"
for pkg in pkg_a pkg_b; do
  echo >&2 "Verifying unpatched //${pkg}:all fails due to missing PATCHED"
  set +e
  output="$(bazel build "//${pkg}:all" 2>&1)"
  exit_code=$?
  set -e

  if [[ "${exit_code}" -ne 1 ]]; then
    echo >&2 "Expected build failure (exit 1) for //${pkg}:all without patch, got ${exit_code}. Output:"
    echo >&2 "${output}"
    exit 1
  fi

  if [[ "${output}" != *"${expected_error}"* ]]; then
    echo >&2 "Expected missing PATCHED compile error for //${pkg}:all. Output:"
    echo >&2 "${output}"
    exit 1
  fi
done

tmp_dir="$(mktemp -d)"
tmp_dir="${tmp_dir%/}"
restore_pkg_a=0
cleanup() {
  set +e
  if [[ "${restore_pkg_a}" -eq 1 && -f "${tmp_dir}/pkg_a_Cargo.toml" ]]; then
    cp "${tmp_dir}/pkg_a_Cargo.toml" pkg_a/Cargo.toml \
      || echo >&2 "WARNING: failed to restore pkg_a/Cargo.toml"
  fi
  rm -rf "${tmp_dir}"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

repo_dir="${tmp_dir}/repo"
cp -R patched_test_data_passing_crate "${repo_dir}"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR \
  GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
rev="$(
  set -euo pipefail
  unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  git -C "${repo_dir}" -c init.defaultBranch=main init -q
  git -C "${repo_dir}" add .
  git -C "${repo_dir}" \
    -c user.name=test \
    -c user.email=test@example.com \
    -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null \
    commit -q -m "Initial patched test_data_passing_crate"
  git -C "${repo_dir}" rev-parse HEAD
)"

echo >&2 "Applying local git [patch.crates-io] override to pkg_a/Cargo.toml"
cp pkg_a/Cargo.toml "${tmp_dir}/pkg_a_Cargo.toml"
restore_pkg_a=1
printf 'test_data_passing_crate = { git = "file://%s", rev = "%s" }\n' \
  "${repo_dir}" "${rev}" >> pkg_a/Cargo.toml

echo >&2 "Verifying patched tests pass for both pkg_a and pkg_b"
bazel test //pkg_a:all //pkg_b:all
