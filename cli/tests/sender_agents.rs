#![cfg(feature = "cli")]
//! What `ripcord setup` adds for the agents: the skill, Codex's rule, and where
//! they go. Every folder here is a temporary one.

use ripcord::sender::agents::{Agents, CODEX_RULES, FileState, SKILL, SKILL_NAME};
use std::ffi::OsStr;
use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

/// A home with these folders in it.
fn home(name: &str, folders: &[&str]) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("ripcord-agents-{}-{name}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    for folder in folders {
        fs::create_dir_all(dir.join(folder)).unwrap();
    }
    dir
}

fn agents(home: &Path) -> Agents {
    Agents::from_values(Some(home.as_os_str()), None, None)
}

/// The files, as the person sees them, each with what it is for.
fn shown(agents: &Agents) -> Vec<(String, String)> {
    agents
        .files()
        .into_iter()
        .map(|f| (agents.shown(&f.path), f.purpose))
        .collect()
}

fn claude_skill() -> String {
    format!("~/.claude/skills/{SKILL_NAME}/SKILL.md")
}

fn shared_skill() -> String {
    format!("~/.agents/skills/{SKILL_NAME}/SKILL.md")
}

fn front_matter(key: &str) -> &'static str {
    let (head, _) = SKILL
        .strip_prefix("---\n")
        .and_then(|rest| rest.split_once("\n---\n"))
        .expect("front matter");
    head.lines()
        .find_map(|l| l.strip_prefix(key)?.strip_prefix(": "))
        .unwrap_or_else(|| panic!("no {key}"))
}

/// The commands in the skill's `sh` blocks.
fn commands() -> Vec<&'static str> {
    SKILL
        .split("```sh\n")
        .skip(1)
        .flat_map(|block| block.split_once("```").expect("a closed block").0.lines())
        .collect()
}

/// Splits a line of plain words and "double quoted" parts, as a shell does.
fn words(line: &str) -> Vec<String> {
    let (mut words, mut word, mut quoted) = (Vec::new(), String::new(), false);
    for c in line.chars() {
        match c {
            '"' => quoted = !quoted,
            ' ' if !quoted => words.push(std::mem::take(&mut word)),
            c => word.push(c),
        }
    }
    words.push(word);
    words
}

fn run(name: &str, line: &str) -> Output {
    let words = words(line);
    assert_eq!(words[0], "ripcord", "{line}");
    Command::new(env!("CARGO_BIN_EXE_ripcord"))
        .args(&words[1..])
        .env_clear()
        .env("RIPCORD_HOME", home(name, &[]).join("state"))
        .output()
        .unwrap()
}

#[test]
fn the_skill_has_the_form_that_agents_read() {
    let name = front_matter("name");
    assert_eq!(name, SKILL_NAME);
    assert!((1..=64).contains(&name.len()));
    assert!(name.split('-').all(|part| {
        !part.is_empty()
            && part
                .chars()
                .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit())
    }));
    let folder = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("skills")
        .join(name)
        .join("SKILL.md");
    assert_eq!(fs::read_to_string(folder).unwrap(), SKILL);
    assert!((1..=1024).contains(&front_matter("description").chars().count()));
    // Asking and waiting, nothing else: pairing decides whose yes counts.
    assert_eq!(
        front_matter("allowed-tools"),
        "Bash(ripcord ask *) Bash(ripcord wait *)"
    );
}

