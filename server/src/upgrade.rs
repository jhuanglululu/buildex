//! Copies the worlds that a server on an earlier simc saved to a new data folder, in the format that
//! this one reads.
//!
//! `cargo run --release --bin upgrade -- OUTPUT [--data FOLDER]` makes the folder OUTPUT, with
//! everything that is in the data folder. That one stays as it is. Stop the server first.

use std::error::Error;
use std::path::PathBuf;

use simc::proto::RegistriesBuilder;
use simc::upgrade::Upgrade;

fn main() -> Result<(), Box<dyn Error + Send + Sync>> {
    let (mut output, mut data) = (None, PathBuf::from("run"));
    let mut words = std::env::args().skip(1);
    while let Some(word) = words.next() {
        match word.as_str() {
            "--data" => data = words.next().ok_or("--data needs a value")?.into(),
            _ if word.starts_with('-') || output.is_some() => {
                return Err(format!("unknown argument {word}").into());
            }
            _ => output = Some(PathBuf::from(word)),
        }
    }
    let output = output.ok_or("give the folder to make")?;
    let (registries, _) = RegistriesBuilder::vanilla().build();
    let upgrade = Upgrade::open(&data, &output, &registries)?;
    let content = upgrade.content();
    upgrade.finish(content)?;
    println!("Wrote {} to {}", data.display(), output.display());
    Ok(())
}
