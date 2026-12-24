#![allow(dead_code)]
//! A simulated phone. It speaks to the hub with `ureq` and the protocol
//! functions of the core, not with `HubClient`, so the CLI's client is checked
//! against a second implementation.

use ripcord::card::Card;
use ripcord::decision::{Decision, DecisionContext, KeyKind, sign_decision};
use ripcord::encoding::{b64url_decode, b64url_encode, sha256};
use ripcord::envelope::{CardContext, Envelope, open_card};
use ripcord::keys::{DevicePublicKeys, KemSecretKey, SigningKey, VerifyingKey};
use ripcord::pairing::{PairingInvite, PairingSecret, pairing_mac, transcript, verify_confirm_mac};
use serde_json::{Value, json};
use std::collections::HashSet;
use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("the clock is after 1970")
        .as_secs()
}

/// A request the phone opened and verified.
pub struct Received {
    pub request_id: String,
    pub card: Card,
    pub card_hash: [u8; 32],
}

/// A simulated phone with software keys.
pub struct SimDevice {
    pub name: String,
    hub: String,
    sig: SigningKey,
    strict: SigningKey,
    kem: KemSecretKey,
    agent: ureq::Agent,
    inbox: Mutex<Option<(String, String)>>,
}

/// One claimed pairing slot, as the phone sees it.
pub struct Claim {
    pub pairing_id: String,
    pub transcript: Vec<u8>,
    pub sender_key: VerifyingKey,
    pub inbox_id: String,
    pub device_token: String,
    secret: PairingSecret,
}

/// What the phone holds after a confirmed pairing.
pub struct DeviceLink {
    pub inbox_id: String,
    pub device_token: String,
    pub sender_id: String,
    pub sender_key: VerifyingKey,
}

impl SimDevice {
    pub fn new(hub: &str, name: &str) -> SimDevice {
        let agent: ureq::Agent = ureq::Agent::config_builder()
            .timeout_global(Some(Duration::from_secs(40)))
            .http_status_as_error(false)
            .max_redirects(0)
            .build()
            .into();
        SimDevice {
            name: name.to_owned(),
            hub: hub.to_owned(),
            sig: SigningKey::generate(),
            strict: SigningKey::generate(),
            kem: KemSecretKey::generate(),
            agent,
            inbox: Mutex::new(None),
        }
    }

    pub fn public_keys(&self) -> DevicePublicKeys {
        DevicePublicKeys {
            sig: self.sig.verifying_key(),
            sig_strict: self.strict.verifying_key(),
            kem: self.kem.public_key(),
        }
    }

    /// One request; panics with the response body unless the status is `expect`.
    fn call(
        &self,
        method: &str,
        path: &str,
        token: Option<&str>,
        body: Option<Value>,
        expect: u16,
    ) -> String {
        let url = format!("{}{path}", self.hub);
        let auth = token.map(|t| format!("Bearer {t}"));
        let result = match method {
            "GET" | "DELETE" => {
                let mut req = if method == "GET" {
                    self.agent.get(&url)
                } else {
                    self.agent.delete(&url)
                };
                if let Some(a) = &auth {
                    req = req.header("Authorization", a);
                }
                req.call()
            }
            _ => {
                let mut req = self.agent.post(&url);
                if let Some(a) = &auth {
                    req = req.header("Authorization", a);
                }
                match body {
                    Some(b) => req
                        .header("Content-Type", "application/json")
                        .send(b.to_string()),
                    None => req.send_empty(),
                }
            }
        };
        let mut response = result.unwrap_or_else(|e| panic!("{method} {path}: {e}"));
        let status = response.status().as_u16();
        let text = response.body_mut().read_to_string().unwrap_or_default();
        assert_eq!(status, expect, "{method} {path}: {text}");
        text
    }

    fn json(text: &str) -> Value {
        serde_json::from_str(text).unwrap_or_else(|e| panic!("not JSON ({e}): {text}"))
    }

    fn string(v: &Value, name: &str) -> String {
        v[name]
            .as_str()
            .unwrap_or_else(|| panic!("no {name} in {v}"))
            .to_owned()
    }

    /// H3 with the correct MAC.
    pub fn claim(&self, invite_uri: &str) -> Claim {
        let invite = PairingInvite::parse(invite_uri).expect("a valid invite URI");
        let t = transcript(
            invite.pairing_id(),
            invite.hub_url(),
            invite.sender(),
            &self.public_keys(),
        );
        let mac = pairing_mac(invite.secret(), &t);
        self.claim_with_mac(invite_uri, mac)
    }

