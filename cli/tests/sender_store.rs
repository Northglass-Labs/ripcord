#![cfg(feature = "cli")]
mod support;

use ripcord::encoding::b64url_encode;
use ripcord::sender::store::{Home, StoreError, is_token};
use std::ffi::OsStr;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use support::sample_link;

fn temp_path(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("ripcord-store-{}-{name}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    dir
}

fn mode(path: &Path) -> u32 {
    fs::metadata(path).unwrap().permissions().mode() & 0o777
}

fn chmod(path: &Path, mode: u32) {
    fs::set_permissions(path, fs::Permissions::from_mode(mode)).unwrap();
}

fn os(s: &str) -> Option<&OsStr> {
    Some(OsStr::new(s))
}

#[test]
fn home_resolution_order() {
    let all = Home::from_values(os("/f"), os("/x"), os("/h")).unwrap();
    assert_eq!(all.dir(), Path::new("/f"));
    let xdg = Home::from_values(None, os("/x"), os("/h")).unwrap();
    assert_eq!(xdg.dir(), Path::new("/x/ripcord"));
    let home = Home::from_values(None, None, os("/h")).unwrap();
    assert_eq!(home.dir(), Path::new("/h/.config/ripcord"));
    let empty = Home::from_values(os(""), os("/x"), os("/h")).unwrap();
    assert_eq!(empty.dir(), Path::new("/x/ripcord"));
    assert!(matches!(
        Home::from_values(None, os(""), None),
        Err(StoreError::NoHome)
    ));
}

#[test]
fn creates_a_private_home_and_key() {
    let dir = temp_path("key");
    let home = Home::at(&dir);
    assert!(home.load_key().unwrap().is_none());
    assert!(!dir.exists());
    let key = home.load_or_create_key().unwrap();
    assert_eq!(mode(&dir), 0o700);
    let file = dir.join("sender-key");
    assert_eq!(mode(&file), 0o600);
    let text = fs::read_to_string(&file).unwrap();
    assert_eq!(text.len(), 44);
    assert!(text.ends_with('\n'));
    let again = home.load_or_create_key().unwrap();
    assert_eq!(
        key.verifying_key().to_sec1(),
        again.verifying_key().to_sec1()
    );
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn refuses_files_others_can_read() {
    let dir = temp_path("exposed");
    let home = Home::at(&dir);
    home.load_or_create_key().unwrap();
    home.save_links(&[sample_link("Test iPhone", "https://hub.example.com")])
        .unwrap();
    chmod(&dir.join("sender-key"), 0o644);
    let err = home.load_key().err().unwrap();
    assert!(matches!(err, StoreError::Exposed { dir: false, .. }));
    assert!(err.to_string().contains("chmod 600"));
    chmod(&dir.join("links.json"), 0o640);
    let err = home.load_links().err().unwrap();
    assert!(matches!(err, StoreError::Exposed { dir: false, .. }));
    assert!(err.to_string().contains("chmod 600"));
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn refuses_a_group_writable_home() {
    let dir = temp_path("groupdir");
    let home = Home::at(&dir);
    home.load_or_create_key().unwrap();
    chmod(&dir, 0o770);
    for err in [
        home.load_links().err().unwrap(),
        home.load_key().err().unwrap(),
    ] {
        assert!(matches!(err, StoreError::Exposed { dir: true, .. }));
        assert!(err.to_string().contains("chmod 700"));
    }
    chmod(&dir, 0o700);
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn links_round_trip() {
    let dir = temp_path("links");
    let home = Home::at(&dir);
    let links = vec![
        sample_link("Test iPhone", "https://hub.example.com"),
        sample_link("Work iPad", "https://hub.example.com"),
    ];
    home.save_links(&links).unwrap();
    assert_eq!(home.load_links().unwrap(), links);
    let file = dir.join("links.json");
    assert_eq!(mode(&file), 0o600);
    let text = fs::read_to_string(&file).unwrap();
    assert!(text.starts_with(r#"{"v":1,"links":[{"hub":"#));
    assert!(text.ends_with('\n'));
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn links_are_written_atomically() {
    let dir = temp_path("atomic");
    let home = Home::at(&dir);
    home.save_links(&[]).unwrap();
    let tmp = dir.join("links.json.tmp");
    fs::write(&tmp, "junk").unwrap();
    chmod(&tmp, 0o644);
    home.save_links(&[sample_link("Test iPhone", "https://hub.example.com")])
        .unwrap();
    assert!(!tmp.exists());
    assert_eq!(mode(&dir.join("links.json")), 0o600);
    assert_eq!(home.load_links().unwrap().len(), 1);
    fs::remove_dir_all(&dir).unwrap();
}

fn with_link(edit: impl FnOnce(&mut serde_json::Value)) -> String {
    let link = sample_link("Test iPhone", "https://hub.example.com");
    let mut value = serde_json::json!({"v": 1, "links": [serde_json::to_value(&link).unwrap()]});
    edit(&mut value["links"][0]);
    value.to_string() + "\n"
}

#[test]
fn damaged_links_are_an_error() {
    let dir = temp_path("damaged");
    let home = Home::at(&dir);
    assert_eq!(home.load_links().unwrap(), vec![]);
    home.save_links(&[]).unwrap();
    let file = dir.join("links.json");
    let bad_kem = b64url_encode(&[4u8; 64]);
    let cases = vec![
        "not json\n".to_owned(),
        "{\"v\":2,\"links\":[]}\n".to_owned(),
        with_link(|l| l["inbox_id"] = "../x".into()),
        with_link(|l| l["sender_token"] = "A".repeat(42).into()),
        with_link(|l| l["device_kem_pub"] = bad_kem.clone().into()),
        with_link(|l| l["hub"] = "http://hub.example.com".into()),
        with_link(|l| l["device_name"] = "".into()),
    ];
    for text in cases {
        fs::write(&file, &text).unwrap();
        chmod(&file, 0o600);
        let err = home.load_links().err().unwrap_or_else(|| panic!("{text}"));
        assert!(
            matches!(err, StoreError::Damaged { what: "links", .. }),
            "{text}"
        );
        assert!(err.to_string().contains("remove it and pair again"));
    }
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn a_damaged_key_is_an_error() {
    let dir = temp_path("badkey");
    let home = Home::at(&dir);
    home.load_or_create_key().unwrap();
    let file = dir.join("sender-key");
    for text in ["abc\n".to_owned(), b64url_encode(&[0u8; 32]) + "\n"] {
        fs::write(&file, text).unwrap();
        chmod(&file, 0o600);
        assert!(matches!(
            home.load_key(),
            Err(StoreError::Damaged {
                what: "sender key",
                ..
            })
        ));
    }
    fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn secrets_stay_out_of_debug() {
    let link = sample_link("Test iPhone", "https://hub.example.com");
    let text = format!("{link:?}");
    assert!(!text.contains(&link.sender_token));
    assert!(text.contains("Test iPhone"));
}

#[test]
fn tokens_are_43_character_base64url() {
    assert!(is_token(&b64url_encode(&[7u8; 32])));
    assert!(!is_token(&"A".repeat(42)));
    assert!(!is_token(&"A".repeat(44)));
    assert!(!is_token(&format!("{}+", "A".repeat(42))));
    assert!(!is_token(&format!("{}/", "A".repeat(42))));
    assert!(!is_token(&format!("{}=", "A".repeat(42))));
}
