#![cfg(feature = "cli")]

use std::fs;
use std::path::PathBuf;
use std::process::{Command, Output};

fn temp_home(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("ripcord-help-{}-{name}", std::process::id()));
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
fn subcommand_help_flags_never_mean_success() {
    let home = temp_home("flags");
    for cmd in [
        "setup", "pair", "ask", "wait", "notify", "devices", "unpair", "doctor", "grant",
    ] {
        for flag in ["-h", "--help"] {
            let out = run(&home, &[cmd, flag]);
            assert_eq!(out.status.code(), Some(3), "{cmd} {flag}");
        }
    }
    let cases: [&[&str]; 4] = [
        &["ask", "--json", "-hard reset of main"],
        &["ask", "Deploy", "--help"],
        &["notify", "-hourly backup failed"],
        &["unpair", "-hacked phone"],
    ];
    for args in cases {
        let out = run(&home, args);
        assert_eq!(out.status.code(), Some(3), "{args:?}");
        assert!(out.stdout.is_empty(), "{args:?}");
    }
}

#[test]
fn help_stays_available() {
    let home = temp_home("available");
    let out = run(&home, &["help", "ask"]);
    assert_eq!(out.status.code(), Some(0));
    assert!(String::from_utf8_lossy(&out.stdout).contains("Usage: ripcord ask"));
    assert_eq!(run(&home, &["--help"]).status.code(), Some(0));
    assert_eq!(run(&home, &["--version"]).status.code(), Some(0));
}

#[test]
fn dashes_pass_hyphen_titles() {
    let home = temp_home("dashes");
    let out = run(&home, &["ask", "--json", "--", "-hard reset of main"]);
    assert_eq!(out.status.code(), Some(3));
    assert!(String::from_utf8_lossy(&out.stdout).contains("not_paired"));
}

#[test]
fn pair_and_setup_help_name_the_default_hub() {
    for command in ["pair", "setup"] {
        let out = run(&temp_home("pairhelp"), &["help", command]);
        assert_eq!(out.status.code(), Some(0), "{command}");
        assert!(String::from_utf8_lossy(&out.stdout).contains("https://hub.getripcord.app"));
    }
}

#[test]
fn setup_comes_first_in_the_help() {
    let out = run(&temp_home("order"), &["--help"]);
    let text = String::from_utf8_lossy(&out.stdout).into_owned();
    let at = |command: &str| text.find(&format!("\n  {command} ")).unwrap_or(usize::MAX);
    assert!(at("setup") < at("pair"), "{text}");
}

#[test]
fn grant_help_lists_list_and_revoke() {
    let home = temp_home("grant");
    let out = run(&home, &["help", "grant"]);
    assert_eq!(out.status.code(), Some(0));
    let text = String::from_utf8_lossy(&out.stdout);
    assert!(text.contains("Usage: ripcord grant"), "{text}");
    assert!(text.contains("list"), "{text}");
    assert!(text.contains("revoke"), "{text}");
    for args in [&["grant", "list", "-h"][..], &["grant", "revoke", "--help"]] {
        assert_eq!(run(&home, args).status.code(), Some(3), "{args:?}");
    }
}
