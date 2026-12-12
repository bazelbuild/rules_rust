//! Checks that a tool copied into a generated sysroot is the same file.

use std::fs;
use std::path::PathBuf;

fn rlocation(var: &str) -> PathBuf {
    let runfiles = runfiles::Runfiles::create().unwrap();
    let path = std::env::var(var).unwrap();
    runfiles::rlocation!(runfiles, &path).unwrap_or_else(|| panic!("{var}={path} is not a runfile"))
}

#[test]
fn copy_has_the_same_bytes() {
    let original = fs::read(rlocation("ORIGINAL")).unwrap();
    let copy = fs::read(rlocation("COPY")).unwrap();

    // The generated file is only a useful original if it has every byte value.
    for byte in 0..=u8::MAX {
        assert!(original.contains(&byte), "the fixture has no {byte:#04x}");
    }

    assert_eq!(original.len(), copy.len(), "the copy has a different size");
    if let Some(offset) = original.iter().zip(&copy).position(|(a, b)| a != b) {
        panic!(
            "the copy differs at byte {offset}: {:#04x} became {:#04x}",
            original[offset], copy[offset]
        );
    }
}

#[cfg(unix)]
#[test]
fn copy_is_executable() {
    use std::os::unix::fs::PermissionsExt;

    let mode = fs::metadata(rlocation("COPY"))
        .unwrap()
        .permissions()
        .mode();
    assert_ne!(mode & 0o111, 0, "the copy is not executable: {mode:o}");
}
