//! `ripcord setup`: pairs a phone, tries it with one request, and offers
//! instructions to the coding agents on this computer.

use crate::card::Severity;
use crate::sender::agents::{AgentFile, Agents, FileState};
use crate::sender::ask::{AskOutcome, ask};
use crate::sender::cards::AskSpec;
use crate::sender::hub::HubClient;
use crate::sender::pair::{PairOutcome, PairUi, pair};
use crate::sender::prompt::is_yes;
use crate::sender::store::Home;

/// How long the test request stays open.
const TEST_SECS: u64 = 120;

const INTRO: &str = "\
Ripcord asks you on your iPhone before an agent does something that matters.
You need the Ripcord app on your iPhone: https://getripcord.app";

/// Apple's own words for the settings, as of iOS 27.
const FOCUS: &str = "
A Focus such as Do Not Disturb can hold requests back. To let them through, on the iPhone:
Settings > Focus > the Focus > Apps > Allow Notifications From > add Ripcord.";

const OFFER: &str = "\
Ripcord can add instructions that tell them to ask you on your phone before they deploy, publish, delete
something for good, write to people in your name or spend money. It adds these files and changes no others:
";

const NOT_ON_PATH: &str = "\
Your agents will not find the ripcord command: the folder it is in is not on your PATH. Add it there first.";

const SCRIPT_LINE: &str = "
  ripcord ask \"Deploy to production?\" && ./deploy";

/// What `setup` needs from the person at the terminal, beyond the pairing.
pub trait SetupUi: PairUi {
    /// Shows a message.
    fn say(&mut self, text: &str);
    /// Asks a question and returns the line typed after it, trimmed and in
    /// lower case. `Err` carries why no answer came.
    fn ask(&mut self, question: &str) -> Result<String, String>;
}

/// One run of `ripcord setup`.
pub struct Setup<'a> {
    /// This computer's Ripcord state.
    pub home: &'a Home,
    /// The hub to pair through.
    pub hub: &'a HubClient,
    /// The name the phone shows for this computer.
    pub name: &'a str,
    /// The agents found here.
    pub agents: &'a Agents,
    /// Whether an agent finds `ripcord` on the `PATH`.
    pub on_path: bool,
}

/// How a run ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SetupEnd {
    /// It ran to its end, whatever the person skipped.
    Finished,
    /// The pairing was declined, so there was nothing to go on with.
    NotPaired,
    /// It ran to its end, but a file could not be written.
    FilesFailed,
}

