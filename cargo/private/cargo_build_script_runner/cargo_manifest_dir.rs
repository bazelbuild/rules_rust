//! Bazel interactions with `CARGO_MANIFEST_DIR`.

use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::path::{Path, PathBuf};

pub type RlocationPath = String;

/// Create a symlink file on unix systems
#[cfg(target_family = "unix")]
pub fn symlink(src: &Path, dest: &Path) -> Result<(), std::io::Error> {
    std::os::unix::fs::symlink(src, dest)
}

/// Create a symlink file on windows systems
#[cfg(target_family = "windows")]
pub fn symlink(src: &Path, dest: &Path) -> Result<(), std::io::Error> {
    if src.is_dir() {
        std::os::windows::fs::symlink_dir(src, dest)
    } else {
        std::os::windows::fs::symlink_file(src, dest)
    }
}

/// Create a symlink file on unix systems
#[cfg(target_family = "unix")]
pub fn remove_symlink(path: &Path) -> Result<(), std::io::Error> {
    std::fs::remove_file(path)
}

/// Create a symlink file on windows systems
#[cfg(target_family = "windows")]
pub fn remove_symlink(path: &Path) -> Result<(), std::io::Error> {
    if path.is_dir() {
        std::fs::remove_dir(path)
    } else {
        std::fs::remove_file(path)
    }
}

/// Check if the system supports symlinks by attempting to create one.
fn system_supports_symlinks(test_dir: &Path) -> Result<bool, String> {
    let test_file = test_dir.join("cbsr.txt");
    std::fs::write(&test_file, "").map_err(|e| {
        format!(
            "Failed to write test file for checking symlink support '{}' with {:?}",
            test_file.display(),
            e
        )
    })?;
    let test_link = test_dir.join("cbsr.link.txt");
    match symlink(&test_file, &test_link) {
        Err(_) => {
            std::fs::remove_file(test_file).map_err(|e| {
                format!("Failed to delete file {} with {:?}", test_link.display(), e)
            })?;
            Ok(false)
        }
        Ok(_) => {
            remove_symlink(&test_link).map_err(|e| {
                format!(
                    "Failed to remove symlink {} with {:?}",
                    test_link.display(),
                    e
                )
            })?;
            std::fs::remove_file(test_file).map_err(|e| {
                format!("Failed to delete file {} with {:?}", test_link.display(), e)
            })?;
            Ok(true)
        }
    }
}

fn is_dir_empty(path: &Path) -> Result<bool, String> {
    let mut entries = std::fs::read_dir(path)
        .map_err(|e| format!("Failed to read directory: {} with {:?}", path.display(), e))?;

    Ok(entries.next().is_none())
}

/// Recursively checks whether a directory tree contains any regular files.
///
/// Returns `false` if the directory only contains empty subdirectories,
/// which is important because remote execution tree artifacts only track
/// files, not directories.
fn dir_contains_files(path: &Path) -> bool {
    let entries = match std::fs::read_dir(path) {
        Ok(entries) => entries,
        Err(_) => return false,
    };
    for entry in entries.flatten() {
        let file_type = match entry.file_type() {
            Ok(ft) => ft,
            Err(_) => continue,
        };
        if file_type.is_dir() {
            if dir_contains_files(&entry.path()) {
                return true;
            }
        } else {
            return true;
        }
    }
    false
}

/// Adds `src` to `files`, or every file in it when it is a directory.
///
/// A source directory is one input. Build scripts expect real directories, because a walk
/// that does not follow symlinks would skip a linked one.
fn insert_files(src: PathBuf, dest: RlocationPath, files: &mut BTreeMap<PathBuf, RlocationPath>) {
    if !src.is_dir() {
        files.insert(src, dest);
        return;
    }
    let entries = std::fs::read_dir(&src)
        .unwrap_or_else(|e| panic!("Failed to read directory: {} with {:?}", src.display(), e));
    for entry in entries {
        let name = entry
            .unwrap_or_else(|e| panic!("Failed to read directory: {} with {:?}", src.display(), e))
            .file_name();
        let name = name
            .to_str()
            .unwrap_or_else(|| panic!("Not UTF-8 in {}: {:?}", src.display(), name));
        insert_files(src.join(name), format!("{}/{}", dest, name), files);
    }
}

/// A struct for generating runfiles directories to use when running Cargo build scripts.
pub struct RunfilesMaker {
    /// The output where a runfiles-like directory should be written.
    output_dir: PathBuf,

