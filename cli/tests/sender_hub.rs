#![cfg(feature = "cli")]
//! The hub client against a scripted fake hub.

mod fakehub;

use fakehub::{FakeHub, FakeResponse, closed_port_url, json};
use ripcord::card::Kind;
use ripcord::sender::hub::{
    CancelReason, HubClient, HubError, PushStatus, Settlement, Submission, parse_settlement,
};
use std::time::Duration;

const TOKEN: &str = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";

fn submission(request_id: &str) -> Submission {
    Submission {
        request_id: request_id.to_owned(),
        sender_id: "sender-1".into(),
        kind: Kind::Approval,
        expires_at: 1795581472,
        enc: "ZW5j".into(),
        ct: "Y3Q".into(),
    }
}

#[test]
fn bad_urls_are_refused() {
    for url in [
        "https://Hub.example.com",
        "https://hub.example.com/",
        "ftp://hub.example.com",
    ] {
        assert!(
            matches!(HubClient::new(url), Err(HubError::BadUrl)),
            "{url}"
        );
    }
    assert!(HubClient::new("http://127.0.0.1:8787").is_ok());
}

#[test]
fn requests_carry_tokens_only_in_the_header() {
    let hub = FakeHub::start(|req| {
        let body: serde_json::Value = serde_json::from_slice(&req.body).unwrap();
        let id = body["request_id"].as_str().unwrap();
        json(201, &format!(r#"{{"request_id":"{id}","push":"sent"}}"#))
    });
    let client = HubClient::new(&hub.url).unwrap();
    let submitted = client
        .submit("inbox-1", TOKEN, &submission("req-1"))
        .unwrap();
    assert_eq!(submitted.request_id, "req-1");
    assert!(matches!(submitted.push, PushStatus::Sent));

    let seen = hub.requests.lock().unwrap();
    assert_eq!(seen.len(), 1);
    let req = &seen[0];
    assert_eq!(req.method, "POST");
    assert_eq!(req.path, "/v1/inboxes/inbox-1/requests");
    assert!(!req.path.contains(TOKEN));
    assert_eq!(
        req.header("authorization"),
        Some(format!("Bearer {TOKEN}").as_str())
    );
    assert_eq!(req.header("content-type"), Some("application/json"));
    assert!(req.header("user-agent").unwrap().starts_with("ripcord/"));
    let text = String::from_utf8(req.body.clone()).unwrap();
    let keys = ["request_id", "sender_id", "kind", "expires_at", "enc", "ct"];
    let positions: Vec<usize> = keys
        .iter()
        .map(|k| text.find(&format!("\"{k}\"")).unwrap())
        .collect();
    assert!(positions.windows(2).all(|w| w[0] < w[1]), "{text}");
    let value: serde_json::Value = serde_json::from_str(&text).unwrap();
    assert_eq!(value.as_object().unwrap().len(), keys.len());
    assert_eq!(value["kind"], "approval");
}

#[test]
fn errors_carry_the_hub_code() {
    let hub = FakeHub::start(|_| FakeResponse {
        status: 429,
        headers: vec![("Retry-After".into(), "8".into())],
        body: br#"{"error":"rate_limited","message":"x"}"#.to_vec(),
    });
    let client = HubClient::new(&hub.url).unwrap();
    match client.create_slot("04aa", "studio mac") {
        Err(HubError::Status {
            status: 429,
            code,
            retry_after: Some(8),
        }) => assert_eq!(code, "rate_limited"),
        other => panic!("{other:?}"),
    }

    let hub = FakeHub::start(|_| FakeResponse {
        status: 503,
        headers: vec![],
        body: b"upstream down".to_vec(),
    });
    let client = HubClient::new(&hub.url).unwrap();
    match client.health() {
        Err(HubError::Status {
            status: 503,
            code,
            retry_after: None,
        }) => assert_eq!(code, "http_503"),
        other => panic!("{other:?}"),
    }

    let hub = FakeHub::start(|_| FakeResponse {
        status: 302,
        headers: vec![("Location".into(), "http://127.0.0.1:1/elsewhere".into())],
        body: vec![],
    });
    let client = HubClient::new(&hub.url).unwrap();
    assert!(matches!(
        client.health(),
        Err(HubError::Status { status: 302, .. })
    ));
    assert_eq!(hub.requests.lock().unwrap().len(), 1);
}

#[test]
fn responses_are_validated() {
    let slot = |body: &'static str| {
        let hub = FakeHub::start(move |_| json(201, body));
        HubClient::new(&hub.url)
            .unwrap()
            .create_slot("04aa", "studio mac")
    };
    let good_token = TOKEN;
    assert!(matches!(
        slot(Box::leak(
            format!(r#"{{"pairing_id":"../x","slot_token":"{good_token}","expires_at":5}}"#)
                .into_boxed_str()
        )),
        Err(HubError::BadResponse("pairing_id"))
    ));
    let short = &TOKEN[..42];
    assert!(matches!(
        slot(Box::leak(
            format!(r#"{{"pairing_id":"p-1","slot_token":"{short}","expires_at":5}}"#)
                .into_boxed_str()
        )),
        Err(HubError::BadResponse("slot_token"))
    ));
    assert!(
        slot(Box::leak(
            format!(r#"{{"pairing_id":"p-1","slot_token":"{good_token}","expires_at":5}}"#)
                .into_boxed_str()
        ))
        .is_ok()
    );

    let confirm = |body: &'static str| {
        let hub = FakeHub::start(move |_| json(200, body));
        HubClient::new(&hub.url)
            .unwrap()
            .confirm("p-1", TOKEN, "mac")
    };
    assert!(matches!(
        confirm(r#"{"inbox_id":"inbox-1","sender_id":"s-1","sender_token":"short"}"#),
        Err(HubError::BadResponse("sender_token"))
    ));
    assert!(matches!(
        confirm(&*Box::leak(
            format!(r#"{{"inbox_id":"a/b","sender_id":"s-1","sender_token":"{TOKEN}"}}"#)
                .into_boxed_str()
        )),
        Err(HubError::BadResponse("inbox_id"))
    ));

    let hub = FakeHub::start(|_| json(201, r#"{"request_id":"other","push":"sent"}"#));
    assert!(matches!(
        HubClient::new(&hub.url)
            .unwrap()
            .submit("inbox-1", TOKEN, &submission("req-1")),
        Err(HubError::BadResponse("request_id"))
    ));

    let hub = FakeHub::start(|_| FakeResponse {
        status: 200,
        headers: vec![],
        body: vec![b'a'; 70_000],
    });
    assert!(matches!(
        HubClient::new(&hub.url).unwrap().health(),
        Err(HubError::BadResponse("body"))
    ));

    let hub = FakeHub::start(|_| json(200, r#"{"state":"pending"}"#));
    let client = HubClient::new(&hub.url).unwrap();
    assert!(matches!(
        client.wait_poll("inbox-1", TOKEN, "a/b", Duration::from_secs(40)),
        Err(HubError::BadResponse("id"))
    ));
    assert!(hub.requests.lock().unwrap().is_empty());
}

#[test]
fn push_failures_are_reported() {
    let hub = FakeHub::start(|req| {
        let body: serde_json::Value = serde_json::from_slice(&req.body).unwrap();
        let id = body["request_id"].as_str().unwrap();
        json(
            201,
            &format!(r#"{{"request_id":"{id}","push":"failed","push_error":"relay_unreachable"}}"#),
        )
    });
    let submitted = HubClient::new(&hub.url)
        .unwrap()
        .submit("inbox-1", TOKEN, &submission("req-1"))
        .unwrap();
    match submitted.push {
        PushStatus::Failed(e) => assert_eq!(e, "relay_unreachable"),
        PushStatus::Sent => panic!("expected failure"),
    }
}

#[test]
fn hostile_push_errors_are_replaced() {
    let push_error = |value: &'static str| {
        let hub = FakeHub::start(move |req| {
            let body: serde_json::Value = serde_json::from_slice(&req.body).unwrap();
            let id = body["request_id"].as_str().unwrap();
            let reply = serde_json::json!({
                "request_id": id,
                "push": "failed",
                "push_error": value,
            });
            json(201, &reply.to_string())
        });
        HubClient::new(&hub.url)
            .unwrap()
            .submit("inbox-1", TOKEN, &submission("req-1"))
            .unwrap()
            .push
    };
    match push_error("\u{1b}[2JApproved on Test iPhone") {
        PushStatus::Failed(e) => assert_eq!(e, "relay_error"),
        PushStatus::Sent => panic!("expected failure"),
    }
    match push_error("relay_unreachable") {
        PushStatus::Failed(e) => assert_eq!(e, "relay_unreachable"),
        PushStatus::Sent => panic!("expected failure"),
    }
}

#[test]
fn settlements_parse() {
    assert!(matches!(
        parse_settlement(r#"{"state":"pending"}"#),
        Ok(Settlement::Pending)
    ));
    assert!(matches!(
        parse_settlement(r#"{"state":"decided","decision":{"a":1}}"#),
        Ok(Settlement::Decided(_))
    ));
    match parse_settlement(r#"{"state":"cancelled","reason":"answered_elsewhere"}"#) {
        Ok(Settlement::Cancelled(r)) => assert_eq!(r, "answered_elsewhere"),
        other => panic!("{other:?}"),
    }
    assert!(matches!(
        parse_settlement(r#"{"state":"expired"}"#),
        Ok(Settlement::Expired)
    ));
    assert!(matches!(
        parse_settlement(r#"{"state":"gone"}"#),
        Ok(Settlement::Gone)
    ));
    for bad in [r#"{"state":"decided"}"#, r#"{"state":"maybe"}"#, "[]"] {
        assert!(
            matches!(
                parse_settlement(bad),
                Err(HubError::BadResponse("settlement"))
            ),
            "{bad}"
        );
    }
}

#[test]
fn closed_ports_are_unreachable() {
    let client = HubClient::new(&closed_port_url()).unwrap();
    assert!(matches!(client.health(), Err(HubError::Unreachable(_))));
}

#[test]
fn cancel_and_remove_send_expected_requests() {
    let hub = FakeHub::start(|req| {
        if req.method == "DELETE" {
            FakeResponse {
                status: 204,
                headers: vec![],
                body: vec![],
            }
        } else {
            json(200, r#"{"state":"cancelled"}"#)
        }
    });
    let client = HubClient::new(&hub.url).unwrap();
    client
        .cancel("inbox-1", TOKEN, "req-1", CancelReason::AnsweredElsewhere)
        .unwrap();
    client.remove_sender("inbox-1", "sender-1", TOKEN).unwrap();
    let seen = hub.requests.lock().unwrap();
    assert_eq!(seen[0].path, "/v1/inboxes/inbox-1/requests/req-1/cancel");
    assert_eq!(
        String::from_utf8_lossy(&seen[0].body),
        r#"{"reason":"answered_elsewhere"}"#
    );
    assert_eq!(seen[1].method, "DELETE");
    assert_eq!(seen[1].path, "/v1/inboxes/inbox-1/senders/sender-1");
}
