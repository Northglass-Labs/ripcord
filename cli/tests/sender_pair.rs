#![cfg(feature = "cli")]
//! The pairing flow, as far as it can be checked without a hub.

mod fakehub;

use fakehub::closed_port_url;
use ripcord::pairing::PairingInvite;
use ripcord::sender::hub::HubClient;
use ripcord::sender::pair::{DEFAULT_HUB, PairError, PairUi, choose_hub, pair};
use ripcord::sender::store::Home;

struct NoUi;

impl PairUi for NoUi {
    fn show_invite(&mut self, _invite: &PairingInvite) {
        panic!("no invite may be shown");
    }
    fn confirm(&mut self, _name: &str, _code: &str) -> Result<bool, String> {
        panic!("no confirmation may be asked");
    }
}

#[test]
fn invalid_sender_names_are_refused() {
    let parent = std::env::temp_dir().join(format!("ripcord-pair-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&parent);
    let dir = parent.join("home");
    let hub = HubClient::new(&closed_port_url()).unwrap();
    for name in ["".to_owned(), "a".repeat(65)] {
        let result = pair(&Home::at(&dir), &hub, &name, &mut NoUi);
        assert!(matches!(result, Err(PairError::InvalidName)), "{result:?}");
        assert!(!dir.exists(), "the home must not be created");
    }
}

#[test]
fn default_hub_is_the_production_hub() {
    assert_eq!(DEFAULT_HUB, "https://hub.getripcord.app");
    assert!(ripcord::pairing::is_canonical_hub_url(DEFAULT_HUB));
    assert_eq!(choose_hub(None, None), DEFAULT_HUB);
    assert_eq!(choose_hub(None, Some(String::new())), DEFAULT_HUB);
    let env = Some("https://hub.example.com".to_owned());
    assert_eq!(choose_hub(None, env.clone()), "https://hub.example.com");
    assert_eq!(
        choose_hub(Some(String::new()), env.clone()),
        "https://hub.example.com"
    );
    assert_eq!(
        choose_hub(Some("https://flag.example.com".into()), env),
        "https://flag.example.com"
    );
}
