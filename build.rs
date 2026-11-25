use std::process::Command;

fn main() {
    println!("cargo:rerun-if-changed=Sources");
    println!("cargo:rerun-if-changed=Resources");
    println!("cargo:rerun-if-changed=scripts/build-mac.sh");
    println!("cargo:rerun-if-changed=scripts/generate_audio.py");
    let status = Command::new("bash").arg("scripts/build-mac.sh").status().expect("Could not start the Swift build");
    assert!(status.success(), "The native SwiftUI build failed");
}
