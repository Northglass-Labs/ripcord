#![allow(dead_code)]
//! A paired home and a fake hub whose one phone, "Test iPhone", the test plays:
//! it opens the cards the hub took and posts signed answers to them.

use crate::fakehub::{FakeHub, FakeRequest, FakeResponse, json};
use crate::support::{INBOX_ID, SENDER_ID, device_kem_key, device_sig_key, sample_link};
use ripcord::card::{Card, Severity};
use ripcord::decision::{DecisionContext, KeyKind, sign_decision};
use ripcord::encoding::b64url_decode;
use ripcord::envelope::{CardContext, Envelope, open_card};
use ripcord::sender::ask::{AskOutcome, AskResult, ask};
use ripcord::sender::cards::AskSpec;
use ripcord::sender::store::Home;
use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

pub const DEVICE: &str = "Test iPhone";
const REQUESTS: &str = "/v1/inboxes/inbox-1/requests";

pub fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs()
}

/// `ask --key KEY --wait WAIT --timeout 600`.
pub fn keyed(key: &str, wait: u64) -> AskSpec {
    AskSpec {
        title: "Deploy café-api to production".to_owned(),
        body: None,
        fields: Vec::new(),
        severity: Severity::Warning,
        auth: None,
        timeout_secs: 600,
        wait_secs: Some(wait),
        key: Some(key.to_owned()),
        grant: None,
        reason: None,
    }
}

/// The phone's yes.
pub fn approved() -> AskOutcome {
    AskOutcome::Approved {
        device: DEVICE.to_owned(),
    }
}

/// The phone's no.
pub fn denied() -> AskOutcome {
    AskOutcome::Denied {
        action_id: "deny".to_owned(),
        device: DEVICE.to_owned(),
    }
}

fn temp_home(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("ripcord-phone-{}-{name}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    dir
}

/// What the fake hub knows.
#[derive(Default)]
struct HubState {
    /// Every H7 body, in order.
    submissions: Vec<serde_json::Value>,
    /// The settlement H12 answers, by request ID; none means pending.
    settled: HashMap<String, String>,
    /// How long H12 holds a poll that has nothing to report.
    hold: Duration,
    /// How long H12 takes to report a settled request.
    answer_delay: Duration,
}

fn hub_answer(state: &Mutex<HubState>, req: &FakeRequest) -> FakeResponse {
    if req.method == "POST" && req.path == REQUESTS {
        let body: serde_json::Value = serde_json::from_slice(&req.body).unwrap();
        let id = body["request_id"].as_str().unwrap().to_owned();
        state.lock().unwrap().submissions.push(body);
        return json(201, &format!(r#"{{"request_id":"{id}","push":"sent"}}"#));
    }
    if req.method == "GET" && req.path.starts_with(REQUESTS) && req.path.ends_with("/wait") {
        if req.header("upgrade").is_some() {
            // No WebSocket here: the client falls back to the long poll.
            return json(200, "{}");
        }
        let id = &req.path[REQUESTS.len() + 1..req.path.len() - "/wait".len()];
        let (known, settled, hold, answer_delay) = {
            let s = state.lock().unwrap();
            let known = s.submissions.iter().any(|b| b["request_id"] == id);
            (known, s.settled.get(id).cloned(), s.hold, s.answer_delay)
        };
        if !known {
            return json(404, r#"{"error":"not_found","message":"no such request"}"#);
        }
        if let Some(text) = settled {
            thread::sleep(answer_delay);
            return json(200, &text);
        }
        thread::sleep(hold);
        return json(200, r#"{"state":"pending"}"#);
    }
    if req.method == "POST" && req.path.ends_with("/cancel") {
        return json(200, r#"{"state":"cancelled"}"#);
    }
    json(404, r#"{"error":"not_found","message":"no"}"#)
}

/// A paired home and the hub its one phone uses.
pub struct Phone {
    _hub: FakeHub,
    state: Arc<Mutex<HubState>>,
    pub dir: PathBuf,
}

impl Phone {
    pub fn start(name: &str) -> Phone {
        let state = Arc::new(Mutex::new(HubState::default()));
        let shared = Arc::clone(&state);
        let hub = FakeHub::start(move |req| hub_answer(&shared, req));
        let dir = temp_home(name);
        let home = Home::at(&dir);
        home.load_or_create_key().unwrap();
        home.save_links(&[sample_link(DEVICE, &hub.url)]).unwrap();
        Phone {
            _hub: hub,
            state,
            dir,
        }
    }

    pub fn home(&self) -> Home {
        Home::at(&self.dir)
    }

    pub fn ask(&self, spec: &AskSpec) -> AskResult {
        ask(&self.home(), spec, &mut |_| {})
    }

    /// How many cards the hub took.
    pub fn submissions(&self) -> usize {
        self.state.lock().unwrap().submissions.len()
    }

    pub fn hold(&self, hold: Duration) {
        self.state.lock().unwrap().hold = hold;
    }

    pub fn delay_answers(&self, delay: Duration) {
        self.state.lock().unwrap().answer_delay = delay;
    }

    /// Opens the `n`-th card the hub took, as the phone does.
    pub fn card(&self, n: usize) -> (Card, [u8; 32]) {
        let body = self.state.lock().unwrap().submissions[n].clone();
        let field = |k: &str| b64url_decode(body[k].as_str().unwrap()).unwrap();
        let sender = self.home().load_key().unwrap().unwrap().verifying_key();
        let ctx = CardContext {
            inbox_id: INBOX_ID,
            sender_id: SENDER_ID,
            request_id: body["request_id"].as_str().unwrap(),
            expires_at: body["expires_at"].as_u64().unwrap(),
        };
        let envelope = Envelope {
            enc: field("enc"),
            ct: field("ct"),
        };
        let opened = open_card(&device_kem_key(), &sender, &ctx, &envelope, now_unix()).unwrap();
        (opened.card, opened.card_hash)
    }

    /// The phone answers the `n`-th card with `action`, signed over `hash`,
    /// its clock reading `decided_at`.
    pub fn answer_signed(&self, n: usize, action: &str, hash: [u8; 32], decided_at: u64) {
        let (card, _) = self.card(n);
        let ctx = DecisionContext::for_card(INBOX_ID, SENDER_ID, &card, hash);
        let decision = sign_decision(&device_sig_key(), KeyKind::Std, &ctx, action, decided_at);
        let text = serde_json::json!({"state": "decided", "decision": decision}).to_string();
        self.settle(&card.request_id, &text);
    }

    /// The phone answers the `n`-th card with `action`, signed over `hash`.
    pub fn answer_over(&self, n: usize, action: &str, hash: [u8; 32]) {
        self.answer_signed(n, action, hash, now_unix());
    }

    /// The phone answers the `n`-th card with `action`, its clock reading `decided_at`.
    pub fn answer_at(&self, n: usize, action: &str, decided_at: u64) {
        let (_, hash) = self.card(n);
        self.answer_signed(n, action, hash, decided_at);
    }

    /// The phone answers the `n`-th card with `action`.
    pub fn answer(&self, n: usize, action: &str) {
        self.answer_at(n, action, now_unix());
    }

    /// The hub reports this settlement for the request.
    pub fn settle(&self, request_id: &str, text: &str) {
        self.state
            .lock()
            .unwrap()
            .settled
            .insert(request_id.to_owned(), text.to_owned());
    }
}
