#[test]
fn build_script_is_compiled_with_the_package_version() {
    assert_eq!(env!("COMPILED_VERSION"), "1.2.3");
    assert_eq!(env!("RUN_VERSION"), "1.2.3");
}
