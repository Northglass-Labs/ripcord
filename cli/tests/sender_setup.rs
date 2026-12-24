#![cfg(feature = "cli")]
//! `ripcord setup` with a scripted person and a stand-in phone. Pairing itself
//! runs against the real hub in `tests/e2e`. Every home here is a temporary one.
mod fakehub;
mod fakephone;
mod support;

use fakephone::{DEVICE, Phone};
use ripcord::card::{Auth, Kind, Severity};
use ripcord::pairing::PairingInvite;
use ripcord::sender::agents::{Agents, CODEX_RULES, SKILL, SKILL_NAME, on_path};
use ripcord::sender::hub::HubClient;
use ripcord::sender::pair::PairUi;
use ripcord::sender::setup::{Setup, SetupEnd, SetupUi};
use ripcord::sender::store::Home;
use std::collections::VecDeque;
use std::ffi::OsStr;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};
use support::sample_link;

/// Types these answers, one per question. When they run out, the terminal is gone.
struct Person {
    answers: VecDeque<&'static str>,
    screen: Vec<String>,
}

impl Person {
    fn new(answers: &[&'static str]) -> Person {
        Person {
            answers: answers.iter().copied().collect(),
            screen: Vec::new(),
        }
    }
    fn text(&self) -> String {
        self.screen.join("\n")
    }
    fn saw(&self, needle: &str) {
        assert!(
            self.text().contains(needle),
            "{needle:?} in {}",
            self.text()
        );
    }
    fn never_saw(&self, needle: &str) {
        assert!(
            !self.text().contains(needle),
            "{needle:?} in {}",
            self.text()
        );
    }
}

impl PairUi for Person {
    fn show_invite(&mut self, _invite: &PairingInvite) {
        panic!("no pairing was wanted");
    }
    fn confirm(&mut self, _name: &str, _code: &str) -> Result<bool, String> {
        panic!("no pairing was wanted");
    }
}

impl SetupUi for Person {
    fn say(&mut self, text: &str) {
        self.screen.push(text.to_owned());
    }
    fn ask(&mut self, question: &str) -> Result<String, String> {
        self.screen.push(question.to_owned());
        self.answers
            .pop_front()
            .map(str::to_owned)
            .ok_or_else(|| "the terminal closed".to_owned())
    }
}

/// The person's home, with these folders in it.
fn user_home(name: &str, folders: &[&str]) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("ripcord-setup-{}-{name}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    for folder in folders {
        fs::create_dir_all(dir.join(folder)).unwrap();
    }
    dir
}

/// Runs `setup` with the hub that this computer is paired through.
fn setup(home: &Home, user: &Path, person: &mut Person) -> Result<SetupEnd, String> {
    let hub = home.load_links().unwrap()[0].hub.clone();
    setup_through(&hub, home, user, person)
}

fn setup_through(
    hub: &str,
    home: &Home,
    user: &Path,
    person: &mut Person,
) -> Result<SetupEnd, String> {
    let hub = HubClient::new(hub).unwrap();
    Setup {
        home,
        hub: &hub,
        name: "studio-mac",
        agents: &Agents::from_values(Some(user.as_os_str()), None, None),
        on_path: true,
    }
    .run(person)
}

/// Runs `setup` while the phone does `reply` with the first card it gets.
fn setup_with_reply(
    phone: &Phone,
    user: &Path,
    person: &mut Person,
    reply: impl FnOnce(&Phone) + Send,
) -> Result<SetupEnd, String> {
    std::thread::scope(|scope| {
        scope.spawn(move || {
            wait_for_cards(phone, 1);
            reply(phone);
        });
        setup(&phone.home(), user, person)
    })
}

fn wait_for_cards(phone: &Phone, n: usize) {
    let started = Instant::now();
    while phone.submissions() < n {
        assert!(started.elapsed() < Duration::from_secs(10), "no card came");
        std::thread::sleep(Duration::from_millis(5));
    }
}

