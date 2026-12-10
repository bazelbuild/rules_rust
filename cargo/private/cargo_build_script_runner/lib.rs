// Copyright 2018 The Bazel Authors. All rights reserved.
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

//! Parse the output of a cargo build.rs script and generate a list of flags and
//! environment variable for the build.
use std::io::{BufRead, BufReader, Read};
use std::process::{Command, Output};

pub const SUPPRESS_WARNINGS_ENV: &str = "RULES_RUST_SUPPRESS_BUILD_SCRIPT_WARNINGS";

pub mod cargo_manifest_dir;

#[derive(Debug, PartialEq, Eq)]
pub struct CompileAndLinkFlags {
    pub compile_flags: String,
    pub link_flags: String,
    pub link_search_paths: String,
    /// `-Clink-arg`s that apply only when the crate is built as a cdylib
    /// (`cargo::rustc-cdylib-link-arg`). The consuming rule gates these on the
    /// crate type, and propagates them transitively to cdylibs (matching cargo).
    pub cdylib_link_flags: String,
    /// Binary-scoped arguments in emission order, encoded as `BIN=-Clink-arg=FLAG`
    /// per line. An empty `BIN` applies to all binaries; the process wrapper
    /// selects named arguments before substituting execution paths.
    pub bin_link_flags: String,
}

/// Enum containing all the considered return value from the script
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BuildScriptOutput {
    /// cargo::rustc-link-lib
    LinkLib(String),
    /// cargo::rustc-link-search
    LinkSearch(String),
    /// cargo::rustc-cfg
    Cfg(String),
    /// cargo::rustc-flags
    Flags(String),
    /// cargo::rustc-link-arg
    LinkArg(String),
    /// cargo::rustc-cdylib-link-arg
    CdylibLinkArg(String),
    /// cargo::rustc-link-arg-bins
    BinLinkArg(String),
    /// cargo::rustc-link-arg-bin=BIN=FLAG
    NamedBinLinkArg { name: String, flag: String },
    /// cargo::rustc-env
    Env(String),
    /// cargo::VAR=VALUE
    DepEnv(String),
}

impl BuildScriptOutput {
    fn new(line: &str, emit_warnings: bool) -> Option<BuildScriptOutput> {
        let split = line.splitn(2, '=').collect::<Vec<_>>();
        if split.len() <= 1 {
            // Not a cargo directive.
            return None;
        }
        let param = split[1].trim().to_owned();
        let cargo_instruction_name = {
            if split[0].starts_with("cargo::") {
                &split[0][7..]
            } else if split[0].starts_with("cargo:") {
                &split[0][6..]
            } else {
                // Not a cargo directive.
                return None;
            }
        };

        match cargo_instruction_name {
            "rustc-link-lib" => Some(BuildScriptOutput::LinkLib(param)),
            "rustc-link-search" => Some(BuildScriptOutput::LinkSearch(param)),
            "rustc-cfg" => Some(BuildScriptOutput::Cfg(param)),
            "rustc-flags" => Some(BuildScriptOutput::Flags(param)),
            "rustc-link-arg" => Some(BuildScriptOutput::LinkArg(param)),
            "rustc-env" => Some(BuildScriptOutput::Env(param)),
            "rerun-if-changed" | "rerun-if-env-changed" =>
            // Ignored because Bazel will re-run if those change all the time.
            {
                None
            }
            "warning" => {
                if emit_warnings {
                    eprint!("Build Script Warning: {}", split[1]);
                }
                None
            }
            "metadata" => {
                // cargo::metadata=KEY=VALUE is forwarded to dependents as
                // DEP_<links>_<KEY>=<VALUE> by Cargo.
                if let Some((key, value)) = param.split_once('=') {
                    Some(BuildScriptOutput::DepEnv(format!(
                        "{}={}",
                        key.to_uppercase().replace('-', "_"),
                        value.trim()
                    )))
                } else {
                    // Keep legacy behavior for malformed metadata payloads.
                    Some(BuildScriptOutput::DepEnv(format!("METADATA={}", param)))
                }
            }
            // cargo::rustc-cdylib-link-arg=FLAG — Passes custom flags to a linker for cdylib crates.
            "rustc-cdylib-link-arg" | "rustc-link-arg-cdylib" => {
                Some(BuildScriptOutput::CdylibLinkArg(param))
            }
            // cargo::rustc-link-arg-bins=FLAG – Passes custom flags to a linker for binaries.
            "rustc-link-arg-bins" => Some(BuildScriptOutput::BinLinkArg(param)),
            "rustc-link-arg-bin" => {
                let Some((name, flag)) = param.split_once('=') else {
                    eprintln!("Warning: rustc-link-arg-bin requires BIN=FLAG");
                    return None;
                };
                if name.is_empty() {
                    eprintln!("Warning: rustc-link-arg-bin requires a nonempty binary name");
                    return None;
                }
                Some(BuildScriptOutput::NamedBinLinkArg {
                    name: name.to_owned(),
                    flag: flag.to_owned(),
                })
            }
            _ => {
                // cargo::KEY=VALUE — Metadata, used by links scripts.
                Some(BuildScriptOutput::DepEnv(format!(
                    "{}={}",
                    cargo_instruction_name.to_uppercase().replace('-', "_"),
                    param
                )))
            }
        }
    }

