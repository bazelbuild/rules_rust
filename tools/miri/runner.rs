// Copyright 2026 The Bazel Authors. All rights reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//    http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

//! Execute Miri from declared runfiles without relying on a shell or Cargo.

use std::collections::HashMap;
use std::env;
use std::fs;
use std::path::{Component, Path, PathBuf};
use std::process::{self, Command};

use tinyjson::JsonValue;

fn object(value: &JsonValue) -> Result<&HashMap<String, JsonValue>, String> {
    value.get().ok_or_else(|| "expected a JSON object".into())
}

fn string(value: &JsonValue) -> Result<&str, String> {
    value
        .get::<String>()
        .map(String::as_str)
        .ok_or_else(|| "expected a JSON string".into())
}

fn field<'a>(value: &'a JsonValue, key: &str) -> Result<&'a JsonValue, String> {
    object(value)?
        .get(key)
        .ok_or_else(|| format!("missing manifest field {key}"))
}

fn relative_path(path: &str) -> Result<&Path, String> {
    let path = Path::new(path);
    if path.as_os_str().is_empty()
        || path
            .components()
            .any(|part| !matches!(part, Component::Normal(_)))
    {
        return Err(format!(
            "invalid execroot-relative input: {}",
            path.display()
        ));
    }
    Ok(path)
}

// Match the process wrapper's newline escaping for build-script flag files.
fn flag_lines(content: &str) -> Vec<String> {
    let mut result = Vec::new();
    let mut pending = String::new();
    for line in content.lines().filter(|line| !line.is_empty()) {
        let slashes = line.chars().rev().take_while(|c| *c == '\\').count();
        pending.push_str(line.trim_end_matches('\\'));
        pending.extend(std::iter::repeat_n('\\', slashes / 2));
        if slashes % 2 == 1 {
            pending.push('\n');
        } else {
            result.push(std::mem::take(&mut pending));
        }
    }
    result
}

fn strings(value: &JsonValue) -> Result<Vec<&str>, String> {
    value
        .get::<Vec<JsonValue>>()
        .ok_or("expected array")?
        .iter()
        .map(string)
        .collect()
}

#[cfg(unix)]
fn stage_input(source: &Path, destination: &Path) -> std::io::Result<()> {
    std::os::unix::fs::symlink(source, destination)
}

#[cfg(windows)]
fn stage_input(source: &Path, destination: &Path) -> std::io::Result<()> {
    if source.is_dir() {
        // Windows agents need not have privileges to create symlinks.
        fs::create_dir_all(destination)?;
        for entry in fs::read_dir(source)? {
            let entry = entry?;
            stage_input(&entry.path(), &destination.join(entry.file_name()))?;
        }
    } else {
        fs::copy(source, destination)?;
    }
    Ok(())
}

/// Build scripts embed execroot-relative paths in env/flag files and generated
/// code. Recreate that layout from declared inputs in the test's temporary
/// directory instead of rewriting opaque generated files or referring back to
/// the build machine's execroot. The same layout works with manifest runfiles.
fn materialize(
    root: &Path,
    files: &HashMap<String, JsonValue>,
    resolve: impl Fn(&str) -> Option<PathBuf>,
) -> Result<(), String> {
    let mut entries: Vec<_> = files.iter().collect();
    entries.sort_by_key(|(path, _)| path.len());
    for (path, key) in entries {
        let destination = root.join(relative_path(path)?);
        let key = string(key)?;
        let source = resolve(key).ok_or_else(|| format!("runfile not found: {key}"))?;
        if !source.is_absolute() || !source.exists() {
            return Err(format!(
                "runfile is missing or not absolute: {}",
                source.display()
            ));
        }
        // Tree artifacts may already contain a separately declared file.
        if destination.exists() {
            continue;
        }
        fs::create_dir_all(destination.parent().unwrap()).map_err(|e| e.to_string())?;
        stage_input(&source, &destination)
            .map_err(|e| format!("cannot stage {}: {e}", destination.display()))?;
    }
    Ok(())
}