fn expire(phone: &Phone, n: usize) {
    let (card, _) = phone.card(n);
    phone.settle(&card.request_id, r#"{"state":"expired"}"#);
}

fn claude_skill(user: &Path) -> PathBuf {
    user.join(".claude/skills")
        .join(SKILL_NAME)
        .join("SKILL.md")
}

#[test]
fn a_paired_computer_is_not_paired_again_without_a_yes() {
    let phone = Phone::start("setup-paired");
    let mut person = Person::new(&["", "s"]);
    let end = setup(&phone.home(), &user_home("paired", &[]), &mut person);
    assert_eq!(end, Ok(SetupEnd::Finished));
    person.saw("This computer is already paired with Test iPhone.");
    assert_eq!(phone.home().load_links().unwrap().len(), 1);
    assert_eq!(phone.submissions(), 0, "s sends no test request");
}

#[test]
fn a_phone_paired_on_two_hubs_is_named_once() {
    let phone = Phone::start("setup-names");
    let mut links = phone.home().load_links().unwrap();
    links.push(sample_link(DEVICE, "https://hub.example.com"));
    links.push(sample_link("Work iPad", "https://hub.example.net"));
    phone.home().save_links(&links).unwrap();
    let mut person = Person::new(&["n", "s"]);
    setup(&phone.home(), &user_home("names", &[]), &mut person).unwrap();
    person.saw("already paired with Test iPhone and Work iPad.");
}

#[test]
fn a_computer_paired_through_another_hub_hears_which_one_it_uses() {
    let phone = Phone::start("setup-hub");
    let used = phone.home().load_links().unwrap()[0].hub.clone();
    let mut person = Person::new(&["", "s"]);
    let end = setup_through(
        "https://hub.example.org",
        &phone.home(),
        &user_home("hub", &[]),
        &mut person,
    );
    assert_eq!(end, Ok(SetupEnd::Finished));
    person.saw(&format!(
        "This computer is already paired with Test iPhone, but through {used}. Pair a phone through https://hub.example.org, too? [y/N] "
    ));
    // Without a yes it goes on with the one it has, and says so.
    person.saw(&format!("Going on with {used}."));
}

#[test]
fn the_test_request_is_an_ordinary_one_that_says_what_it_is() {
    let phone = Phone::start("setup-card");
    let mut person = Person::new(&["n", ""]);
    let end = setup_with_reply(&phone, &user_home("card", &[]), &mut person, |phone| {
        phone.answer(0, "approve");
    });
    assert_eq!(end, Ok(SetupEnd::Finished));
    person.saw("Approved on Test iPhone. It works.");
    assert_eq!(phone.submissions(), 1);
    let (card, _) = phone.card(0);
    assert_eq!(card.kind, Kind::Approval);
    assert_eq!(card.title, "Is Ripcord working?");
    assert_eq!(
        card.body.as_deref(),
        Some("This is a test. Nothing happens, whichever way you answer.")
    );
    assert_eq!(card.severity, Severity::Info);
    assert_eq!(card.auth, Auth::Unlock);
    assert_eq!(card.expires_at - card.created_at, 120);
}

#[test]
fn a_no_proves_that_it_works_too() {
    let phone = Phone::start("setup-deny");
    let mut person = Person::new(&["n", ""]);
    let end = setup_with_reply(&phone, &user_home("deny", &[]), &mut person, |phone| {
        phone.answer(0, "deny");
    });
    assert_eq!(end, Ok(SetupEnd::Finished));
    person.saw("Denied on Test iPhone. It works");
    // Either way comes the note that a Focus can hide requests.
    person.saw("Settings > Focus");
}

#[test]
fn without_an_answer_it_says_where_to_look_and_can_ask_again() {
    let phone = Phone::start("setup-silent");
    let mut person = Person::new(&["n", "", "", "s"]);
    let end = setup_with_reply(&phone, &user_home("silent", &[]), &mut person, |phone| {
        expire(phone, 0);
        wait_for_cards(phone, 2);
        expire(phone, 1);
    });
    assert_eq!(end, Ok(SetupEnd::Finished));
    assert_eq!(phone.submissions(), 2, "one per Return, none by itself");
    person.saw("No answer within 120 s.");
    person.saw("Settings > Notifications > Ripcord");
    person.never_saw("It works");
}

#[test]
fn a_hub_that_cannot_be_reached_does_not_stop_the_rest() {
    let phone = Phone::start("setup-nohub");
    phone
        .home()
        .save_links(&[sample_link(DEVICE, &fakehub::closed_port_url())])
        .unwrap();
    let user = user_home("nohub", &[".claude"]);
    let mut person = Person::new(&["n", "", "s", "y"]);
    assert_eq!(
        setup(&phone.home(), &user, &mut person),
        Ok(SetupEnd::Finished)
    );
    person.saw("no phone could be asked");
    assert!(claude_skill(&user).is_file());
}

#[test]
fn without_an_agent_it_says_so() {
    let phone = Phone::start("setup-noagent");
    let mut person = Person::new(&["n", "s"]);
    let end = setup(&phone.home(), &user_home("noagent", &[]), &mut person);
    assert_eq!(end, Ok(SetupEnd::Finished));
    person.saw("No Claude Code, Codex or OpenClaw on this computer");
    person.saw(r#"ripcord ask "Deploy to production?" && ./deploy"#);
}

#[test]
fn nothing_is_added_without_a_yes() {
    let phone = Phone::start("setup-no");
    for answer in ["", "n", "later"] {
        let user = user_home("no", &[".claude", ".codex", ".openclaw"]);
        let mut person = Person::new(&["n", "s", answer]);
        assert_eq!(
            setup(&phone.home(), &user, &mut person),
            Ok(SetupEnd::Finished)
        );
        person.saw("Found on this computer: Claude Code, Codex and OpenClaw.");
        person.saw(&format!("~/.claude/skills/{SKILL_NAME}/SKILL.md"));
        person.saw("~/.codex/rules/ripcord.rules");
        person.saw("Nothing was added.");
        assert!(!user.join(".claude/skills").exists(), "{answer:?}");
        assert!(!user.join(".agents").exists(), "{answer:?}");
        assert!(!user.join(".codex/rules").exists(), "{answer:?}");
    }
}

#[test]
fn the_files_can_be_read_first_and_are_added_with_a_yes() {
    let phone = Phone::start("setup-yes");
    let user = user_home("yes", &[".claude", ".codex"]);
    let mut person = Person::new(&["n", "s", "s", "y"]);
    assert_eq!(
        setup(&phone.home(), &user, &mut person),
        Ok(SetupEnd::Finished)
    );
    // Both agents get the same skill: it is shown once.
    assert_eq!(person.text().matches(SKILL.trim_end()).count(), 1);
    person.saw(CODEX_RULES.trim_end());
    person.saw("Added.");
    person.saw("an agent can miss them");
    assert_eq!(fs::read_to_string(claude_skill(&user)).unwrap(), SKILL);
    let shared = user
        .join(".agents/skills")
        .join(SKILL_NAME)
        .join("SKILL.md");
    assert_eq!(fs::read_to_string(shared).unwrap(), SKILL);
    let rule = user.join(".codex/rules/ripcord.rules");
    assert_eq!(fs::read_to_string(rule).unwrap(), CODEX_RULES);
}

#[test]
fn a_second_run_has_nothing_to_add() {
    let phone = Phone::start("setup-again");
    let user = user_home("again", &[".claude", ".codex"]);
    setup(&phone.home(), &user, &mut Person::new(&["n", "s", "y"])).unwrap();
    // One answer less: there is no question.
    let mut person = Person::new(&["n", "s"]);
    assert_eq!(
        setup(&phone.home(), &user, &mut person),
        Ok(SetupEnd::Finished)
    );
    person.saw("They have Ripcord's instructions already.");
}

#[test]
fn a_changed_file_is_named_before_it_is_replaced() {
    let phone = Phone::start("setup-changed");
    let user = user_home("changed", &[".claude", ".codex"]);
    setup(&phone.home(), &user, &mut Person::new(&["n", "s", "y"])).unwrap();
    fs::write(claude_skill(&user), "my own words\n").unwrap();
    let mut person = Person::new(&["n", "s", "n"]);
    setup(&phone.home(), &user, &mut person).unwrap();
    person.saw(&format!(
        "~/.claude/skills/{SKILL_NAME}/SKILL.md (replaces a different one)"
    ));
    person.saw("~/.codex/rules/ripcord.rules (already there)");
    assert_eq!(
        fs::read_to_string(claude_skill(&user)).unwrap(),
        "my own words\n"
    );
    setup(&phone.home(), &user, &mut Person::new(&["n", "s", "y"])).unwrap();
    assert_eq!(fs::read_to_string(claude_skill(&user)).unwrap(), SKILL);
}

#[test]
fn one_file_that_cannot_be_written_does_not_keep_the_others_back() {
    let phone = Phone::start("setup-blocked");
    let user = user_home("blocked", &[".claude", ".codex"]);
    fs::write(user.join(".claude/skills"), "a file, not a folder\n").unwrap();
    let mut person = Person::new(&["n", "s", "y"]);
    assert_eq!(
        setup(&phone.home(), &user, &mut person),
        Ok(SetupEnd::FilesFailed)
    );
    person.saw(&format!(
        "Could not write ~/.claude/skills/{SKILL_NAME}/SKILL.md"
    ));
    assert!(user.join(".codex/rules/ripcord.rules").is_file());
}

#[test]
fn a_terminal_that_goes_away_adds_nothing() {
    let phone = Phone::start("setup-gone");
    let user = user_home("gone", &[".claude"]);
    let mut person = Person::new(&["n", "s"]);
    assert_eq!(
        setup(&phone.home(), &user, &mut person),
        Err("the terminal closed".to_owned())
    );
    assert!(!user.join(".claude/skills").exists());
}

#[test]
fn it_says_when_agents_will_not_find_the_command() {
    let phone = Phone::start("setup-path");
    let user = user_home("path", &[".claude"]);
    let hub = HubClient::new("https://hub.example.com").unwrap();
    for (on_path, answers) in [(false, ["n", "s", "y"]), (true, ["n", "s", "y"])] {
        let mut person = Person::new(&answers);
        Setup {
            home: &phone.home(),
            hub: &hub,
            name: "studio-mac",
            agents: &Agents::from_values(Some(user.as_os_str()), None, None),
            on_path,
        }
        .run(&mut person)
        .unwrap();
        assert_eq!(
            person.text().contains("PATH"),
            !on_path,
            "{}",
            person.text()
        );
    }
}

#[test]
fn the_path_is_searched_for_a_program_named_ripcord() {
    let dir = user_home("bin", &["empty", "text", "tool", "folder/ripcord"]);
    fs::write(dir.join("text/ripcord"), "not a program\n").unwrap();
    fs::write(dir.join("tool/ripcord"), "#!/bin/sh\n").unwrap();
    fs::set_permissions(dir.join("tool/ripcord"), fs::Permissions::from_mode(0o755)).unwrap();
    let path =
        |folders: &[&str]| std::env::join_paths(folders.iter().map(|f| dir.join(f))).unwrap();
    assert!(on_path(Some(&path(&["empty", "tool"]))));
    assert!(!on_path(Some(&path(&[
        "empty", "text", "folder", "missing"
    ]))));
    assert!(!on_path(Some(OsStr::new(""))));
    assert!(!on_path(None));
}