    /// Converts a [BufReader] into a vector of [BuildScriptOutput] enums.
    fn outputs_from_reader<T: Read>(
        mut reader: BufReader<T>,
        emit_warnings: bool,
    ) -> Vec<BuildScriptOutput> {
        let mut result = Vec::<BuildScriptOutput>::new();
        let mut buf = Vec::new();
        while reader
            .read_until(b'\n', &mut buf)
            .expect("Cannot read line")
            != 0
        {
            // like cargo, ignore any lines that are not valid utf8
            if let Ok(line) = String::from_utf8(buf.clone()) {
                if let Some(bso) = BuildScriptOutput::new(&line, emit_warnings) {
                    result.push(bso);
                }
            }
            buf.clear();
        }
        result
    }

    /// Take a [Command], execute it and converts its input into a vector of [BuildScriptOutput]
    pub fn outputs_from_command(
        cmd: &mut Command,
        emit_warnings: bool,
    ) -> Result<(Vec<BuildScriptOutput>, Output), Output> {
        let child_output = cmd
            .output()
            .unwrap_or_else(|e| panic!("Unable to start command:\n{:#?}\n{:?}", cmd, e));
        if child_output.status.success() {
            let reader = BufReader::new(child_output.stdout.as_slice());
            let output = Self::outputs_from_reader(reader, emit_warnings);
            Ok((output, child_output))
        } else {
            Err(child_output)
        }
    }

