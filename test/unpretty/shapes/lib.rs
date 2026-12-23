//! A library with a macro to expand.

/// The answer, through a macro.
pub fn answer() -> String {
    format!("{}", 42)
}

#[cfg(test)]
mod test {
    use super::*;

    #[test]
    fn answers() {
        assert_eq!("42", answer());
    }
}
