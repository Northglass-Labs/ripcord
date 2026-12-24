#![cfg(feature = "cli")]
//! `ripcord pair` and `ripcord setup` decide whose answers count, so a person
//! at a terminal has to be there before a hub hears of it.
mod fakehub;

use fakehub::{FakeHub, json};
use std::fs::OpenOptions;
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

#[test]
fn without_a_terminal_no_hub_is_asked() {
    if OpenOptions::new()
        .read(true)
        .write(true)
        .open("/dev/tty")
        .is_ok()
    {
        eprintln!("skipped: this run has a terminal; the automatic checks have none");
        return;
    }
    let calls = Arc::new(AtomicUsize::new(0));
    let seen = Arc::clone(&calls);
    let hub = FakeHub::start(move |_| {
        seen.fetch_add(1, Ordering::SeqCst);
        json(404, r#"{"error":"not_found","message":"no"}"#)
    });
    let home = std::env::temp_dir().join(format!("ripcord-terminal-{}", std::process::id()));
    std::fs::create_dir_all(home.join(".claude")).unwrap();
    for command in ["pair", "setup"] {
        let out = Command::new(env!("CARGO_BIN_EXE_ripcord"))
            .args([command, "--hub", &hub.url])
            .env_clear()
            .env("HOME", &home)
            .env("RIPCORD_HOME", home.join("state"))
            .stdin(Stdio::null())
            .output()
            .unwrap();
        let text = String::from_utf8_lossy(&out.stderr).into_owned();
        assert_eq!(out.status.code(), Some(3), "{command}: {text}");
        assert!(text.contains("needs a terminal"), "{command}: {text}");
        assert!(out.stdout.is_empty(), "{command}");
    }
    assert_eq!(calls.load(Ordering::SeqCst), 0);
    assert!(!home.join(".claude/skills").exists());
    std::fs::remove_dir_all(&home).unwrap();
}