    /// H3 with the given MAC: joins this phone's inbox when it has one, else
    /// makes a new inbox with a random push capability.
    pub fn claim_with_mac(&self, invite_uri: &str, mac: [u8; 32]) -> Claim {
        let invite = PairingInvite::parse(invite_uri).expect("a valid invite URI");
        let keys = self.public_keys();
        let mut body = json!({
            "device_sig_pub": b64url_encode(&keys.sig.to_sec1()),
            "device_sig_strict_pub": b64url_encode(&keys.sig_strict.to_sec1()),
            "device_kem_pub": b64url_encode(&keys.kem.to_sec1()),
            "device_name": self.name,
            "mac": b64url_encode(&mac),
        });
        let existing = self.inbox.lock().unwrap().clone();
        let token = match &existing {
            Some((inbox_id, token)) => {
                body["inbox_id"] = json!(inbox_id);
                Some(token.clone())
            }
            None => {
                let mut cap = [0u8; 32];
                getrandom::fill(&mut cap).expect("system randomness");
                body["push_cap"] = json!(b64url_encode(&cap));
                None
            }
        };
        let path = format!("/v1/pairings/{}/claim", invite.pairing_id());
        let text = self.call("POST", &path, token.as_deref(), Some(body), 200);
        let answer = Self::json(&text);
        let inbox_id = Self::string(&answer, "inbox_id");
        let device_token = match existing {
            Some((_, token)) => token,
            None => Self::string(&answer, "device_token"),
        };
        *self.inbox.lock().unwrap() = Some((inbox_id.clone(), device_token.clone()));
        Claim {
            pairing_id: invite.pairing_id().to_owned(),
            transcript: transcript(
                invite.pairing_id(),
                invite.hub_url(),
                invite.sender(),
                &keys,
            ),
            sender_key: invite.sender().clone(),
            inbox_id,
            device_token,
            secret: invite.secret().clone(),
        }
    }

    fn view_json(&self, claim: &Claim, wait: u64) -> Value {
        let path = format!("/v1/pairings/{}?wait={wait}", claim.pairing_id);
        Self::json(&self.call("GET", &path, Some(&claim.device_token), None, 200))
    }

    /// H4 without waiting: the slot's state as the phone sees it.
    pub fn view(&self, claim: &Claim) -> String {
        Self::string(&self.view_json(claim, 0), "state")
    }

    /// H6 as the phone; asserts 204.
    pub fn decline(&self, claim: &Claim) {
        let path = format!("/v1/pairings/{}/decline", claim.pairing_id);
        self.call("POST", &path, Some(&claim.device_token), None, 204);
    }

    /// H4 with `wait=25` until the slot is confirmed (60 s at most), then
    /// checks the sender's confirm MAC.
    pub fn wait_confirmed(&self, claim: &Claim) -> DeviceLink {
        let start = Instant::now();
        loop {
            let view = self.view_json(claim, 25);
            match view["state"].as_str() {
                Some("confirmed") => {
                    let mac = b64url_decode(&Self::string(&view, "confirm_mac"))
                        .expect("a base64url confirm_mac");
                    verify_confirm_mac(&claim.secret, &claim.transcript, &mac)
                        .expect("the confirm MAC verifies");
                    return DeviceLink {
                        inbox_id: Self::string(&view, "inbox_id"),
                        device_token: claim.device_token.clone(),
                        sender_id: Self::string(&view, "sender_id"),
                        sender_key: claim.sender_key.clone(),
                    };
                }
                Some("claimed") => {}
                _ => panic!("the slot did not reach confirmed: {view}"),
            }
            assert!(
                start.elapsed() < Duration::from_secs(60),
                "not confirmed within 60 s"
            );
        }
    }

    /// H14: the sender IDs in this phone's inbox.
    pub fn senders(&self) -> Vec<String> {
        let (inbox_id, token) = self
            .inbox
            .lock()
            .unwrap()
            .clone()
            .expect("the phone has an inbox");
        let path = format!("/v1/inboxes/{inbox_id}/senders");
        let answer = Self::json(&self.call("GET", &path, Some(&token), None, 200));
        answer["senders"]
            .as_array()
            .expect("a senders list")
            .iter()
            .map(|s| Self::string(s, "sender_id"))
            .collect()
    }

