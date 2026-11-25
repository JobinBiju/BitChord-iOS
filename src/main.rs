// Craft Anything's selected desktop runner uses Cargo. The complete app is SwiftUI;
// this small adapter launches the native bundle and forwards diagnostic arguments.
use std::os::unix::process::CommandExt;
use std::path::PathBuf;
use std::process::Command;

fn main() {
    let adjacent = std::env::current_exe().ok().and_then(|p| p.parent().map(|p| p.join("BitChord.app/Contents/MacOS/BitChord")));
    let source = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("build/BitChord.app/Contents/MacOS/BitChord");
    let program = adjacent.filter(|p| p.exists()).unwrap_or(source);
    let error = Command::new(&program).args(std::env::args_os().skip(1)).exec();
    eprintln!("Could not open BitChord at {}: {}", program.display(), error);
    std::process::exit(1);
}
