//! Removing paired phones and checking the setup.

use crate::sender::hub::HubClient;
use crate::sender::store::{Home, Link};
use std::fs;
use std::os::unix::fs::PermissionsExt;

/// The largest difference between the hub's clock and ours that `doctor` accepts.
pub const MAX_CLOCK_SKEW_SECS: u64 = 30;

/// Which phones to unpair.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Target {
    /// The phone at this 1-based position in `ripcord devices`.
    Number(usize),
    /// The phone with exactly this name.
    Name(String),
    /// Every phone.
    All,
}

/// Works out the target from the command line: a device or `--all`, not both.
pub fn parse_target(device: Option<&str>, all: bool) -> Result<Target, String> {
    match (device, all) {
        (Some(_), true) => Err("name a device or pass --all, not both".to_owned()),
        (None, false) => Err("name a device (see ripcord devices) or pass --all".to_owned()),
        (None, true) => Ok(Target::All),
        (Some(text), false) => match text.parse::<usize>() {
            Ok(n) if text.bytes().all(|b| b.is_ascii_digit()) => Ok(Target::Number(n)),
            _ => Ok(Target::Name(text.to_owned())),
        },
    }
}

/// The positions in `links` that `target` names, or why it names none.
pub fn select(links: &[Link], target: &Target) -> Result<Vec<usize>, String> {
    match target {
        Target::All => Ok((0..links.len()).collect()),
        Target::Number(n) if (1..=links.len()).contains(n) => Ok(vec![n - 1]),
        Target::Number(n) => Err(format!("no device number {n}")),
        Target::Name(name) => {
            let hits: Vec<usize> = links
                .iter()
                .enumerate()
                .filter(|(_, l)| &l.device_name == name)
                .map(|(i, _)| i)
                .collect();
            match hits.len() {
                0 => Err(format!("no device named {name}")),
                1 => Ok(hits),
                _ => Err(format!("several devices are named {name}; use its number")),
            }
        }
    }
}

/// A phone that was unpaired.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Removed {
    /// The phone's name.
    pub device: String,
    /// True when the hub confirmed the removal (or already had none).
    pub hub_told: bool,
}

/// Removes the chosen phones: the hub is told with each link's own token, and
/// the links are removed locally whether or not it could be.
pub fn unpair(
    home: &Home,
    target: &Target,
    say: &mut dyn FnMut(String),
) -> Result<Vec<Removed>, String> {
    let links = home.load_links().map_err(|e| e.to_string())?;
    let chosen = select(&links, target)?;
    let mut removed = Vec::new();
    for &i in &chosen {
        let link = &links[i];
        let told = HubClient::new(&link.hub)
            .and_then(|c| c.remove_sender(&link.inbox_id, &link.sender_id, &link.sender_token));
        let hub_told = match told {
            Ok(()) => true,
            Err(e) if e.is_gone() => true,
            Err(e) => {
                say(format!(
                    "{}: the hub could not be told ({e}); the phone may list this computer until it is removed there.",
                    link.device_name
                ));
                false
            }
        };
        removed.push(Removed {
            device: link.device_name.clone(),
            hub_told,
        });
    }
    let kept: Vec<Link> = links
        .into_iter()
        .enumerate()
        .filter(|(i, _)| !chosen.contains(i))
        .map(|(_, l)| l)
        .collect();
    home.save_links(&kept).map_err(|e| e.to_string())?;
    Ok(removed)
}

/// One line of the doctor's report.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Check {
    /// True when nothing is wrong.
    pub ok: bool,
    /// What was checked.
    pub label: String,
    /// What was found.
    pub detail: String,
}

fn check(ok: bool, label: impl Into<String>, detail: impl Into<String>) -> Check {
    Check {
        ok,
        label: label.into(),
        detail: detail.into(),
    }
}

/// Checks the local state and every hub the links use, plus `extra_hub`.
/// `now` is the local clock in Unix seconds.
pub fn doctor(home: &Home, extra_hub: Option<&str>, now: u64) -> Vec<Check> {
    let mut checks = Vec::new();
    let dir = home.dir();
    checks.push(match fs::metadata(dir) {
        Ok(meta) if meta.permissions().mode() & 0o022 != 0 => check(
            false,
            "state directory",
            format!(
                "{0} can be changed by other users; run: chmod 700 {0}",
                dir.display()
            ),
        ),
        Ok(_) => check(
            true,
            "state directory",
            format!("{} (private)", dir.display()),
        ),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => check(
            true,
            "state directory",
            format!("{} (not created yet)", dir.display()),
        ),
        Err(e) => check(false, "state directory", format!("{}: {e}", dir.display())),
    });
    checks.push(match home.load_key() {
        Ok(Some(_)) => check(true, "sender key", "present"),
        Ok(None) => check(false, "sender key", "missing; run ripcord setup"),
        Err(e) => check(false, "sender key", e.to_string()),
    });
    let mut hubs: Vec<String> = Vec::new();
    match home.load_links() {
        Ok(links) if links.is_empty() => checks.push(check(false, "links", "not paired")),
        Ok(links) => {
            checks.push(check(true, "links", format!("{} phone(s)", links.len())));
            for link in &links {
                if !hubs.contains(&link.hub) {
                    hubs.push(link.hub.clone());
                }
            }
        }
        Err(e) => checks.push(check(false, "links", e.to_string())),
    }
    if let Some(extra) = extra_hub
        && !hubs.iter().any(|h| h == extra)
    {
        hubs.push(extra.to_owned());
    }
    for url in &hubs {
        check_hub(url, now, &mut checks);
    }
    checks
}

fn check_hub(url: &str, now: u64, checks: &mut Vec<Check>) {
    let label = format!("hub {url}");
    let health = match HubClient::new(url).and_then(|c| c.health()) {
        Ok(h) => h,
        Err(e) => {
            checks.push(check(false, label, e.to_string()));
            return;
        }
    };
    if health.ok && health.service == "hub" && health.protocol == 1 {
        checks.push(check(true, label, "answers (protocol 1)"));
    } else {
        checks.push(check(
            false,
            label,
            format!(
                "not a Ripcord hub it understands (service {:?}, protocol {})",
                health.service, health.protocol
            ),
        ));
    }
    let diff = health.time.abs_diff(now);
    let ahead = health.time >= now;
    checks.push(check(
        diff <= MAX_CLOCK_SKEW_SECS,
        format!("clock vs {url}"),
        format!(
            "{diff} s {} (at most {MAX_CLOCK_SKEW_SECS} s)",
            if ahead { "ahead" } else { "behind" }
        ),
    ));
}
