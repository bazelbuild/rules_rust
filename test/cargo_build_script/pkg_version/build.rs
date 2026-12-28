fn main() {
    println!(
        "cargo:rustc-env=COMPILED_VERSION={}",
        env!("CARGO_PKG_VERSION")
    );
    println!(
        "cargo:rustc-env=RUN_VERSION={}",
        std::env::var("CARGO_PKG_VERSION").unwrap()
    );
}
