#![cfg(feature = "cli")]
mod support;

use ripcord::sender::store::Home;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::{Command, Output};
use support::sample_link;

fn temp_home(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("ripcord-cli-{}-{name}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    dir
}

fn run(home: &PathBuf, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_ripcord"))
        .args(args)
        .env_clear()
        .env("RIPCORD_HOME", home)
        .output()
        .unwrap()
}

#[test]
fn version_and_help_exit_zero() {
    let home = temp_home("version");
    let out = run(&home, &["--version"]);
    assert_eq!(out.status.code(), Some(0));
    assert_eq!(String::from_utf8_lossy(&out.stdout), "ripcord 1.2.0\n");
    let out = run(&home, &["--help"]);
    assert_eq!(out.status.code(), Some(0));
}

#[test]
fn usage_errors_exit_three() {
    let home = temp_home("usage");
    assert_eq!(run(&home, &["--nope"]).status.code(), Some(3));
    assert_eq!(run(&home, &[]).status.code(), Some(3));
}

#[test]
fn devices_on_a_new_home() {
    let home = temp_home("new");
    let out = run(&home, &["devices"]);
    assert_eq!(out.status.code(), Some(0));
    assert_eq!(String::from_utf8_lossy(&out.stdout), "No paired devices.\n");
    assert!(!home.exists());
}

#[test]
fn devices_lists_links() {
    let home = temp_home("list");
    Home::at(&home)
        .save_links(&[sample_link("Test iPhone", "https://hub.example.com")])
        .unwrap();
    let out = run(&home, &["devices"]);
    assert_eq!(out.status.code(), Some(0));
    assert_eq!(
        String::from_utf8_lossy(&out.stdout),
        "1  Test iPhone  https://hub.example.com  paired 2026-11-25\n"
    );
    fs::remove_dir_all(&home).unwrap();
}

#[test]
fn devices_refuses_exposed_files() {
    let home = temp_home("exposed");
    Home::at(&home)
        .save_links(&[sample_link("Test iPhone", "https://hub.example.com")])
        .unwrap();
    fs::set_permissions(home.join("links.json"), fs::Permissions::from_mode(0o644)).unwrap();
    let out = run(&home, &["devices"]);
    assert_eq!(out.status.code(), Some(3));
    assert!(String::from_utf8_lossy(&out.stderr).contains("chmod 600"));
    fs::remove_dir_all(&home).unwrap();
}
