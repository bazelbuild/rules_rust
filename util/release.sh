#!/usr/bin/env bash
#
# Usage: util/release.sh [version]
#
# where version (optional) is the new version of rules_rust. It defaults to
# the next minor version.
#
# The version is rewritten in `version.bzl`, in the `module()` declaration of
# rules_rust and of each extension module, and in every
# `bazel_dep(name = "rules_rust", ...)` line which names the old version. The
# changes are left unstaged.
#
# Only tools common to Linux and macOS are used (bash 3.2, git, awk).
set -euo pipefail

# Normalize working directory to root of repository.
cd "$(dirname "${BASH_SOURCE[0]}")"/..

# Read the old version.
OLD="$(awk -F'"' '/^VERSION = "/ { print $2 }' version.bzl)"
readonly OLD

if [[ ! "${OLD}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: unable to read the current version from version.bzl" >&2
  exit 1
fi

function new_from_old() {
  local major minor
  IFS=. read -r major minor _ <<<"${OLD}"
  echo "${major}.$((minor + 1)).0"
}

readonly NEW="${1:-$(new_from_old)}"

if [[ ! "${NEW}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: '${NEW}' is not a version of the form x.y.z" >&2
  exit 1
fi

if [[ "${NEW}" == "${OLD}" ]]; then
  echo "error: version.bzl is already at ${NEW}" >&2
  exit 1
fi

TMP="$(mktemp "${TMPDIR:-/tmp}/rules_rust_release.XXXXXX")"
readonly TMP
trap 'rm -f "${TMP}"' EXIT

# Writes the updated contents of a file to stdout. Exits with 0 if a line
# changed and with 10 if none did. Lines are compared as plain strings so the
# dots of a version are never treated as a regex.
#
# The following are updated:
#
# - `VERSION = "..."` in the root `version.bzl`.
#
# - `bazel_dep(name = "rules_rust", version = "...")` lines.
#
# - `module()` declarations in `MODULE.bazel` files:
#
#       module(
#           name = "rules_rust...",
#           version = "...",
#       )
function update_version() {
  awk -v old="${OLD}" -v new="${NEW}" -v file="$1" '
  BEGIN {
    is_version_bzl = (file == "version.bzl");
    is_module = (file ~ /(^|\/)MODULE\.bazel$/);

    version_line = "VERSION = \"" old "\"";
    bazel_dep_line = "bazel_dep(name = \"rules_rust\", version = \"" old "\")";
    module_version_line = "    version = \"" old "\",";

    inside_module = 0;
    name_matches = 0;
    changed = 0;
  }
  function replace_version() {
    $0 = substr($0, 1, index($0, old) - 1) new substr($0, index($0, old) + length(old));
    changed = 1;
  }
  is_version_bzl && $0 == version_line {
    replace_version();
  }
  $0 == bazel_dep_line {
    replace_version();
  }
  is_module && /^module\($/ {
    inside_module = 1;
  }
  inside_module {
    if ($0 ~ /^    name = "rules_rust[a-z0-9_]*",$/) {
      name_matches = 1;
    } else if (name_matches && $0 == module_version_line) {
      replace_version();
    } else if ($0 ~ /^\)$/) {
      inside_module = 0;
      name_matches = 0;
    }
  }
  { print }
  END {
    exit changed ? 0 : 10;
  }
  ' "$1"
}

updated=0

# `git grep` lists tracked and untracked files while skipping anything ignored
# (e.g. the `bazel-*` symlinks), and behaves the same on every platform.
while IFS= read -r -d '' file; do
  if [[ ! -f "${file}" || -L "${file}" ]]; then
    continue
  fi

  status=0
  update_version "${file}" >"${TMP}" || status=$?

  case "${status}" in
    0)
      # Write through the existing file to keep its permissions.
      cat "${TMP}" >"${file}"
      echo "updated ${file}"
      updated=$((updated + 1))
      ;;
    10) ;;
    *)
      echo "error: failed to update ${file}" >&2
      exit 1
      ;;
  esac
done < <(
  git grep --untracked -l -z -F -e "\"${OLD}\"" -- \
    'version.bzl' '*MODULE.bazel' '*.bzl' '*.md' || true
)

echo "rules_rust ${OLD} -> ${NEW} (${updated} files updated)"
