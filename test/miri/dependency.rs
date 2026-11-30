include!(concat!(env!("OUT_DIR"), "/value.rs"));

pub fn answer() -> u32 {
    assert!(cfg!(miri));
    assert!(cfg!(from_build_script));
    assert_eq!(env!("MIRI_BUILD_SCRIPT"), "value-from-build-script");
    VALUE
}
