//! What `ripcord setup` adds for the coding agents on this computer: a skill
//! that tells them when and how to ask, and the rule that lets Codex run it.

use std::ffi::OsStr;
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

/// The skill's name, which is also its folder's. It says when to use the skill,
/// because Codex shows its model the names alone.
pub const SKILL_NAME: &str = "ripcord-ask-before-deploy-publish-delete-pay";

/// The skill, in the open `SKILL.md` format.
pub const SKILL: &str =
    include_str!("../../skills/ripcord-ask-before-deploy-publish-delete-pay/SKILL.md");

/// Codex's rule file: `ripcord ask` and `ripcord wait` run outside its sandbox.
pub const CODEX_RULES: &str = include_str!("../../skills/ripcord.rules");

/// The agents found on this computer, by the folders they keep in the home.
#[derive(Clone, Debug, Default)]
pub struct Agents {
    home: PathBuf,
    claude: Option<PathBuf>,
    codex: Option<PathBuf>,
    openclaw: bool,
}

/// A file for an agent to read.
#[derive(Clone, Debug)]
pub struct AgentFile {
    /// Where it goes.
    pub path: PathBuf,
    /// What it is for, to show beside the path.
    pub purpose: String,
    /// What it says.
    pub content: &'static str,
}

/// What is at a file's place now.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FileState {
    /// Nothing.
    Missing,
    /// This very text.
    Same,
    /// Something else: an older version's text, or the person's own.
    Different,
}

impl Agents {
    /// Looks for the agents of whoever runs this.
    pub fn from_env() -> Agents {
        Agents::from_values(
            std::env::var_os("HOME").as_deref(),
            std::env::var_os("CLAUDE_CONFIG_DIR").as_deref(),
            std::env::var_os("CODEX_HOME").as_deref(),
        )
    }

    /// Looks for the agents from the three variables; an empty value counts as
    /// unset. Without a home there are none.
    pub fn from_values(
        home: Option<&OsStr>,
        claude_config_dir: Option<&OsStr>,
        codex_home: Option<&OsStr>,
    ) -> Agents {
        let set = |v: Option<&OsStr>| v.filter(|s| !s.is_empty()).map(PathBuf::from);
        let Some(home) = set(home) else {
            return Agents::default();
        };
        let folder = |moved: Option<&OsStr>, usual: &str| {
            Some(set(moved).unwrap_or_else(|| home.join(usual))).filter(|dir| dir.is_dir())
        };
        Agents {
            claude: folder(claude_config_dir, ".claude"),
            codex: folder(codex_home, ".codex"),
            openclaw: home.join(".openclaw").is_dir(),
            home,
        }
    }

    /// The agents' names, to show.
    pub fn names(&self) -> Vec<&'static str> {
        [
            (self.claude.is_some(), "Claude Code"),
            (self.codex.is_some(), "Codex"),
            (self.openclaw, "OpenClaw"),
        ]
        .into_iter()
        .filter_map(|(found, name)| found.then_some(name))
        .collect()
    }

    /// The files these agents need, whether or not they are there.
    pub fn files(&self) -> Vec<AgentFile> {
        let skill = |skills: PathBuf, readers: &str| AgentFile {
            path: skills.join(SKILL_NAME).join("SKILL.md"),
            purpose: format!("the instructions, for {readers}"),
            content: SKILL,
        };
        let mut files = Vec::new();
        if let Some(claude) = &self.claude {
            files.push(skill(claude.join("skills"), "Claude Code"));
        }
        // Codex and OpenClaw read the same folder.
        let readers = match (self.codex.is_some(), self.openclaw) {
            (true, true) => "Codex and OpenClaw",
            (true, false) => "Codex",
            (false, true) => "OpenClaw",
            (false, false) => return files,
        };
        files.push(skill(self.home.join(".agents").join("skills"), readers));
        if let Some(codex) = &self.codex {
            files.push(AgentFile {
                path: codex.join("rules").join("ripcord.rules"),
                purpose: "lets Codex run \"ripcord ask\" and \"ripcord wait\" outside its sandbox, which has no network".to_owned(),
                content: CODEX_RULES,
            });
        }
        files
    }

    /// `path` with the home as `~`.
    pub fn shown(&self, path: &Path) -> String {
        match path.strip_prefix(&self.home) {
            Ok(rest) if !self.home.as_os_str().is_empty() => format!("~/{}", rest.display()),
            _ => path.display().to_string(),
        }
    }
}

/// Whether one of the folders in a `PATH` value holds a program named `ripcord`.
/// A relative folder does not count: an agent finds it only by luck.
pub fn on_path(path: Option<&OsStr>) -> bool {
    path.is_some_and(|path| {
        std::env::split_paths(path)
            .filter(|folder| folder.is_absolute())
            .any(|folder| {
                fs::metadata(folder.join("ripcord"))
                    .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
            })
    })
}

impl AgentFile {
    /// What is at the file's place now.
    pub fn state(&self) -> FileState {
        match fs::read(&self.path) {
            Ok(bytes) if bytes == self.content.as_bytes() => FileState::Same,
            Err(e)
                if matches!(
                    e.kind(),
                    io::ErrorKind::NotFound | io::ErrorKind::NotADirectory
                ) =>
            {
                FileState::Missing
            }
            _ => FileState::Different,
        }
    }

    /// Puts the file in its place, whole or not at all. Where the place is a
    /// link, the file it leads to is replaced and the link stays.
    pub fn write(&self) -> io::Result<()> {
        let target = match fs::canonicalize(&self.path) {
            Ok(target) => target,
            // Moving a file over such a link would lose it without a word.
            Err(_) if self.path.is_symlink() => {
                return Err(io::Error::new(
                    io::ErrorKind::NotFound,
                    "it is a link to a file that is not there",
                ));
            }
            Err(_) => self.path.clone(),
        };
        let (Some(folder), Some(name)) = (target.parent(), target.file_name()) else {
            return Err(io::ErrorKind::InvalidInput.into());
        };
        fs::create_dir_all(folder)?;
        let beside = folder.join(format!(
            ".{}.{}",
            name.to_string_lossy(),
            std::process::id()
        ));
        let done = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&beside)
            .and_then(|mut file| file.write_all(self.content.as_bytes()))
            .and_then(|()| fs::rename(&beside, &target));
        if done.is_err() {
            let _ = fs::remove_file(&beside);
        }
        done
    }
}
