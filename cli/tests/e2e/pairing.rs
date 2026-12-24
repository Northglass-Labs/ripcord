//! Pairing against the real hub, with a simulated phone.

use crate::device::SimDevice;
use crate::harness::{TempHome, hub_url, pair_device, pair_with, run_cli, shared};
use ripcord::encoding::b64url_encode;
use ripcord::pairing::{PairingInvite, PairingSecret, pairing_code, pairing_mac, transcript};
use ripcord::sender::pair::{PairError, PairOutcome};
use ripcord::sender::text::format_code;
use std::sync::mpsc;
use std::time::{Duration, Instant};

/// Polls the phone's view of the slot until it is `declined` (10 s at most).
fn wait_declined(device: &SimDevice, claim: &crate::device::Claim) -> String {
    let start = Instant::now();
    loop {
        let state = device.view(claim);
        if state == "declined" || start.elapsed() > Duration::from_secs(10) {
            return state;
        }
        std::thread::sleep(Duration::from_millis(200));
    }
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn pairs_with_a_phone() {
    let phone = shared();
    let links = phone.home.home().load_links().unwrap();
    assert_eq!(links.len(), 1);
    let link = &links[0];
    let keys = phone.device.public_keys();
    assert_eq!(link.device_name, "Test iPhone");
    assert_eq!(link.hub, hub_url());
    assert_eq!(link.device_sig_pub, b64url_encode(&keys.sig.to_sec1()));
    assert_eq!(
        link.device_sig_strict_pub,
        b64url_encode(&keys.sig_strict.to_sec1())
    );
    assert_eq!(link.device_kem_pub, b64url_encode(&keys.kem.to_sec1()));
    assert_eq!(link.sender_id, phone.link.sender_id);
    assert_eq!(link.inbox_id, phone.link.inbox_id);

    let home_key = phone.home.home().load_key().unwrap().unwrap();
    assert_eq!(
        phone.link.sender_key.to_sec1(),
        home_key.verifying_key().to_sec1()
    );

    let code = format_code(&pairing_code(&phone.claim.transcript));
    assert_eq!(phone.shown, ("Test iPhone".to_owned(), code));

    let out = run_cli(phone.home.path(), &["devices"]);
    assert_eq!(out.status.code(), Some(0));
    let stdout = String::from_utf8_lossy(&out.stdout);
    assert!(stdout.starts_with("1  Test iPhone  "), "{stdout}");
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn declining_at_the_prompt_declines_the_slot() {
    let home = TempHome::new();
    let device = SimDevice::new(&hub_url(), "Spare iPhone");
    let run = pair_with(&home.home(), false, None, |uri| {
        let claim = device.claim(&uri);
        wait_declined(&device, &claim)
    });
    assert!(
        matches!(run.result, Ok(PairOutcome::Declined)),
        "{:?}",
        run.result
    );
    assert_eq!(run.device, "declined");
    assert!(home.home().load_links().unwrap().is_empty());
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn the_phone_can_decline() {
    let home = TempHome::new();
    let device = SimDevice::new(&hub_url(), "Old iPhone");
    let (tx, rx) = mpsc::channel();
    let run = pair_with(&home.home(), true, Some(rx), |uri| {
        let claim = device.claim(&uri);
        device.decline(&claim);
        tx.send(()).unwrap();
    });
    assert!(
        matches!(run.result, Ok(PairOutcome::PhoneDeclined)),
        "{:?}",
        run.result
    );
    assert!(home.home().load_links().unwrap().is_empty());
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn a_wrong_mac_is_refused() {
    let home = TempHome::new();
    let device = SimDevice::new(&hub_url(), "Test iPhone");
    let run = pair_with(&home.home(), true, None, |uri| {
        let invite = PairingInvite::parse(&uri).unwrap();
        let t = transcript(
            invite.pairing_id(),
            invite.hub_url(),
            invite.sender(),
            &device.public_keys(),
        );
        let mac = pairing_mac(&PairingSecret::from_bytes([1; 32]), &t);
        let claim = device.claim_with_mac(&uri, mac);
        wait_declined(&device, &claim)
    });
    assert!(
        matches!(run.result, Err(PairError::BadMac)),
        "{:?}",
        run.result
    );
    assert_eq!(run.device, "declined");
    assert!(run.shown.is_none());
    assert!(home.home().load_links().unwrap().is_empty());
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn repairing_a_phone_replaces_its_link() {
    let home = TempHome::new();
    let device = SimDevice::new(&hub_url(), "Work iPad");
    let first = pair_device(&home.home(), &device);
    let second = pair_device(&home.home(), &device);
    assert_ne!(first.sender_id, second.sender_id);
    let links = home.home().load_links().unwrap();
    assert_eq!(links.len(), 1);
    assert_eq!(links[0].sender_id, second.sender_id);

    let start = Instant::now();
    loop {
        let senders = device.senders();
        if senders == vec![second.sender_id.clone()] {
            break;
        }
        assert!(
            start.elapsed() < Duration::from_secs(5),
            "the old sender is still there: {senders:?}"
        );
        std::thread::sleep(Duration::from_millis(200));
    }
}