    /// A list of file suffixes to retain when pruning runfiles.
    filename_suffixes_to_retain: BTreeSet<String>,

    /// Runfiles to include in `output_dir`.
    runfiles: BTreeMap<PathBuf, RlocationPath>,
}

impl RunfilesMaker {
    pub fn from_param_file(arg: &str) -> RunfilesMaker {
        assert!(
            arg.starts_with('@'),
            "Expected arg to be a params file. Got {}",
            arg
        );

        let content = std::fs::read_to_string(
            arg.strip_prefix('@')
                .expect("Param files should start with @"),
        )
        .unwrap();
        let mut args = content.lines();

        let output_dir = PathBuf::from(
            args.next()
                .unwrap_or_else(|| panic!("Not enough arguments provided.")),
        );
        let filename_suffixes_to_retain = args
            .next()
            .unwrap_or_else(|| panic!("Not enough arguments provided."))
            .split(',')
            .filter(|s| !s.is_empty())
            .map(|s| s.to_owned())
            .collect::<BTreeSet<String>>();
        let mut runfiles = BTreeMap::new();
        for s in args {
            let s = if s.starts_with('\'') && s.ends_with('\'') {
                s.trim_matches('\'')
            } else {
                s
            };
            let (src, dest) = s
                .split_once('=')
                .unwrap_or_else(|| panic!("Unexpected runfiles argument: {}", s));
            insert_files(PathBuf::from(src), RlocationPath::from(dest), &mut runfiles);
        }

        assert!(!runfiles.is_empty(), "No runfiles found");

        RunfilesMaker {
            output_dir,
            filename_suffixes_to_retain,
            runfiles,
        }
    }

    fn is_mergeable_metadata(rlocation_path: &str) -> bool {
        rlocation_path.ends_with("/_repo_mapping")
            || rlocation_path == "_repo_mapping"
            || rlocation_path.ends_with("/MANIFEST")
            || rlocation_path == "MANIFEST"
    }

    fn merge_metadata_file(existing: &Path, new_source: &Path) -> Result<(), String> {
        let existing_content = if existing.is_symlink() {
            let target = std::fs::read_link(existing).map_err(|e| {
                format!(
                    "Failed to read symlink '{}' with {:?}",
                    existing.display(),
                    e
                )
            })?;
            std::fs::read(&target).map_err(|e| {
                format!(
                    "Failed to read symlink target '{}' with {:?}",
                    target.display(),
                    e
                )
            })?
        } else {
            std::fs::read(existing)
                .map_err(|e| format!("Failed to read file '{}' with {:?}", existing.display(), e))?
        };

        let new_content = std::fs::read(new_source).map_err(|e| {
            format!(
                "Failed to read file '{}' with {:?}",
                new_source.display(),
                e
            )
        })?;

        if existing_content == new_content {
            return Ok(());
        }

        let existing_str = String::from_utf8(existing_content)
            .map_err(|e| format!("Failed to parse '{}' as UTF-8: {:?}", existing.display(), e))?;
        let new_str = String::from_utf8(new_content).map_err(|e| {
            format!(
                "Failed to parse '{}' as UTF-8: {:?}",
                new_source.display(),
                e
            )
        })?;

        let mut merged_lines: Vec<String> = Vec::new();
        let mut seen: HashSet<String> = HashSet::new();
        for line in existing_str.lines().chain(new_str.lines()) {
            if seen.insert(line.to_string()) {
                merged_lines.push(line.to_string());
            }
        }

        if existing.is_symlink() {
            remove_symlink(existing).map_err(|e| {
                format!(
                    "Failed to remove symlink '{}' with {:?}",
                    existing.display(),
                    e
                )
            })?;
        } else {
            std::fs::remove_file(existing).map_err(|e| {
                format!(
                    "Failed to remove file '{}' with {:?}",
                    existing.display(),
                    e
                )
            })?;
        }

        std::fs::write(existing, merged_lines.join("\n")).map_err(|e| {
            format!(
                "Failed to write merged metadata to '{}' with {:?}",
                existing.display(),
                e
            )
        })?;

        Ok(())
    }

