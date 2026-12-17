//! A library which locates its `data` with the runfiles library, the same way
//! for a native binary and for a `.wasm` module.

use std::path::PathBuf;

use runfiles::{rlocation, Runfiles};

/// The location of the `data` file of this library.
pub fn runfile_data() -> PathBuf {
    let runfiles = Runfiles::current().expect("Failed to locate runfiles");
    rlocation!(runfiles, env!("RUNFILE_DATA")).expect("Failed to locate runfile")
}
