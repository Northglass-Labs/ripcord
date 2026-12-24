//! `ripcord setup` against the real hub, with a simulated phone and a scripted
//! person: a new pairing, the test request and the agents' files.

use crate::device::SimDevice;
use crate::harness::{SENDER_NAME, TempHome, hub_url};
use ripcord::decision::KeyKind;
use ripcord::pairing::PairingInvite;
use ripcord::sender::agents::{Agents, SKILL, SKILL_NAME};
use ripcord::sender::hub::HubClient;
use ripcord::sender::pair::PairUi;
use ripcord::sender::setup::{Setup, SetupEnd, SetupUi};
use std::path::Path;
use std::sync::mpsc::{Sender, channel};
use std::thread;
use std::time::Duration;

/// Compares the codes with `same_code`, then types `answers`, one per question.
struct Person {
    invites: Sender<String>,
    same_code: bool,
    answers: Vec<&'static str>,
    screen: String,
}

impl PairUi for Person {
    fn show_invite(&mut self, invite: &PairingInvite) {
        self.invites.send(invite.to_uri()).expect("a phone waits");
    }
    fn confirm(&mut self, _device_name: &str, _code: &str) -> Result<bool, String> {
        Ok(self.same_code)
    }
}

impl SetupUi for Person {
    fn say(&mut self, text: &str) {
        self.screen.push_str(text);
        self.screen.push('\n');
    }
    fn ask(&mut self, question: &str) -> Result<String, String> {
        self.say(question);
        if self.answers.is_empty() {
            return Err(format!("nobody expected this question: {question}"));
        }
        Ok(self.answers.remove(0).to_owned())
    }
}

/// Runs `setup` with a new state folder and `user` as the home, and `phone`
/// with the invite on another thread. Returns the end and the whole screen.
fn setup(
    home: &TempHome,
    user: &Path,
    same_code: bool,
    answers: &[&'static str],
    phone: impl FnOnce(String) + Send,
) -> (Result<SetupEnd, String>, String) {
    let hub = HubClient::new(&hub_url()).expect("the hub URL");
    let (invites, links) = channel();
    // This closure owns `invites`, so the phone stops waiting when `setup` ends without an invite.
    thread::scope(move |scope| {
        scope.spawn(move || {
            if let Ok(link) = links.recv() {
                phone(link);
            }
        });
        let mut attempt = 1;
        loop {
            let mut person = Person {
                invites: invites.clone(),
                same_code,
                answers: answers.to_vec(),
                screen: String::new(),
            };
            let end = Setup {
                home: &home.home(),
                hub: &hub,
                name: SENDER_NAME,
                agents: &Agents::from_values(Some(user.as_os_str()), None, None),
                on_path: true,
            }
            .run(&mut person);
            // The tests together can open more slots a minute than the hub allows.
            if attempt < 4 && matches!(&end, Err(e) if e.contains("the hub answered 429")) {
                attempt += 1;
                thread::sleep(Duration::from_secs(60));
                continue;
            }
            return (end, person.screen);
        }
    })
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn setup_pairs_tries_it_and_tells_the_agents() {
    let (home, user) = (TempHome::new(), TempHome::new());
    std::fs::create_dir(user.path().join(".claude")).unwrap();
    let device = SimDevice::new(&hub_url(), "New iPhone");
    let (end, screen) = setup(&home, user.path(), true, &["", "y"], |uri| {
        let claim = device.claim(&uri);
        let link = device.wait_confirmed(&claim);
        let request = device.find_request(&link, "Is Ripcord working?", Duration::from_secs(30));
        device.decide(&link, &request, "approve", KeyKind::Std);
    });
    assert_eq!(end, Ok(SetupEnd::Finished), "{screen}");
    for line in [
        "Paired with New iPhone.",
        "Waiting for New iPhone (up to 120 s).",
        "Approved on New iPhone. It works.",
        "Added.",
    ] {
        assert!(screen.contains(line), "{line:?} in {screen}");
    }
    let links = home.home().load_links().unwrap();
    assert_eq!(links.len(), 1);
    assert_eq!(links[0].device_name, "New iPhone");
    let skill = user
        .path()
        .join(".claude/skills")
        .join(SKILL_NAME)
        .join("SKILL.md");
    assert_eq!(std::fs::read_to_string(skill).unwrap(), SKILL);
}

#[test]
#[ignore = "needs the local hub: scripts/cli-e2e.sh"]
fn a_declined_pairing_ends_setup() {
    let (home, user) = (TempHome::new(), TempHome::new());
    std::fs::create_dir(user.path().join(".claude")).unwrap();
    let device = SimDevice::new(&hub_url(), "Wrong iPhone");
    let (end, screen) = setup(&home, user.path(), false, &[], |uri| {
        device.claim(&uri);
    });
    assert_eq!(end, Ok(SetupEnd::NotPaired), "{screen}");
    assert!(screen.contains("Not paired."), "{screen}");
    assert!(home.home().load_links().unwrap().is_empty());
    assert!(!user.path().join(".claude/skills").exists());
}