    /// Polls H8 every 200 ms; opens each new request from the link's sender
    /// (H9, then `open_card` with the sender's key) until one has this title.
    /// Requests that do not open (expired ones from earlier tests) are skipped.
    pub fn find_request(&self, link: &DeviceLink, title: &str, within: Duration) -> Received {
        let start = Instant::now();
        let mut seen: HashSet<String> = HashSet::new();
        loop {
            let path = format!("/v1/inboxes/{}/requests", link.inbox_id);
            let listing = Self::json(&self.call("GET", &path, Some(&link.device_token), None, 200));
            for meta in listing["requests"].as_array().expect("a requests list") {
                let request_id = Self::string(meta, "request_id");
                if meta["sender_id"] != link.sender_id.as_str() || !seen.insert(request_id.clone())
                {
                    continue;
                }
                let stored = Self::json(&self.call(
                    "GET",
                    &format!("/v1/inboxes/{}/requests/{request_id}", link.inbox_id),
                    Some(&link.device_token),
                    None,
                    200,
                ));
                let envelope = Envelope {
                    enc: b64url_decode(&Self::string(&stored, "enc")).expect("base64url enc"),
                    ct: b64url_decode(&Self::string(&stored, "ct")).expect("base64url ct"),
                };
                let ctx = CardContext {
                    inbox_id: &link.inbox_id,
                    sender_id: &link.sender_id,
                    request_id: &request_id,
                    expires_at: stored["expires_at"].as_u64().expect("expires_at"),
                };
                let Ok(opened) =
                    open_card(&self.kem, &link.sender_key, &ctx, &envelope, now_unix())
                else {
                    continue;
                };
                if opened.card.title == title {
                    return Received {
                        request_id,
                        card: opened.card,
                        card_hash: opened.card_hash,
                    };
                }
            }
            assert!(
                start.elapsed() < within,
                "no request titled {title:?} reached {} within {within:?}",
                self.name
            );
            std::thread::sleep(Duration::from_millis(200));
        }
    }

    fn post_decision(&self, link: &DeviceLink, request_id: &str, decision: &Decision) {
        let path = format!(
            "/v1/inboxes/{}/requests/{request_id}/decision",
            link.inbox_id
        );
        let body = serde_json::to_value(decision).expect("a decision serializes");
        self.call("POST", &path, Some(&link.device_token), Some(body), 200);
    }

    /// Signs `action` at the current time with the std or strict key and posts
    /// it (H10); asserts 200.
    pub fn decide(&self, link: &DeviceLink, req: &Received, action: &str, key: KeyKind) {
        let ctx =
            DecisionContext::for_card(&link.inbox_id, &link.sender_id, &req.card, req.card_hash);
        let signer = match key {
            KeyKind::Std => &self.sig,
            KeyKind::Strict => &self.strict,
        };
        let decision = sign_decision(signer, key, &ctx, action, now_unix());
        self.post_decision(link, &req.request_id, &decision);
    }

    /// An approval signed with the std key over the hash of "forged": the hub
    /// takes it, the sender must not.
    pub fn decide_forged(&self, link: &DeviceLink, req: &Received) {
        let ctx = DecisionContext::for_card(
            &link.inbox_id,
            &link.sender_id,
            &req.card,
            sha256(b"forged"),
        );
        let decision = sign_decision(&self.sig, KeyKind::Std, &ctx, "approve", now_unix());
        self.post_decision(link, &req.request_id, &decision);
    }

    /// H9: the request's state and its cancel reason.
    pub fn request_state(&self, link: &DeviceLink, request_id: &str) -> (String, Option<String>) {
        let path = format!("/v1/inboxes/{}/requests/{request_id}", link.inbox_id);
        let stored = Self::json(&self.call("GET", &path, Some(&link.device_token), None, 200));
        (
            Self::string(&stored, "state"),
            stored["cancel_reason"].as_str().map(str::to_owned),
        )
    }

    /// H16: delete this phone's inbox; asserts 204.
    pub fn delete_inbox(&self, link: &DeviceLink) {
        let path = format!("/v1/inboxes/{}", link.inbox_id);
        self.call("DELETE", &path, Some(&link.device_token), None, 204);
    }
}