    /// Create a runfiles directory.
    #[cfg(target_family = "unix")]
    pub fn create_runfiles_dir(&self) -> Result<(), String> {
        for (src, dest) in &self.runfiles {
            let abs_dest = self.output_dir.join(dest);

            if let Some(parent) = abs_dest.parent() {
                if !parent.exists() {
                    std::fs::create_dir_all(parent).map_err(|e| {
                        format!(
                            "Failed to create parent directory '{}' for '{}' with {:?}",
                            parent.display(),
                            abs_dest.display(),
                            e
                        )
                    })?;
                }
            }

            let abs_src = std::env::current_dir().unwrap().join(src);

            match symlink(&abs_src, &abs_dest) {
                Ok(()) => {}
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                    if Self::is_mergeable_metadata(dest) {
                        Self::merge_metadata_file(&abs_dest, &abs_src)?;
                    }
                }
                Err(e) => {
                    return Err(format!(
                        "Failed to link `{} -> {}` with {:?}",
                        abs_src.display(),
                        abs_dest.display(),
                        e
                    ));
                }
            }
        }

        Ok(())
    }

    /// Create a runfiles directory.
    #[cfg(target_family = "windows")]
    pub fn create_runfiles_dir(&self) -> Result<(), String> {
        if !self.output_dir.exists() {
            std::fs::create_dir_all(&self.output_dir).map_err(|e| {
                format!(
                    "Failed to create output directory '{}' with {:?}",
                    self.output_dir.display(),
                    e
                )
            })?;
        }

        let supports_symlinks = system_supports_symlinks(&self.output_dir)?;

        for (src, dest) in &self.runfiles {
            let abs_dest = self.output_dir.join(dest);
            if let Some(parent) = abs_dest.parent() {
                if !parent.exists() {
                    std::fs::create_dir_all(parent).map_err(|e| {
                        format!(
                            "Failed to create parent directory '{}' for '{}' with {:?}",
                            parent.display(),
                            abs_dest.display(),
                            e
                        )
                    })?;
                }
            }

            if supports_symlinks {
                let abs_src = std::env::current_dir().unwrap().join(src);

                match symlink(&abs_src, &abs_dest) {
                    Ok(()) => {}
                    Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                        if Self::is_mergeable_metadata(dest) {
                            Self::merge_metadata_file(&abs_dest, &abs_src)?;
                        }
                    }
                    Err(e) => {
                        return Err(format!(
                            "Failed to link `{} -> {}` with {:?}",
                            abs_src.display(),
                            abs_dest.display(),
                            e
                        ));
                    }
                }
            } else if abs_dest.exists() {
                if Self::is_mergeable_metadata(dest) {
                    Self::merge_metadata_file(&abs_dest, src)?;
                }
            } else {
                std::fs::copy(src, &abs_dest).map_err(|e| {
                    format!(
                        "Failed to copy `{} -> {}` with {:?}",
                        src.display(),
                        abs_dest.display(),
                        e
                    )
                })?;
            }
        }
        Ok(())
    }

    /// Tear down the runfiles directory, materializing retained entries as real files.
    ///
    /// Removes every entry created by [`Self::create_runfiles_dir`] (symlinks, plus the
    /// real files produced by merged metadata). For entries whose destination matches a
    /// user-defined suffix, the source is then copied into place so the file survives
    /// after the runfiles tree is gone. Skips entries whose destination was already
    /// processed (from runfiles collisions).
    fn drain_runfiles_dir_unix(&self) -> Result<(), String> {
        let mut processed: HashSet<String> = HashSet::new();

        for (src, dest) in &self.runfiles {
            if !processed.insert(dest.clone()) {
                continue;
            }

            let abs_dest = self.output_dir.join(dest);

            if !abs_dest.exists() && !abs_dest.is_symlink() {
                continue;
            }

            if abs_dest.is_symlink() {
                remove_symlink(&abs_dest).map_err(|e| {
                    format!(
                        "Failed to delete symlink '{}' with {:?}",
                        abs_dest.display(),
                        e
                    )
                })?;
            } else {
                std::fs::remove_file(&abs_dest).map_err(|e| {
                    format!(
                        "Failed to delete file '{}' with {:?}",
                        abs_dest.display(),
                        e
                    )
                })?;
            }

            if !self
                .filename_suffixes_to_retain
                .iter()
                .any(|suffix| dest.ends_with(suffix))
            {
                let mut dir = abs_dest.parent().map(Path::to_path_buf);
                while let Some(parent) = dir {
                    if parent == self.output_dir {
                        break;
                    }
                    if is_dir_empty(&parent).map_err(|e| {
                        format!("Failed to determine if directory was empty with: {:?}", e)
                    })? {
                        std::fs::remove_dir(&parent).map_err(|e| {
                            format!(
                                "Failed to delete directory {} with {:?}",
                                parent.display(),
                                e
                            )
                        })?;
                        dir = parent.parent().map(Path::to_path_buf);
                    } else {
                        break;
                    }
                }
                continue;
            }

            std::fs::copy(src, &abs_dest).map_err(|e| {
                format!(
                    "Failed to copy `{} -> {}` with {:?}",
                    src.display(),
                    abs_dest.display(),
                    e
                )
            })?;
        }

        Ok(())
    }

    /// Tear down the runfiles directory, leaving retained entries in place.
    ///
    /// The Windows implementation assumes symlinks are not supported and real files will
    /// have been copied into the runfiles directory by [`Self::create_runfiles_dir`], so
    /// retained entries need no further work — only the non-retained entries are deleted.
    fn drain_runfiles_dir_windows(&self) -> Result<(), String> {
        let mut processed: HashSet<String> = HashSet::new();

        for dest in self.runfiles.values() {
            if !processed.insert(dest.clone()) {
                continue;
            }

            if !self
                .filename_suffixes_to_retain
                .iter()
                .any(|suffix| dest.ends_with(suffix))
            {
                continue;
            }

            let abs_dest = self.output_dir.join(dest);
            if abs_dest.exists() {
                std::fs::remove_file(&abs_dest).map_err(|e| {
                    format!("Failed to remove file {} with {:?}", abs_dest.display(), e)
                })?;
            }
        }
        Ok(())
    }

    /// Tear down the runfiles directory, keeping only entries whose destination matches
    /// a user-defined suffix. Retained entries are left as real files in `out_dir`.
    pub fn drain_runfiles_dir(&self, out_dir: &Path) -> Result<(), String> {
        if cfg!(target_family = "windows") {
            // If symlinks are supported then symlinks will have been used.
            let supports_symlinks = system_supports_symlinks(&self.output_dir)?;
            if supports_symlinks {
                self.drain_runfiles_dir_unix()?;
            } else {
                self.drain_runfiles_dir_windows()?;
            }
        } else {
            self.drain_runfiles_dir_unix()?;
        }

        // If the runfiles dir contains no files, add an empty file to avoid
        // an upstream Bazel bug where tree artifacts with only empty
        // subdirectories are considered "not created" in remote execution.
        // https://github.com/bazelbuild/bazel/issues/28286
        if !dir_contains_files(&self.output_dir) {
            std::fs::write(self.output_dir.join(".empty"), "").unwrap_or_else(|e| {
                panic!(
                    "Failed to write empty file to runfiles dir `{}`\n{:?}",
                    self.output_dir.display(),
                    e
                )
            })
        }

        // Due to the symlinks in `CARGO_MANIFEST_DIR`, some build scripts
        // may have placed symlinks over real files in `OUT_DIR`. To counter
        // this, all non-relative symlinks are resolved.
        replace_symlinks_in_out_dir(out_dir)
    }
}

