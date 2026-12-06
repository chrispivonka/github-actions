//! A crate small enough to check in seconds.

/// Greets `name`.
pub fn greet(name: &str) -> String {
    format!("Hello, {name}!")
}

#[cfg(test)]
mod tests {
    use super::greet;

    #[test]
    fn greets() {
        assert_eq!(greet("Latitude"), "Hello, Latitude!");
    }
}