#[test]
fn the_skills_own_command_runs() {
    let commands = commands();
    assert_eq!(commands.len(), 1, "{commands:?}");
    let out = run("example", commands[0]);
    let text = String::from_utf8_lossy(&out.stdout).into_owned();
    // Nothing is paired here: the command was understood, and asked nobody.
    assert_eq!(out.status.code(), Some(3), "{text}");
    assert!(text.contains(r#""error":"not_paired""#), "{text}");
    // Agents run a line of plain words without a permission prompt, not one with variables.
    assert!(!commands[0].contains(['$', '`', ';', '|', '&', '>']));
    // The wait it describes is a command, too.
    let key = commands[0]
        .split(' ')
        .find(|word| word.starts_with("--key="))
        .expect("a key");
    let out = run("wait", &format!("ripcord wait {key}"));
    let text = String::from_utf8_lossy(&out.stderr).into_owned();
    assert_eq!(out.status.code(), Some(3));
    assert!(!text.contains("Usage"), "{text}");
}

#[test]
fn the_skill_says_what_each_decision_means() {
    for decision in ["approved", "denied", "pending", "timeout"] {
        assert!(SKILL.contains(&format!("| `{decision}` |")), "{decision}");
    }
    assert!(SKILL.contains(r#"Only `"decision":"approved"` is a yes."#));
    assert!(SKILL.contains("| anything else, or an error | Leave it undone"));
}

/// The text without its line breaks.
fn skill_text() -> String {
    SKILL.split_whitespace().collect::<Vec<_>>().join(" ")
}

#[test]
fn the_skill_ends_with_silence_instead_of_asking_every_hour() {
    let text = skill_text();
    // After the hour, the same command would send a new request.
    assert!(text.contains("run the exact same command again within that hour"));
    assert!(text.contains("After the hour, treat it as `timeout`"));
    assert!(text.contains("| `timeout` | Nobody answered in time. Don't ask again."));
    // `ripcord wait` ends in this case, too, and says so in these words.
    let main = fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/src/main.rs")).unwrap();
    let ended = "The request ended without an answer";
    assert!(main.contains(ended));
    assert!(text.contains(&format!("\"{ended}\": don't ask again")));
}

#[test]
fn the_skill_keeps_the_shell_out_of_the_request() {
    // Inside double quotes a shell still runs `...` and $(...), before anybody is asked.
    assert!(
        skill_text().contains("no backticks, dollar signs, backslashes or further double quotes")
    );
}

#[test]
fn codexs_rule_covers_asking_and_waiting_only() {
    assert!(CODEX_RULES.contains(r#"pattern = ["ripcord", ["ask", "wait"]]"#));
    assert!(CODEX_RULES.contains(r#"not_match = ["ripcord unpair --all"#));
    assert_eq!(CODEX_RULES.matches("prefix_rule(").count(), 1);
}

#[test]
fn without_an_agent_there_is_nothing_to_add() {
    let home = home("none", &["Documents"]);
    assert!(agents(&home).names().is_empty());
    assert!(agents(&home).files().is_empty());
}

#[test]
fn without_a_home_no_agent_is_found() {
    let elsewhere = home("homeless", &[".claude", ".codex"]);
    for unset in [None, Some(OsStr::new(""))] {
        let agents = Agents::from_values(
            unset,
            Some(elsewhere.join(".claude").as_os_str()),
            Some(elsewhere.join(".codex").as_os_str()),
        );
        assert!(agents.names().is_empty());
        assert!(agents.files().is_empty());
    }
}

#[test]
fn claude_code_gets_the_skill() {
    let home = home("claude", &[".claude"]);
    assert_eq!(agents(&home).names(), ["Claude Code"]);
    assert_eq!(
        shown(&agents(&home)),
        [(
            claude_skill(),
            "the instructions, for Claude Code".to_owned()
        )]
    );
    assert_eq!(agents(&home).files()[0].content, SKILL);
}

#[test]
fn codex_gets_the_shared_skill_and_a_rule() {
    let home = home("codex", &[".codex"]);
    let agents = agents(&home);
    assert_eq!(agents.names(), ["Codex"]);
    let shown = shown(&agents);
    assert_eq!(
        shown[0],
        (shared_skill(), "the instructions, for Codex".to_owned())
    );
    assert_eq!(shown[1].0, "~/.codex/rules/ripcord.rules");
    assert!(shown[1].1.contains("outside its sandbox"), "{}", shown[1].1);
    assert_eq!(shown.len(), 2);
    assert_eq!(agents.files()[1].content, CODEX_RULES);
}

#[test]
fn agents_that_read_the_same_folder_share_one_skill() {
    let home = home("all", &[".claude", ".codex", ".openclaw"]);
    let agents = agents(&home);
    assert_eq!(agents.names(), ["Claude Code", "Codex", "OpenClaw"]);
    let shown = shown(&agents);
    assert_eq!(shown.len(), 3);
    assert_eq!(
        shown[1],
        (
            shared_skill(),
            "the instructions, for Codex and OpenClaw".to_owned()
        )
    );
}

#[test]
fn an_agents_own_variable_moves_its_folder() {
    let home = home("moved", &["work/claude", "work/codex", ".claude", ".codex"]);
    let (claude, codex) = (home.join("work/claude"), home.join("work/codex"));
    let agents = Agents::from_values(
        Some(home.as_os_str()),
        Some(claude.as_os_str()),
        Some(codex.as_os_str()),
    );
    let paths: Vec<PathBuf> = agents.files().into_iter().map(|f| f.path).collect();
    assert_eq!(
        paths,
        [
            claude.join("skills").join(SKILL_NAME).join("SKILL.md"),
            home.join(".agents/skills")
                .join(SKILL_NAME)
                .join("SKILL.md"),
            codex.join("rules/ripcord.rules"),
        ]
    );
    // Empty counts as unset.
    let empty = Some(OsStr::new(""));
    let agents = Agents::from_values(Some(home.as_os_str()), empty, empty);
    assert_eq!(
        agents.files()[0].path,
        home.join(".claude/skills")
            .join(SKILL_NAME)
            .join("SKILL.md")
    );
}

#[test]
fn a_file_is_added_then_known_then_replaced() {
    let home = home("write", &[".claude"]);
    let file = agents(&home).files().remove(0);
    assert_eq!(file.state(), FileState::Missing);
    file.write().unwrap();
    assert_eq!(fs::read_to_string(&file.path).unwrap(), SKILL);
    assert_eq!(file.state(), FileState::Same);
    fs::write(&file.path, "my own words\n").unwrap();
    assert_eq!(file.state(), FileState::Different);
    file.write().unwrap();
    assert_eq!(file.state(), FileState::Same);
    // Nothing else is left beside it.
    let beside = fs::read_dir(file.path.parent().unwrap()).unwrap().count();
    assert_eq!(beside, 1);
}

#[test]
fn links_into_another_folder_stay_links() {
    let home = home(
        "links",
        &[".claude", ".codex", "dotfiles/skills", "dotfiles/rules"],
    );
    symlink(home.join("dotfiles/skills"), home.join(".claude/skills")).unwrap();
    fs::create_dir_all(home.join(".codex/rules")).unwrap();
    fs::write(home.join("dotfiles/rules/old.rules"), "old\n").unwrap();
    let rule = home.join(".codex/rules/ripcord.rules");
    symlink(home.join("dotfiles/rules/old.rules"), &rule).unwrap();
    for file in agents(&home).files() {
        file.write().unwrap();
        assert_eq!(file.state(), FileState::Same);
    }
    assert!(
        fs::symlink_metadata(home.join(".claude/skills"))
            .unwrap()
            .is_symlink()
    );
    assert!(fs::symlink_metadata(&rule).unwrap().is_symlink());
    assert_eq!(
        fs::read_to_string(home.join("dotfiles/rules/old.rules")).unwrap(),
        CODEX_RULES
    );
    assert!(
        home.join("dotfiles/skills")
            .join(SKILL_NAME)
            .join("SKILL.md")
            .is_file()
    );
}

#[test]
fn a_link_that_leads_nowhere_stays_and_is_an_error() {
    let home = home("dangling", &[".codex/rules", "dotfiles"]);
    let rule = home.join(".codex/rules/ripcord.rules");
    let target = home.join("dotfiles/gone.rules");
    symlink(&target, &rule).unwrap();
    let files = agents(&home).files();
    let error = files[1].write().unwrap_err().to_string();
    assert!(
        error.contains("a link to a file that is not there"),
        "{error}"
    );
    assert!(fs::symlink_metadata(&rule).unwrap().is_symlink());
    assert!(!target.exists());
    assert_eq!(fs::read_dir(home.join(".codex/rules")).unwrap().count(), 1);
}

#[test]
fn a_place_that_cannot_be_written_is_an_error_and_leaves_no_litter() {
    let home = home("blocked", &[".claude", ".codex"]);
    fs::write(home.join(".claude/skills"), "a file, not a folder\n").unwrap();
    let files = agents(&home).files();
    assert_eq!(files[0].state(), FileState::Missing);
    assert!(files[0].write().is_err());
    // The file's own place is taken by a folder.
    fs::create_dir_all(home.join(".codex/rules/ripcord.rules/inside")).unwrap();
    assert_eq!(files[2].state(), FileState::Different);
    assert!(files[2].write().is_err());
    assert_eq!(fs::read_dir(home.join(".codex/rules")).unwrap().count(), 1);
}
