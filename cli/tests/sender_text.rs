#![cfg(feature = "cli")]

use ripcord::sender::text::*;

#[test]
fn display_name_neutralizes_terminal_controls() {
    assert_eq!(display_name("Phone\u{1b}[2J"), "Phone\u{fffd}[2J");
    assert_eq!(display_name("\u{202e}enohp"), "\u{fffd}enohp");
    assert_eq!(display_name("a\u{85}b"), "a\u{fffd}b");
    assert_eq!(display_name("   "), "(no name)");
    assert_eq!(display_name(&"x".repeat(70)), "x".repeat(64));
    assert_eq!(display_name("Test iPhone"), "Test iPhone");
}

#[test]
fn sender_names_follow_the_hub_rule() {
    assert!(valid_sender_name("studio mac"));
    assert!(valid_sender_name(&"é".repeat(64)));
    assert!(!valid_sender_name(""));
    assert!(!valid_sender_name("   "));
    assert!(!valid_sender_name(&"a".repeat(65)));
    assert!(!valid_sender_name("a\u{7}"));
    assert!(!valid_sender_name("a\u{9f}"));
}

#[test]
fn codes_are_shown_in_two_groups() {
    assert_eq!(format_code("536990"), "536 990");
    assert_eq!(format_code("000042"), "000 042");
}

#[test]
fn utc_dates() {
    assert_eq!(utc_date(0), "1970-01-01");
    assert_eq!(utc_date(951782400), "2000-02-29");
    assert_eq!(utc_date(1795581172), "2026-11-25");
}

#[test]
fn fields_split_at_the_first_equals() {
    let f = parse_field("Agent=Claude").unwrap();
    assert_eq!((f.k.as_str(), f.v.as_str()), ("Agent", "Claude"));
    let f = parse_field("cmd=a=b").unwrap();
    assert_eq!((f.k.as_str(), f.v.as_str()), ("cmd", "a=b"));
    let f = parse_field("k=").unwrap();
    assert_eq!((f.k.as_str(), f.v.as_str()), ("k", ""));
    let f = parse_field(" k =v").unwrap();
    assert_eq!((f.k.as_str(), f.v.as_str()), ("k", "v"));
    for bad in ["=v", "  =v", "novalue"] {
        assert_eq!(parse_field(bad).unwrap_err(), "fields look like key=value");
    }
}

const URI: &str = "ripcord://pair?v=1&hub=https://hub.example.com&p=pairing-0001&s=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8&spk=BDSUeLbTqaI6EXGN03Cz_FP3o3OPkzZwPHV4SLHmLDt5YZhr1NFyUR9F7QKE5dWN3c8slhFqMM-QRPTZEqyYy3k";

#[test]
fn qr_codes_render_as_blocks() {
    let plain = qr_text(URI, false);
    let lines: Vec<&str> = plain.lines().collect();
    assert!(lines.len() > 20);
    let width = lines[0].chars().count();
    for line in &lines {
        assert_eq!(line.chars().count(), width);
        assert!(line.chars().all(|c| matches!(c, ' ' | '▀' | '▄' | '█')));
    }
    for line in qr_text(URI, true).lines() {
        assert!(line.starts_with("\u{1b}[30;47m"));
        assert!(line.ends_with("\u{1b}[0m"));
    }
}

#[test]
fn default_sender_name_is_valid() {
    assert!(valid_sender_name(&default_sender_name()));
}
