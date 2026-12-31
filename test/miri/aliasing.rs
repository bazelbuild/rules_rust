#[test]
fn invalid_destroy_aliasing() {
    trait Config {}
    struct Inner;
    impl Config for Inner {}
    let inner: Box<dyn Config> = Box::new(Inner);
    let raw = Box::into_raw(Box::new(inner)) as *mut *mut dyn Config;
    // This drops both boxes in an ordinary run, but the raw read after
    // reconstructing the outer Box violates Stacked Borrows.
    unsafe {
        let _outer = Box::from_raw(raw);
        let _inner = Box::from_raw(*raw);
    }
}