impl Setup<'_> {
    /// Runs the three steps. `Err` says why it could not go on.
    pub fn run(&self, ui: &mut dyn SetupUi) -> Result<SetupEnd, String> {
        ui.say(INTRO);
        ui.say("\n1 of 3: Pair your iPhone\n");
        if !self.has_a_phone(ui)? {
            return Ok(SetupEnd::NotPaired);
        }
        ui.say("\n2 of 3: Try it\n");
        self.try_it(ui)?;
        ui.say("\n3 of 3: Tell your agents\n");
        self.tell_agents(ui)
    }

    /// Whether a phone is paired in the end. One that already is counts, unless
    /// the person wants to pair again. One paired through another hub than the
    /// one wanted now counts, too, but not without a word.
    fn has_a_phone(&self, ui: &mut dyn SetupUi) -> Result<bool, String> {
        let links = self.home.load_links().map_err(|e| e.to_string())?;
        if links.is_empty() {
            return pair_and_say(self.home, self.hub, self.name, ui);
        }
        let phones = listed(&distinct(links.iter().map(|l| l.device_name.as_str())));
        let hubs = distinct(links.iter().map(|l| l.hub.as_str()));
        let wanted = self.hub.url();
        let same_hub = hubs.contains(&wanted);
        let hubs = listed(&hubs);
        let answer = ui.ask(&if same_hub {
            format!(
                "This computer is already paired with {phones}. Pair another phone, or the same one again? [y/N] "
            )
        } else {
            format!(
                "This computer is already paired with {phones}, but through {hubs}. Pair a phone through {wanted}, too? [y/N] "
            )
        })?;
        if is_yes(&answer) {
            return pair_and_say(self.home, self.hub, self.name, ui);
        }
        if !same_hub {
            ui.say(&format!("Going on with {hubs}."));
        }
        Ok(true)
    }

    /// Sends a request that asks nothing, as often as the person wants one.
    fn try_it(&self, ui: &mut dyn SetupUi) -> Result<(), String> {
        let mut question =
            "Lock your iPhone, then press Return: a test request comes in. (s skips this) ";
        let mut focus_said = false;
        while ui.ask(question)? != "s" {
            let result = ask(self.home, &test_request(), &mut |line| ui.say(&line));
            match result.outcome {
                AskOutcome::Approved { device } => {
                    ui.say(&format!("Approved on {device}. It works."));
                    break;
                }
                AskOutcome::Denied { device, .. } => {
                    ui.say(&format!("Denied on {device}. It works, too."));
                    break;
                }
                AskOutcome::TimedOut | AskOutcome::Pending => {
                    ui.say(&format!(
                        "No answer within {TEST_SECS} s. If nothing came in, look at the iPhone's Settings > Notifications > Ripcord:\nnotifications have to be allowed there."
                    ));
                    if !focus_said {
                        ui.say(FOCUS);
                        focus_said = true;
                    }
                }
                AskOutcome::Invalid { device, reason } => {
                    ui.say(&format!(
                        "The answer from {device} failed verification ({reason})."
                    ));
                }
                AskOutcome::Unavailable { message, .. } => ui.say(&message),
            }
            question = "\nPress Return to send another one. (s skips this) ";
        }
        if !focus_said {
            ui.say(FOCUS);
        }
        Ok(())
    }

    /// Offers the files, adds them with a yes, and says where advice ends.
    fn tell_agents(&self, ui: &mut dyn SetupUi) -> Result<SetupEnd, String> {
        let names = self.agents.names();
        if names.is_empty() {
            ui.say(
                "No Claude Code, Codex or OpenClaw on this computer, so there is nobody to tell.",
            );
            ui.say("\nDone. A script can ask you, too:");
            ui.say(SCRIPT_LINE);
            return Ok(SetupEnd::Finished);
        }
        ui.say(&format!("Found on this computer: {}.", listed(&names)));
        if !self.on_path {
            ui.say(NOT_ON_PATH);
        }
        let files: Vec<(AgentFile, FileState)> = self
            .agents
            .files()
            .into_iter()
            .map(|file| {
                let state = file.state();
                (file, state)
            })
            .collect();
        let end = if files.iter().all(|(_, state)| *state == FileState::Same) {
            ui.say("They have Ripcord's instructions already.");
            SetupEnd::Finished
        } else {
            ui.say(OFFER);
            for (file, state) in &files {
                let note = match state {
                    FileState::Missing => "",
                    FileState::Same => " (already there)",
                    FileState::Different => " (replaces a different one)",
                };
                let path = self.agents.shown(&file.path);
                ui.say(&format!("  {path}{note}\n    {}", file.purpose));
            }
            if self.agreed(ui, &files)? {
                self.add(ui, &files)
            } else {
                ui.say("Nothing was added.");
                SetupEnd::Finished
            }
        };
        ui.say(
            "\nDone. Instructions are advice: an agent can miss them. Where nothing may happen without you, put the question\ninto the script itself:",
        );
        ui.say(SCRIPT_LINE);
        Ok(end)
    }

    /// Asks for the yes, and shows the files first if the person wants that.
    fn agreed(
        &self,
        ui: &mut dyn SetupUi,
        files: &[(AgentFile, FileState)],
    ) -> Result<bool, String> {
        let answer = ui.ask("\nAdd them? (y for yes, s to see them first, Return for no) ")?;
        if answer != "s" {
            return Ok(is_yes(&answer));
        }
        let mut seen: Vec<&str> = Vec::new();
        for (file, _) in files {
            if seen.contains(&file.content) {
                continue;
            }
            seen.push(file.content);
            ui.say("");
            for (other, _) in files.iter().filter(|(f, _)| f.content == file.content) {
                ui.say(&format!("--- {}", self.agents.shown(&other.path)));
            }
            ui.say(file.content.trim_end());
        }
        let answer = ui.ask("\nAdd them? (y for yes, Return for no) ")?;
        Ok(is_yes(&answer))
    }

    /// Writes every file that isn't there yet, also after one that fails.
    fn add(&self, ui: &mut dyn SetupUi, files: &[(AgentFile, FileState)]) -> SetupEnd {
        let (mut added, mut failed) = (0, 0);
        for (file, _) in files.iter().filter(|(_, state)| *state != FileState::Same) {
            match file.write() {
                Ok(()) => added += 1,
                Err(e) => {
                    failed += 1;
                    let path = self.agents.shown(&file.path);
                    ui.say(&format!("Could not write {path}: {e}"));
                }
            }
        }
        if added > 0 {
            let what = if failed > 0 {
                "The rest was added"
            } else {
                "Added"
            };
            ui.say(&format!(
                "{what}. Restart your agents so that they find them."
            ));
        }
        if failed > 0 {
            SetupEnd::FilesFailed
        } else {
            SetupEnd::Finished
        }
    }
}

/// Pairs through `hub` and says how it turned out: whether a phone is paired.
pub fn pair_and_say(
    home: &Home,
    hub: &HubClient,
    name: &str,
    ui: &mut dyn SetupUi,
) -> Result<bool, String> {
    let (paired, line) = match pair(home, hub, name, ui).map_err(|e| e.to_string())? {
        PairOutcome::Paired(link) => (true, format!("Paired with {}.", link.device_name)),
        PairOutcome::Declined => (false, "Not paired.".to_owned()),
        PairOutcome::PhoneDeclined => (false, "The phone declined.".to_owned()),
    };
    ui.say(&line);
    Ok(paired)
}

/// An ordinary approval that says what it is.
fn test_request() -> AskSpec {
    AskSpec {
        title: "Is Ripcord working?".to_owned(),
        body: Some("This is a test. Nothing happens, whichever way you answer.".to_owned()),
        fields: Vec::new(),
        severity: Severity::Info,
        auth: None,
        timeout_secs: TEST_SECS,
        wait_secs: None,
        key: None,
        grant: None,
        reason: None,
    }
}

/// Each name once, in the order of their first appearance.
fn distinct<'a>(names: impl Iterator<Item = &'a str>) -> Vec<&'a str> {
    let mut seen = Vec::new();
    for name in names {
        if !seen.contains(&name) {
            seen.push(name);
        }
    }
    seen
}

/// `A`, `A and B`, `A, B and C`.
fn listed(names: &[&str]) -> String {
    match names {
        [] => String::new(),
        [one] => (*one).to_owned(),
        [first @ .., last] => format!("{} and {last}", first.join(", ")),
    }
}
