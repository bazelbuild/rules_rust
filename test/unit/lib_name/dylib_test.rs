#[test]
fn test_greeting() {
    assert_eq!(dylib_custom_name::greeting(), "Hello");
}
