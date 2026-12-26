//! A failure as the protocol reports it.

use serde_json::{Map, Value};

#[derive(Debug)]
pub struct Error {
    pub code: &'static str,
    pub message: String,
    /// Fields beside the code and the message.
    pub details: Map<String, Value>,
}

pub type Result<T> = std::result::Result<T, Error>;

impl Error {
    pub fn new(code: &'static str, message: impl Into<String>) -> Error {
        Error {
            code,
            message: message.into(),
            details: Map::new(),
        }
    }

    pub fn params(message: impl Into<String>) -> Error {
        Error::new("invalid_params", message)
    }
}

/// `1 cell`, `2 cells`.
pub fn count(count: usize, one: &str, many: &str) -> String {
    format!("{count} {}", if count == 1 { one } else { many })
}

/// The names there are, for a message about one that isn't: `existing regions: a, b`.
pub fn existing<'a>(plural: &str, names: impl IntoIterator<Item = &'a str>) -> String {
    let names: Vec<&str> = names.into_iter().collect();
    match names.len() {
        0 => format!("the world has no {plural}"),
        1..=8 => format!("existing {plural}: {}", names.join(", ")),
        all => format!(
            "existing {plural} include {} ({all} in all)",
            names[..8].join(", ")
        ),
    }
}
