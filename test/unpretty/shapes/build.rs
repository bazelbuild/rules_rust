//! A build script whose outputs its crate expands.

use std::path::PathBuf;

fn main() {
    let out_dir = PathBuf::from(std::env::var("OUT_DIR").unwrap());
    std::fs::write(
        out_dir.join("generated.rs"),
        "pub const GENERATED: u32 = 42;\n",
    )
    .unwrap();
    println!("cargo:rustc-env=FROM_BUILD_SCRIPT=42");
    println!("cargo:rustc-cfg=from_build_script");
}
