use std::{env, fs, path::PathBuf};

fn main() {
    fs::write(
        PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("value.rs"),
        "pub const VALUE: u32 = 42;",
    )
    .unwrap();
    println!("cargo:rustc-env=MIRI_BUILD_SCRIPT=value-from-build-script");
    println!("cargo:rustc-cfg=from_build_script");
    println!("cargo:rustc-check-cfg=cfg(from_build_script)");
}