fn run() -> Result<i32, String> {
    let runfiles = runfiles::Runfiles::create().map_err(|e| e.to_string())?;
    let manifest_key = env::var("RULES_RUST_MIRI_MANIFEST").map_err(|e| e.to_string())?;
    // Manifest keys are canonical repository names, already resolved by Bazel.
    let manifest_path = runfiles
        .rlocation(&manifest_key)
        .ok_or_else(|| format!("manifest not found: {manifest_key}"))?;
    let manifest: JsonValue = fs::read_to_string(manifest_path)
        .map_err(|e| e.to_string())?
        .parse()
        .map_err(|e| format!("invalid Miri manifest: {e}"))?;
    let root = PathBuf::from(env::var_os("TEST_TMPDIR").ok_or("TEST_TMPDIR is not set")?)
        .join("miri-execroot");
    fs::create_dir_all(&root).map_err(|e| e.to_string())?;
    let root = fs::canonicalize(root).map_err(|e| e.to_string())?;
    materialize(&root, object(field(&manifest, "files")?)?, |key| {
        runfiles.rlocation(key)
    })?;

    let executable = root.join(relative_path(string(field(
        &manifest,
        "process_wrapper",
    )?)?)?);
    let mut command = Command::new(executable);
    command.current_dir(&root);
    command.args(strings(field(&manifest, "args")?)?);
    // process_wrapper appends --arg-file contents to its child arguments.
    // Read them here so compiler flags precede Miri's libtest separator.
    for file in strings(field(&manifest, "flag_files")?)? {
        let content =
            fs::read_to_string(root.join(relative_path(file)?)).map_err(|e| e.to_string())?;
        command.args(flag_lines(&content));
    }
    command.args(["--", "--test-threads=1"]);
    command.args(strings(field(&manifest, "test_args")?)?);
    if let Some(filter) = env::var_os("TESTBRIDGE_TEST_ONLY").filter(|v| !v.is_empty()) {
        command.arg(filter);
    }
    command.args(env::args_os().skip(1));
    command.env_remove("MIRI_BE_RUSTC");
    for (key, value) in object(field(&manifest, "env")?)? {
        command.env(key, string(value)?);
    }
    let status = command
        .status()
        .map_err(|e| format!("cannot execute Miri: {e}"))?;
    Ok(status.code().unwrap_or(1))
}

fn main() {
    if env::args().nth(1).as_deref() == Some("--assemble-sysroot") {
        let mut args = env::args_os().skip(2);
        let root = PathBuf::from(args.next().expect("missing sysroot output"));
        let triple = args.next().expect("missing target triple");
        let library = root.join("lib/rustlib").join(triple).join("lib");
        fs::create_dir_all(&library).expect("cannot create sysroot");
        for source in args.map(PathBuf::from) {
            let destination = library.join(source.file_name().unwrap());
            assert!(
                !destination.exists(),
                "duplicate sysroot crate: {}",
                destination.display()
            );
            fs::copy(source, destination).expect("cannot copy sysroot library");
        }
        fs::write(root.join("anchor"), "").expect("cannot write sysroot anchor");
        return;
    }
    match run() {
        Ok(code) => process::exit(code),
        Err(error) => {
            eprintln!("Miri launcher: {error}");
            process::exit(1);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_paths_outside_execroot() {
        for path in ["", "../escape", "/absolute", "a/../escape", "./local"] {
            assert!(relative_path(path).is_err(), "{path}");
        }
        assert!(relative_path("external/repo/bin/miri").is_ok());
        assert!(relative_path("bazel-out/cfg/bin/generated.out_dir").is_ok());
    }

    #[test]
    fn preserves_build_script_flag_escaping() {
        assert_eq!(
            flag_lines("--cfg=from_build_script\n--cfg=has_escaped\\\nnewline\n"),
            vec!["--cfg=from_build_script", "--cfg=has_escaped\nnewline"]
        );
    }

    #[test]
    fn stages_generated_trees_and_external_files() {
        let temp = PathBuf::from(env::var_os("TEST_TMPDIR").unwrap());
        let source = temp.join("source");
        let root = temp.join("execroot");
        fs::create_dir_all(&source).unwrap();
        fs::create_dir_all(&root).unwrap();
        fs::write(source.join("generated.rs"), "const VALUE: u8 = 7;").unwrap();
        let files = HashMap::from([
            (
                "bazel-out/cfg/bin/build.out_dir".into(),
                JsonValue::String("generated".into()),
            ),
            (
                "external/repo/value.rs".into(),
                JsonValue::String("value".into()),
            ),
        ]);
        materialize(&root, &files, |key| match key {
            "generated" => Some(source.clone()),
            "value" => Some(source.join("generated.rs")),
            _ => None,
        })
        .unwrap();
        assert_eq!(
            fs::read(root.join("bazel-out/cfg/bin/build.out_dir/generated.rs")).unwrap(),
            fs::read(source.join("generated.rs")).unwrap()
        );
        assert_eq!(
            fs::read(root.join("external/repo/value.rs")).unwrap(),
            fs::read(source.join("generated.rs")).unwrap()
        );
    }
}