/// Iterates over the given directory recursively and resolves any symlinks
///
/// Symlinks shouldn't present in `out_dir` as those amy contain paths to sandboxes which doesn't exists anymore.
/// Therefore, bazel will fail because of dangling symlinks.
fn replace_symlinks_in_out_dir(out_dir: &Path) -> Result<(), String> {
    if out_dir.is_dir() {
        let out_dir_paths = std::fs::read_dir(out_dir).map_err(|e| {
            format!(
                "Failed to read directory `{}` with {:?}",
                out_dir.display(),
                e
            )
        })?;
        for entry in out_dir_paths {
            let entry =
                entry.map_err(|e| format!("Failed to read directory entry with  {:?}", e,))?;
            let path = entry.path();

            if path.is_symlink() {
                let target_path = std::fs::read_link(&path).map_err(|e| {
                    format!("Failed to read symlink `{}` with {:?}", path.display(), e,)
                })?;
                // we don't want to replace relative symlinks
                if target_path.is_relative() {
                    continue;
                }
                std::fs::remove_file(&path)
                    .map_err(|e| format!("Failed remove file `{}` with {:?}", path.display(), e))?;
                std::fs::copy(&target_path, &path).map_err(|e| {
                    format!(
                        "Failed to copy `{} -> {}` with {:?}",
                        target_path.display(),
                        path.display(),
                        e
                    )
                })?;
            } else if path.is_dir() {
                replace_symlinks_in_out_dir(&path).map_err(|e| {
                    format!(
                        "Failed to normalize nested directory `{}` with {}",
                        path.display(),
                        e,
                    )
                })?;
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {

    use std::fs;
    use std::io::Write;

    use super::*;

    fn prepare_output_dir_with_symlinks() -> PathBuf {
        let test_tmp = PathBuf::from(std::env::var("TEST_TMPDIR").unwrap());
        let out_dir = test_tmp.join("out_dir");
        fs::create_dir(&out_dir).unwrap();
        let nested_dir = out_dir.join("nested");
        fs::create_dir(nested_dir).unwrap();

        let temp_dir_file = test_tmp.join("outside.txt");
        let mut file = fs::File::create(&temp_dir_file).unwrap();
        file.write_all(b"outside world").unwrap();
        // symlink abs path outside of the out_dir
        symlink(&temp_dir_file, &out_dir.join("outside.txt")).unwrap();

        let inside_dir_file = out_dir.join("inside.txt");
        let mut file = fs::File::create(inside_dir_file).unwrap();
        file.write_all(b"inside world").unwrap();
        // symlink relative next to the file in the out_dir
        symlink(
            &PathBuf::from("inside.txt"),
            &out_dir.join("inside_link.txt"),
        )
        .unwrap();
        // symlink relative within a subdir in the out_dir
        symlink(
            &PathBuf::from("..").join("inside.txt"),
            &out_dir.join("nested").join("inside_link.txt"),
        )
        .unwrap();

        out_dir
    }

    #[test]
    fn source_directory_becomes_real_directories() {
        let test_tmp =
            PathBuf::from(std::env::var("TEST_TMPDIR").unwrap()).join("source_directory");
        let src = test_tmp.join("crate/src");
        fs::create_dir_all(src.join("nested")).unwrap();
        fs::write(src.join("a.c"), "a").unwrap();
        fs::write(src.join("nested/b.c"), "b").unwrap();
        let output_dir = test_tmp.join("out.crf");
        let params = test_tmp.join("params");
        fs::write(
            &params,
            format!("{}\n\n{}=m/src\n", output_dir.display(), src.display()),
        )
        .unwrap();

        let maker = RunfilesMaker::from_param_file(&format!("@{}", params.display()));
        maker.create_runfiles_dir().unwrap();

        let nested = output_dir.join("m/src/nested");
        assert!(!output_dir.join("m/src").is_symlink());
        assert!(!nested.is_symlink());
        assert_eq!(fs::read_to_string(nested.join("b.c")).unwrap(), "b");
        assert_eq!(
            fs::read_to_string(output_dir.join("m/src/a.c")).unwrap(),
            "a"
        );

        let out_dir = test_tmp.join("out_dir");
        fs::create_dir(&out_dir).unwrap();
        maker.drain_runfiles_dir(&out_dir).unwrap();

        // Without symlinks, Windows has copies, and draining keeps those (#4266).
        if system_supports_symlinks(&test_tmp).unwrap() {
            assert!(!output_dir.join("m/src/a.c").exists());
            assert!(!nested.join("b.c").exists());
        }
        assert_eq!(fs::read_to_string(src.join("nested/b.c")).unwrap(), "b");
    }

    #[cfg(any(target_family = "windows", target_family = "unix"))]
    #[test]
    fn replace_symlinks_in_out_dir() {
        let out_dir = prepare_output_dir_with_symlinks();
        super::replace_symlinks_in_out_dir(&out_dir).unwrap();

        // this should be replaced because it is an absolute symlink
        let file_path = out_dir.join("outside.txt");
        assert!(!file_path.is_symlink());
        let contents = fs::read_to_string(file_path).unwrap();
        assert_eq!(contents, "outside world");

        // this is the file created inside the out_dir
        let file_path = out_dir.join("inside.txt");
        assert!(!file_path.is_symlink());
        let contents = fs::read_to_string(file_path).unwrap();
        assert_eq!(contents, "inside world");

        // this is the symlink in the out_dir
        let file_path = out_dir.join("inside_link.txt");
        assert!(file_path.is_symlink());
        let contents = fs::read_to_string(file_path).unwrap();
        assert_eq!(contents, "inside world");

        // this is the symlink in the out_dir under another directory which refers to ../inside.txt
        let file_path = out_dir.join("nested").join("inside_link.txt");
        assert!(file_path.is_symlink());
        let contents = fs::read_to_string(file_path).unwrap();
        assert_eq!(contents, "inside world");
    }
}
