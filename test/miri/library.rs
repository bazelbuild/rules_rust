#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};
    include!(concat!(env!("OUT_DIR"), "/value.rs"));

    #[test]
    fn dependencies_build_scripts_and_proc_macros() {
        assert_eq!(VALUE, 42);
        let feature_value = if cfg!(feature = "test_feature") {
            42
        } else {
            0
        };
        assert_eq!(VALUE, feature_value);
        assert_eq!(env!("MIRI_BUILD_SCRIPT"), "value-from-build-script");
        assert_eq!(env!("MIRI_SOURCE_ENV"), "source environment");
        assert_eq!(env!("MIRI_ENV_FILE"), "with spaces and 'quotes'");
        let expected_dependency = if cfg!(miri) { VALUE } else { 0 };
        assert_eq!(renamed_dependency::answer(), expected_dependency);
        assert_eq!(renamed_dependency::macro_answer!(), VALUE);
    }

    #[test]
    fn config_destroy_drops_inner_config() {
        static DROPPED: AtomicUsize = AtomicUsize::new(0);
        trait Config {}
        struct DroppingConfig;
        impl Config for DroppingConfig {}
        impl Drop for DroppingConfig {
            fn drop(&mut self) {
                DROPPED.fetch_add(1, Ordering::SeqCst);
            }
        }
        let config: Box<dyn Config> = Box::new(DroppingConfig);
        let raw = Box::into_raw(Box::new(config)).cast::<std::ffi::c_void>();
        unsafe { drop(Box::from_raw(raw.cast::<Box<dyn Config>>())) };
        assert_eq!(DROPPED.load(Ordering::SeqCst), 1);
    }
}
