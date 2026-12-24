use ripcord::DOMAIN_TAGS;

#[test]
fn spec_is_complete_and_names_the_protocol_constants() {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../protocol/SPEC.md");
    let spec = std::fs::read_to_string(path).expect("protocol/SPEC.md");
    let headings = [
        "## 1. Conventions",
        "## 2. Encoding",
        "## 3. Keys and algorithms",
        "## 4. Pairing",
        "## 5. The card",
        "## 6. Sending a card",
        "## 7. Answering",
        "## 8. Transport",
        "## 9. Test vectors",
        "## 10. Security considerations",
        "## 11. Domain tag registry",
    ];
    for h in headings {
        assert!(spec.contains(h), "missing heading {h}");
    }
    for tag in DOMAIN_TAGS {
        assert!(spec.contains(tag), "missing domain tag {tag}");
    }
    for needle in [
        "confirm",
        "0x0010",
        "0x0001",
        "0x0002",
        "2048",
        "msg.json",
        "pairing.json",
        "card-validation.json",
        "card-signature.json",
        "hpke-envelope.json",
        "decision.json",
        "3584",
        "3200",
        "16384",
        "604800",
        "/v1/push",
        "Ripcord: new request",
        "waited_ms",
        "invalid_answer",
        "hub_unavailable",
        "not_paired",
        // 7.6 since 1.1: waiting, re-attaching and grants.
        "| 5 | pending",
        "`pending` (exit 5)",
        "these seven keys in this order",
        "| `grant` |",
        "`--wait SECONDS`",
        "`--key TEXT`",
        "`--reason TEXT`",
        "whatever a later call's",
        "`--grant SCOPE`",
        "`--for DURATION`",
        "`^[a-z0-9:._/-]{1,100}$`",
        "`28800`",
        "`ripcord grant list`",
        "`ripcord grant revoke SCOPE`",
        "The wire protocol is unchanged",
        // 7.6 since 1.2: setting up.
        "`ripcord setup [--hub URL] [--name TEXT]`",
    ] {
        assert!(spec.contains(needle), "missing {needle}");
    }
    for forbidden in ["Pending:", "TODO", "TBD"] {
        assert!(!spec.contains(forbidden), "SPEC still contains {forbidden}");
    }
}
