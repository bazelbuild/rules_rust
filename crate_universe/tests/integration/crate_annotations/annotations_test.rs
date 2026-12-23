//! Verifies `crate.annotation` effects at compile, link, and run time.

use runfiles::{rlocation, Runfiles};

#[test]
fn no_build_script_links_extra_dep_without_running_build_script() {
    // The patched `build.rs` panics if executed, so reaching this test
    // confirms `gen_build_script = "off"` skipped it; returning `42` confirms
    // `deps = ["//:extra_dep"]` was compiled and linked into the crate.
    assert_eq!(no_build_script_crate::extra_dep_value(), 42);
}

#[test]
fn globs_crate_runs_build_script() {
    // `get_opt_level` and `get_out_dir` read `env!("BUILD_SCRIPT_*")` set by
    // the unpatched `build.rs`, confirming it ran and `gen_build_script = "off"`
    // stayed scoped to `crate_annotations_no_build_script`.
    assert!(!globs_crate::get_opt_level().is_empty());
    assert!(!globs_crate::get_out_dir().is_empty());
}

#[test]
fn globs_crate_includes_data_glob_files() {
    let (spoke_repo, _) = env!("GLOBS_CRATE_RLOCATIONPATH")
        .split_once('/')
        .expect("GLOBS_CRATE_RLOCATIONPATH must contain '<repo>/<path>'");
    assert!(
        !spoke_repo.is_empty(),
        "GLOBS_CRATE_RLOCATIONPATH must start with a non-empty repository name",
    );

    let r = Runfiles::current().expect("failed to initialize runfiles");
    for file in ["Cargo.toml", "Cargo.toml.orig"] {
        let runfile_path = format!("{spoke_repo}/{file}");
        let resolved = rlocation!(r, &runfile_path)
            .unwrap_or_else(|| panic!("failed to locate runfile {runfile_path}"));
        assert!(
            resolved.is_file(),
            "expected runfile {runfile_path} at {} to exist",
            resolved.display(),
        );
    }
}
