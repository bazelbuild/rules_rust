cfg_if::cfg_if! {
    if #[cfg(any())] {
        pub const ANSWER: u32 = 0;
    } else {
        pub const ANSWER: u32 = 42;
    }
}

#[cfg(test)]
mod test {
    #[test]
    fn test() {
        assert_eq!(super::ANSWER, 42);
    }
}
