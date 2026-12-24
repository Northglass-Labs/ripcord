//! The hub client against the real local hub.

use crate::harness::hub_url;
use ripcord::card::Kind;
use ripcord::keys::SigningKey;
use ripcord::sender::hub::{HubClient, HubError, Submission};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

fn b64url(bytes: &[u8]) -> String {
    use base64::Engine;
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(bytes)
}

fn random_id() -> String {
    let mut buf = [0u8; 16];
    getrandom::fill(&mut buf).expect("system randomness");
    b64url(&buf)
}

fn random_token() -> String {
    let mut buf = [0u8; 32];
    getrandom::fill(&mut buf).expect("system randomness");
    b64url(&buf)
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn the_local_hub_is_healthy() {
    let health = HubClient::new(&hub_url()).unwrap().health().unwrap();
    assert!(health.ok);
    assert_eq!(health.service, "hub");
    assert_eq!(health.protocol, 1);
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs();
    assert!(health.time.abs_diff(now) <= 5, "{} vs {now}", health.time);
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn unknown_inboxes_are_not_found() {
    let client = HubClient::new(&hub_url()).unwrap();
    let (inbox, token, request) = (random_id(), random_token(), random_id());
    let err = client
        .wait_poll(&inbox, &token, &request, Duration::from_secs(40))
        .unwrap_err();
    assert!(
        matches!(&err, HubError::Status { status: 404, code, .. } if code == "not_found"),
        "{err:?}"
    );
    assert!(err.is_gone());

    // The hub checks the body's shape before it looks the inbox up, so `enc`
    // must be a real public key and `ct` at least a 16-byte tag.
    let enc = b64url(&SigningKey::generate().verifying_key().to_sec1());
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs();
    let submission = Submission {
        request_id: request,
        sender_id: random_id(),
        kind: Kind::Notice,
        expires_at: now + 300,
        enc,
        ct: b64url(&[0u8; 32]),
    };
    let err = client.submit(&inbox, &token, &submission).unwrap_err();
    assert!(
        matches!(&err, HubError::Status { status: 404, code, .. } if code == "not_found"),
        "{err:?}"
    );
    assert!(err.is_gone());
}