    /// Convert a vector of [BuildScriptOutput] into a list of environment variables.
    pub fn outputs_to_env(outputs: &[BuildScriptOutput], exec_root: &str, out_dir: &str) -> String {
        outputs
            .iter()
            .filter_map(|x| {
                if let BuildScriptOutput::Env(env) = x {
                    Some(Self::escape_for_serializing(Self::redact_paths(
                        env, exec_root, out_dir,
                    )))
                } else {
                    None
                }
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// Convert a vector of [BuildScriptOutput] into a list of dependencies environment variables.
    pub fn outputs_to_dep_env(
        outputs: &[BuildScriptOutput],
        crate_links: &str,
        exec_root: &str,
    ) -> String {
        let prefix = format!("DEP_{}_", crate_links.replace('-', "_").to_uppercase());
        outputs
            .iter()
            .filter_map(|x| {
                if let BuildScriptOutput::DepEnv(env) = x {
                    Some(format!(
                        "{}{}",
                        prefix,
                        // Do NOT redact the producer's out_dir to the generic
                        // `${out_dir}` token here: DEP_* env vars are consumed
                        // by *downstream* crates' build scripts, whose runner
                        // only substitutes `${pwd}` and whose own out_dir
                        // points to a different directory, so the token would
                        // resolve incorrectly (or not at all). Only the exec
                        // root is safe to substitute.
                        Self::escape_for_serializing(Self::redact_exec_root(env, exec_root))
                    ))
                } else {
                    None
                }
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// Convert a vector of [BuildScriptOutput] into a flagfile.
    pub fn outputs_to_flags(
        outputs: &[BuildScriptOutput],
        exec_root: &str,
        out_dir: &str,
    ) -> CompileAndLinkFlags {
        let mut compile_flags = Vec::new();
        let mut link_flags = Vec::new();
        let mut link_search_paths = Vec::new();
        let mut cdylib_link_flags = Vec::new();
        let mut bin_link_flags = Vec::new();

        for flag in outputs {
            match flag {
                BuildScriptOutput::Cfg(e) => compile_flags.push(format!("--cfg={e}")),
                BuildScriptOutput::Flags(e) => compile_flags.push(e.to_owned()),
                BuildScriptOutput::LinkArg(e) => compile_flags.push(format!("-Clink-arg={e}")),
                BuildScriptOutput::CdylibLinkArg(e) => {
                    cdylib_link_flags.push(format!("-Clink-arg={e}"))
                }
                BuildScriptOutput::BinLinkArg(e) => bin_link_flags.push(format!("=-Clink-arg={e}")),
                BuildScriptOutput::NamedBinLinkArg { name, flag } => {
                    bin_link_flags.push(format!("{name}=-Clink-arg={flag}"));
                }
                BuildScriptOutput::LinkLib(e) => link_flags.push(format!("-l{e}")),
                BuildScriptOutput::LinkSearch(e) => link_search_paths.push(format!("-L{e}")),
                _ => {}
            }
        }

        CompileAndLinkFlags {
            compile_flags: compile_flags.join("\n"),
            link_flags: Self::redact_flags(&link_flags.join("\n"), exec_root, out_dir),
            link_search_paths: Self::redact_flags(
                &link_search_paths.join("\n"),
                exec_root,
                out_dir,
            ),
            cdylib_link_flags: Self::redact_flags(
                &cdylib_link_flags.join("\n"),
                exec_root,
                out_dir,
            ),
            bin_link_flags: Self::redact_flags(&bin_link_flags.join("\n"), exec_root, out_dir),
        }
    }

    fn redact_exec_root(value: &str, exec_root: &str) -> String {
        value.replace(exec_root, "${pwd}")
    }

    /// Redact for env vars: uses the generic `${out_dir}` token, resolved
    /// by `process_wrapper`'s `--out-dir` flag. Safe because env files are
    /// only consumed by the target that directly owns the build script.
    fn redact_paths(value: &str, exec_root: &str, out_dir: &str) -> String {
        let with_pwd = Self::redact_exec_root(value, exec_root);
        if out_dir.is_empty() {
            with_pwd
        } else {
            with_pwd.replace(out_dir, "${out_dir}")
        }
    }

    /// Redact for flags (link flags, link search paths): uses the output
    /// root that `out_dir` is in (`bazel-out/<configuration>/bin`) as the
    /// substitution key, so a consumer that reads the flag file
    /// transitively, including one using path mapping, can substitute its
    /// own root. The corresponding `--subst` entries are added on the
    /// Starlark side, one per output root of the transitive build infos.
    fn redact_flags(value: &str, exec_root: &str, out_dir: &str) -> String {
        let with_pwd = Self::redact_exec_root(value, exec_root);
        match Self::output_root(out_dir) {
            // Any path under the output root (`OUT_DIR`, `CARGO_MANIFEST_DIR`, or another
            // target's outputs) gets the root as a substitution token, so that a consumer
            // using path mapping can substitute its own (mapped) root.
            Some(root) => with_pwd.replace(&format!("{root}/"), &format!("${{{root}}}/")),
            None => with_pwd,
        }
    }

    /// Returns the output root (`bazel-out/<configuration>/bin`) that `out_dir` is in.
    fn output_root(out_dir: &str) -> Option<&str> {
        let mut components = out_dir.match_indices('/');
        components.next()?;
        components.next()?;
        let end = components.next().map_or(out_dir.len(), |(index, _)| index);
        let root = &out_dir[..end];
        (root.starts_with("bazel-out/") && root.ends_with("/bin")).then_some(root)
    }

    // The process-wrapper treats trailing backslashes as escapes for following newlines.
    // If the env var ends with a backslash (and accordingly doesn't have a following newline),
    // escape it so that it doesn't get turned into a newline by the process-wrapper.
    //
    // Note that this code doesn't handle newlines in strings - that's because Cargo treats build
    // script output as single-line-oriented, so stops processing at the end of a line regardless.
    fn escape_for_serializing(mut value: String) -> String {
        if value.ends_with('\\') {
            value.push('\\');
        }
        value
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    fn from_read_buffer_to_env_and_flags_test_impl(buff: Cursor<&str>) {
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(result.len(), 13);
        assert_eq!(result[0], BuildScriptOutput::LinkLib("sdfsdf".to_owned()));
        assert_eq!(result[1], BuildScriptOutput::Env("FOO=BAR".to_owned()));
        assert_eq!(
            result[2],
            BuildScriptOutput::LinkSearch("/some/absolute/path/bleh".to_owned())
        );
        assert_eq!(result[3], BuildScriptOutput::Env("BAR=FOO".to_owned()));
        assert_eq!(result[4], BuildScriptOutput::Flags("-Lblah".to_owned()));
        assert_eq!(
            result[5],
            BuildScriptOutput::Cfg("feature=awesome".to_owned())
        );
        assert_eq!(
            result[6],
            BuildScriptOutput::DepEnv("VERSION=123".to_owned())
        );
        assert_eq!(
            result[7],
            BuildScriptOutput::DepEnv("VERSION_NUMBER=1010107f".to_owned())
        );
        assert_eq!(
            result[9],
            BuildScriptOutput::Env("SOME_PATH=/some/absolute/path/beep".to_owned())
        );
        assert_eq!(
            result[10],
            BuildScriptOutput::LinkArg("-weak_framework".to_owned())
        );
        assert_eq!(result[11], BuildScriptOutput::LinkArg("Metal".to_owned()));
        assert_eq!(
            result[12],
            BuildScriptOutput::Env("no_trailing_newline=true".to_owned())
        );
        assert_eq!(
            BuildScriptOutput::outputs_to_dep_env(&result, "ssh2", "/some/absolute/path"),
            "DEP_SSH2_VERSION=123\nDEP_SSH2_VERSION_NUMBER=1010107f\nDEP_SSH2_INCLUDE_PATH=${pwd}/include".to_owned()
        );
        assert_eq!(
            BuildScriptOutput::outputs_to_env(&result, "/some/absolute/path", ""),
            "FOO=BAR\nBAR=FOO\nSOME_PATH=${pwd}/beep\nno_trailing_newline=true".to_owned()
        );
        assert_eq!(
            BuildScriptOutput::outputs_to_flags(&result, "/some/absolute/path", ""),
            CompileAndLinkFlags {
                // -Lblah was output as a rustc-flags, so even though it probably _should_ be a link
                // flag, we don't treat it like one.
                compile_flags:
                    "-Lblah\n--cfg=feature=awesome\n-Clink-arg=-weak_framework\n-Clink-arg=Metal"
                        .to_owned(),
                link_flags: "-lsdfsdf".to_owned(),
                link_search_paths: "-L${pwd}/bleh".to_owned(),
                cdylib_link_flags: "".to_owned(),
                bin_link_flags: "".to_owned(),
            }
        );
    }

    #[test]
    fn test_from_read_buffer_to_env_and_flags() {
        let buff = Cursor::new(
            "
cargo::rustc-link-lib=sdfsdf
cargo::rustc-env=FOO=BAR
cargo::rustc-link-search=/some/absolute/path/bleh
cargo::rustc-env=BAR=FOO
cargo::rustc-flags=-Lblah
cargo::rerun-if-changed=ignored
cargo::rustc-cfg=feature=awesome
cargo::version=123
cargo::version_number=1010107f
cargo::include_path=/some/absolute/path/include
cargo::rustc-env=SOME_PATH=/some/absolute/path/beep
cargo::rustc-link-arg=-weak_framework
cargo::rustc-link-arg=Metal
cargo::rustc-env=no_trailing_newline=true
non-cargo-prefixes::are-ignored=true
non-assignment-instructions-are-ignored",
        );
        from_read_buffer_to_env_and_flags_test_impl(buff);
    }

    // https://github.com/bazelbuild/rules_rust/issues/4299
    #[test]
    fn scoped_link_args_preserve_names_order_and_paths() {
        let buff = Cursor::new(
            "cargo:rustc-cdylib-link-arg=-first\n\
             cargo::rustc-link-arg-cdylib=-second\n\
             cargo::rustc-link-arg-bins=-before\n\
             cargo::rustc-link-arg-bin=my-bin=/exec/bazel-out/k8-fastbuild/bin/pkg/bs.out_dir/file=with=equals\n\
             cargo:rustc-link-arg-bin=my_bin=-other\n\
             cargo::rustc-link-arg-bins=-after",
        );
        let result = BuildScriptOutput::outputs_from_reader(BufReader::new(buff), false);
        let flags = BuildScriptOutput::outputs_to_flags(
            &result,
            "/exec",
            "bazel-out/k8-fastbuild/bin/pkg/bs.out_dir",
        );
        assert_eq!(
            flags.cdylib_link_flags,
            "-Clink-arg=-first\n-Clink-arg=-second"
        );
        assert_eq!(
            flags.bin_link_flags,
            "=-Clink-arg=-before\n\
             my-bin=-Clink-arg=${pwd}/${bazel-out/k8-fastbuild/bin}/pkg/bs.out_dir/file=with=equals\n\
             my_bin=-Clink-arg=-other\n\
             =-Clink-arg=-after"
        );
        assert_eq!(flags.compile_flags, "");
        assert_eq!(flags.link_flags, "");
    }

    #[test]
    fn malformed_named_binary_flags_do_not_become_unscoped_flags() {
        for line in [
            "cargo::rustc-link-arg-bin=oops",
            "cargo::rustc-link-arg-bin==-bad",
        ] {
            assert_eq!(BuildScriptOutput::new(line, false), None);
        }
    }

    /// Demonstrate that the old style single colon flags are all parsable
    #[test]
    fn test_legacy_from_read_buffer_to_env_and_flags() {
        let buff = Cursor::new(
            "
cargo:rustc-link-lib=sdfsdf
cargo:rustc-env=FOO=BAR
cargo:rustc-link-search=/some/absolute/path/bleh
cargo:rustc-env=BAR=FOO
cargo:rustc-flags=-Lblah
cargo:rerun-if-changed=ignored
cargo:rustc-cfg=feature=awesome
cargo:version=123
cargo:version_number=1010107f
cargo:include_path=/some/absolute/path/include
cargo:rustc-env=SOME_PATH=/some/absolute/path/beep
cargo:rustc-link-arg=-weak_framework
cargo:rustc-link-arg=Metal
cargo:rustc-env=no_trailing_newline=true
non-cargo-prefixes:are-ignored=true
non-assignment-instructions-are-ignored",
        );
        from_read_buffer_to_env_and_flags_test_impl(buff);
    }

    #[test]
    fn invalid_utf8() {
        let buff = Cursor::new(
            b"
cargo::rustc-env=valid1=1
cargo::rustc-env=invalid=\xc3\x28
cargo::rustc-env=valid2=2
",
        );
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(result.len(), 2);
        assert_eq!(
            &BuildScriptOutput::outputs_to_env(&result, "/some/absolute/path", ""),
            "valid1=1\nvalid2=2"
        );
    }

    /// Demonstrate that the old style single colon flags are all parsable
    #[test]
    fn invalid_utf8_legacy() {
        let buff = Cursor::new(
            b"
cargo:rustc-env=valid1=1
cargo:rustc-env=invalid=\xc3\x28
cargo:rustc-env=valid2=2
",
        );
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(result.len(), 2);
        assert_eq!(
            &BuildScriptOutput::outputs_to_env(&result, "/some/absolute/path", ""),
            "valid1=1\nvalid2=2"
        );
    }

    #[test]
    fn warning_lines_never_appear_in_outputs() {
        let lines = "cargo::warning=hello\ncargo::rustc-env=A=1\n";
        for emit_warnings in [true, false] {
            let result = BuildScriptOutput::outputs_from_reader(
                BufReader::new(Cursor::new(lines)),
                emit_warnings,
            );
            assert_eq!(result, vec![BuildScriptOutput::Env("A=1".to_owned())]);
        }
    }

    #[test]
    fn metadata_directive_maps_to_dep_env_key_value() {
        let reader = BufReader::new(Cursor::new("cargo::metadata=version_1_10_0=1\n"));
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(
            result,
            vec![BuildScriptOutput::DepEnv("VERSION_1_10_0=1".to_owned())]
        );
    }

    /// Verify that a build-script-emitted env var that references the
    /// `out_dir` (e.g. `cargo::rustc-env=FOO=$OUT_DIR/bar`) is rewritten
    /// to use the `${out_dir}` substitution token. `process_wrapper`
    /// substitutes the token at action execution time using the value
    /// from its `--out-dir` arg, which is sourced from a `File`-typed
    /// `Args` entry on the rules_rust side and therefore picks up Bazel
    /// path mapping (`--experimental_output_paths=strip`) when the
    /// consumer Rustc action advertises `supports-path-mapping`.
    #[test]
    fn out_dir_in_env_value_is_redacted_to_substitution_token() {
        let buff = Cursor::new(
            "
cargo::rustc-env=FOO=/abs/exec_root/bazel-out/cfg/bin/_bs.out_dir/op.rs
cargo::rustc-env=BAR=/abs/exec_root/elsewhere/file.rs
",
        );
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(
            BuildScriptOutput::outputs_to_env(
                &result,
                "/abs/exec_root",
                "bazel-out/cfg/bin/_bs.out_dir",
            ),
            "FOO=${pwd}/${out_dir}/op.rs\nBAR=${pwd}/elsewhere/file.rs"
        );
    }

    /// Verify that `DEP_*` values referencing the producer's `out_dir` keep
    /// the real path (with only the exec root substituted). Dep env files are
    /// consumed by *downstream* crates' build scripts, whose runner only
    /// substitutes `${pwd}` and whose own `out_dir` points to a different
    /// directory, so a `${out_dir}` token would be left unresolved (e.g.
    /// libssh2-sys failing to find `zlib.h` from libz-sys's `DEP_Z_INCLUDE`).
    #[test]
    fn out_dir_in_dep_env_value_is_not_redacted_to_substitution_token() {
        let buff = Cursor::new(
            "
cargo::include=/abs/exec_root/bazel-out/cfg/bin/pkg/_bs.out_dir/include
",
        );
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(
            BuildScriptOutput::outputs_to_dep_env(&result, "z", "/abs/exec_root"),
            "DEP_Z_INCLUDE=${pwd}/bazel-out/cfg/bin/pkg/_bs.out_dir/include"
        );
    }

    /// Link search paths under the output root use the root as the
    /// substitution key. The key names the configuration, so tokens from
    /// build scripts in different configurations stay distinct when the
    /// flag file is consumed transitively. This covers the build script's
    /// `out_dir`, its `CARGO_MANIFEST_DIR` (`_bs.cargo_runfiles`), and other targets'
    /// outputs.
    #[test]
    fn output_root_in_flags_is_the_substitution_key() {
        let buff = Cursor::new(
            "
cargo::rustc-link-search=/abs/exec_root/bazel-out/k8-opt/bin/pkg/_bs.out_dir
cargo::rustc-link-search=native=/abs/exec_root/bazel-out/k8-opt/bin/pkg/_bs.cargo_runfiles/_main/pkg/lib
cargo::rustc-link-search=/abs/exec_root/other/path
",
        );
        let reader = BufReader::new(buff);
        let result = BuildScriptOutput::outputs_from_reader(reader, true);
        assert_eq!(
            BuildScriptOutput::outputs_to_flags(
                &result,
                "/abs/exec_root",
                "bazel-out/k8-opt/bin/pkg/_bs.out_dir",
            ),
            CompileAndLinkFlags {
                compile_flags: "".to_owned(),
                link_flags: "".to_owned(),
                link_search_paths: "-L${pwd}/${bazel-out/k8-opt/bin}/pkg/_bs.out_dir\n\
                     -Lnative=${pwd}/${bazel-out/k8-opt/bin}/pkg/_bs.cargo_runfiles/_main/pkg/lib\n\
                     -L${pwd}/other/path"
                    .to_owned(),
                cdylib_link_flags: "".to_owned(),
                bin_link_flags: "".to_owned(),
            }
        );
    }
}
