#![forbid(unsafe_code)]
//! The `ripcord` command-line tool.

use clap::builder::NonEmptyStringValueParser;
use clap::error::ErrorKind;
use clap::{CommandFactory, Parser, Subcommand, ValueEnum, value_parser};
use ripcord::card::{Auth, CardField, Severity};
use ripcord::pairing::PairingInvite;
use ripcord::sender::agents::{Agents, on_path};
use ripcord::sender::ask::{
    AskOutcome, AskResult, UnavailableReason, ask, notify, wait_for_answer,
};
use ripcord::sender::cards::{AskSpec, NoticeSpec, REASON_MAX_CHARS, valid_reason};
use ripcord::sender::grants::{
    DEFAULT_GRANT_SECS, GrantError, GrantSpec, GrantStore, parse_duration, valid_scope,
};
use ripcord::sender::hub::HubClient;
use ripcord::sender::manage::{doctor, parse_target, unpair};
use ripcord::sender::pair::{PairUi, choose_hub};
use ripcord::sender::prompt::{Clipboard, Prompt};
use ripcord::sender::setup::{Setup, SetupEnd, SetupUi, pair_and_say};
use ripcord::sender::store::{Home, StoreError};
use ripcord::sender::text::{default_sender_name, parse_field, qr_text, utc_date};
use std::fs::OpenOptions;
use std::io::{IsTerminal, Write};
use std::process::ExitCode;

/// Exit code for every failure that is not an answer.
const FAILED: u8 = 3;

#[derive(Parser)]
#[command(
    name = "ripcord",
    version,
    about = "Ask a person to approve what an agent is about to do",
    subcommand_required = true
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Start here: pair your iPhone, try it, and tell your coding agents to ask
    #[command(disable_help_flag = true)]
    Setup {
        /// The hub's address, like https://hub.example.com (default: $RIPCORD_HUB, else https://hub.getripcord.app)
        #[arg(long)]
        hub: Option<String>,
        /// The name the phone shows for this computer (default: the host name)
        #[arg(long)]
        name: Option<String>,
    },
    /// Pair with a phone: show a QR code, then compare the code on both screens
    #[command(disable_help_flag = true)]
    Pair {
        /// The hub's address, like https://hub.example.com (default: $RIPCORD_HUB, else https://hub.getripcord.app)
        #[arg(long)]
        hub: Option<String>,
        /// The name the phone shows for this computer (default: the host name)
        #[arg(long)]
        name: Option<String>,
    },
    /// Ask every paired phone to approve something and wait for the answer
    #[command(disable_help_flag = true)]
    Ask {
        /// What is being asked
        title: String,
        /// More detail
        #[arg(long)]
        body: Option<String>,
        /// A detail line, KEY=VALUE (repeatable)
        #[arg(long = "field", value_name = "KEY=VALUE", value_parser = parse_field)]
        fields: Vec<CardField>,
        /// How urgent it is
        #[arg(long, value_enum, default_value = "warning")]
        severity: SeverityArg,
        /// What the phone must check before answering (default: unlock, or biometric for critical)
        #[arg(long, value_enum)]
        auth: Option<AuthArg>,
        /// Seconds the request stays open for an answer, 1 to 604800
        #[arg(long, default_value_t = 300, value_parser = value_parser!(u64).range(1..=604800))]
        timeout: u64,
        /// Seconds this call waits before exiting 5 (pending) with the request still open, 1 to --timeout (default: --timeout)
        #[arg(long, value_parser = value_parser!(u64).range(1..=604800))]
        wait: Option<u64>,
        /// Name this exact request: a later ask with the same key and the same card picks up its answer instead of asking again
        #[arg(long, value_name = "TEXT", value_parser = NonEmptyStringValueParser::new())]
        key: Option<String>,
        /// Why you ask, in one line of up to 200 characters: the card shows "Why: TEXT", and a later --key ask may word it differently
        #[arg(long, value_name = "TEXT", value_parser = parse_reason)]
        reason: Option<String>,
        /// Ask for a grant: an approval covers later asks with the same --grant SCOPE for a while
        #[arg(long, value_name = "SCOPE", value_parser = parse_scope)]
        grant: Option<String>,
        /// How long the grant lasts, like 30m or 2h, up to 8h (default: 1h)
        #[arg(long = "for", value_name = "DURATION", value_parser = parse_duration_arg, requires = "grant")]
        for_secs: Option<u64>,
        /// Print the result as one JSON line on stdout
        #[arg(long)]
        json: bool,
    },
    /// Wait until the request that an `ask --key` left open is answered or ends, without using the answer
    #[command(disable_help_flag = true)]
    Wait {
        /// The key of that ask
        #[arg(long, value_name = "TEXT", value_parser = NonEmptyStringValueParser::new())]
        key: String,
    },
    /// Send a notice to every paired phone; no answer is needed
    #[command(disable_help_flag = true)]
    Notify {
        /// What happened
        title: String,
        /// More detail
        #[arg(long)]
        body: Option<String>,
        /// A detail line, KEY=VALUE (repeatable)
        #[arg(long = "field", value_name = "KEY=VALUE", value_parser = parse_field)]
        fields: Vec<CardField>,
        /// How urgent it is
        #[arg(long, value_enum, default_value = "info")]
        severity: SeverityArg,
    },
    /// List the paired phones
    #[command(disable_help_flag = true)]
    Devices,
    /// Unpair a phone, by its number in `ripcord devices` or its exact name
    #[command(disable_help_flag = true)]
    Unpair {
        /// The phone's number or name
        device: Option<String>,
        /// Unpair every phone
        #[arg(long)]
        all: bool,
    },
    /// Check the local state, the hub and the clock
    #[command(disable_help_flag = true)]
    Doctor {
        /// Also check this hub, like https://hub.example.com
        #[arg(long)]
        hub: Option<String>,
    },
    /// List or revoke the grants on this computer
    #[command(disable_help_flag = true, subcommand)]
    Grant(GrantCommand),
}

#[derive(Subcommand)]
enum GrantCommand {
    /// Show the live grants and when they end
    #[command(disable_help_flag = true)]
    List,
    /// End a grant now, by its scope
    #[command(disable_help_flag = true)]
    Revoke {
        /// The grant's scope
        #[arg(value_parser = parse_scope, required_unless_present = "all", conflicts_with = "all")]
        scope: Option<String>,
        /// End every grant
        #[arg(long)]
        all: bool,
    },
}

fn parse_scope(text: &str) -> Result<String, GrantError> {
    if valid_scope(text) {
        Ok(text.to_owned())
    } else {
        Err(GrantError::Scope)
    }
}

fn parse_reason(text: &str) -> Result<String, String> {
    if valid_reason(text) {
        Ok(text.to_owned())
    } else {
        Err(format!(
            "a reason is one line of 1 to {REASON_MAX_CHARS} characters, not blank, with no control characters"
        ))
    }
}

fn parse_duration_arg(text: &str) -> Result<u64, GrantError> {
    parse_duration(text)
}

#[derive(Clone, Copy, ValueEnum)]
enum SeverityArg {
    Info,
    Warning,
    Critical,
}

impl From<SeverityArg> for Severity {
    fn from(s: SeverityArg) -> Severity {
        match s {
            SeverityArg::Info => Severity::Info,
            SeverityArg::Warning => Severity::Warning,
            SeverityArg::Critical => Severity::Critical,
        }
    }
}

#[derive(Clone, Copy, ValueEnum)]
enum AuthArg {
    Unlock,
    Biometric,
}

impl From<AuthArg> for Auth {
    fn from(a: AuthArg) -> Auth {
        match a {
            AuthArg::Unlock => Auth::Unlock,
            AuthArg::Biometric => Auth::Biometric,
        }
    }
}

fn main() -> ExitCode {
    let cli = match Cli::try_parse() {
        Ok(cli) => cli,
        Err(err) => {
            let _ = err.print();
            let ok = matches!(
                err.kind(),
                ErrorKind::DisplayHelp | ErrorKind::DisplayVersion
            );
            return ExitCode::from(if ok { 0 } else { FAILED });
        }
    };
    let result = match cli.command {
        Command::Devices => devices().map(|()| 0).map_err(|e| e.to_string()),
        Command::Setup { hub, name } => setup_command(hub, name),
        Command::Pair { hub, name } => pair_command(hub, name),
        Command::Unpair { device, all } => unpair_command(device, all),
        Command::Doctor { hub } => Ok(doctor_command(hub)),
        Command::Grant(command) => grant_command(command),
        Command::Ask {
            title,
            body,
            fields,
            severity,
            auth,
            timeout,
            wait,
            key,
            reason,
            grant,
            for_secs,
            json,
        } => {
            if let Some(wait) = wait.filter(|w| *w > timeout) {
                return usage_error(format!(
                    "--wait ({wait} s) must not be more than --timeout ({timeout} s)"
                ));
            }
            Ok(ask_command(
                AskSpec {
                    title,
                    body,
                    fields,
                    severity: severity.into(),
                    auth: auth.map(Into::into),
                    timeout_secs: timeout,
                    wait_secs: wait,
                    key,
                    grant: grant.map(|scope| GrantSpec {
                        scope,
                        for_secs: for_secs.unwrap_or(DEFAULT_GRANT_SECS),
                    }),
                    reason,
                },
                json,
            ))
        }
        Command::Wait { key } => Ok(wait_command(&key)),
        Command::Notify {
            title,
            body,
            fields,
            severity,
        } => Ok(notify_command(NoticeSpec {
            title,
            body,
            fields,
            severity: severity.into(),
        })),
    };
    match result {
        Ok(code) => ExitCode::from(code),
        Err(err) => {
            eprintln!("ripcord: {err}");
            ExitCode::from(FAILED)
        }
    }
}

/// A usage error found after parsing: printed like the parser's own, exit 3,
/// nothing on stdout (SPEC §7.6).
fn usage_error(message: String) -> ExitCode {
    let _ = Cli::command()
        .error(ErrorKind::ArgumentConflict, message)
        .print();
    ExitCode::from(FAILED)
}

/// The person at the controlling terminal: messages go to stderr, questions to
/// the terminal itself.
struct TerminalUi {
    prompt: Prompt,
}

impl TerminalUi {
    /// `None` without a terminal.
    fn open() -> Option<TerminalUi> {
        let input = OpenOptions::new()
            .read(true)
            .write(true)
            .open("/dev/tty")
            .ok()?;
        let output = input.try_clone().ok()?;
        let ssh = ["SSH_CONNECTION", "SSH_TTY"]
            .iter()
            .any(|name| std::env::var_os(name).is_some());
        let clipboard = Clipboard::choose(ssh, cfg!(target_os = "macos"));
        Some(TerminalUi {
            prompt: Prompt::start(input, output, clipboard),
        })
    }
}

impl PairUi for TerminalUi {
    fn show_invite(&mut self, invite: &PairingInvite) {
        let uri = invite.to_uri();
        eprintln!();
        eprint!("{}", qr_text(&uri, std::io::stderr().is_terminal()));
        eprintln!("{uri}");
        eprintln!(
            "Scan this with Ripcord on your iPhone, or type c and press Return to copy the link and paste it there."
        );
        eprintln!("Waiting for the phone (the code expires in 10 minutes)...");
        self.prompt.offer_link(Some(uri));
    }

    fn confirm(&mut self, device_name: &str, code: &str) -> Result<bool, String> {
        self.prompt.confirm(device_name, code)
    }
}

impl SetupUi for TerminalUi {
    fn say(&mut self, text: &str) {
        eprintln!("{text}");
    }

    fn ask(&mut self, question: &str) -> Result<String, String> {
        self.prompt.ask(question)
    }
}

/// What pairing starts from. A person must compare the code, so without a
/// terminal it fails before a hub hears of it.
struct Pairing {
    ui: TerminalUi,
    hub: HubClient,
    name: String,
    home: Home,
}

impl Pairing {
    fn prepare(hub: Option<String>, name: Option<String>) -> Result<Pairing, String> {
        let ui = TerminalUi::open()
            .ok_or("pairing needs a terminal: a person must compare the code shown on the phone")?;
        let hub = choose_hub(hub, std::env::var("RIPCORD_HUB").ok());
        Ok(Pairing {
            ui,
            hub: HubClient::new(&hub).map_err(|e| e.to_string())?,
            name: name.unwrap_or_else(default_sender_name),
            home: Home::resolve().map_err(|e| e.to_string())?,
        })
    }
}

fn pair_command(hub: Option<String>, name: Option<String>) -> Result<u8, String> {
    let mut p = Pairing::prepare(hub, name)?;
    let paired = pair_and_say(&p.home, &p.hub, &p.name, &mut p.ui)?;
    Ok(if paired { 0 } else { 1 })
}

fn setup_command(hub: Option<String>, name: Option<String>) -> Result<u8, String> {
    let mut p = Pairing::prepare(hub, name)?;
    let setup = Setup {
        home: &p.home,
        hub: &p.hub,
        name: &p.name,
        agents: &Agents::from_env(),
        on_path: on_path(std::env::var_os("PATH").as_deref()),
    };
    Ok(match setup.run(&mut p.ui)? {
        SetupEnd::Finished => 0,
        SetupEnd::NotPaired => 1,
        SetupEnd::FilesFailed => FAILED,
    })
}

fn devices() -> Result<(), StoreError> {
    let links = Home::resolve()?.load_links()?;
    let mut out = String::new();
    if links.is_empty() {
        out.push_str("No paired devices.\n");
    }
    for (i, link) in links.iter().enumerate() {
        out.push_str(&format!(
            "{}  {}  {}  paired {}\n",
            i + 1,
            link.device_name,
            link.hub,
            utc_date(link.paired_at)
        ));
    }
    let _ = std::io::stdout().write_all(out.as_bytes());
    Ok(())
}

fn say_on_stderr(line: String) {
    eprintln!("{line}");
}

fn now_unix() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// How long until `until`, like "59 min" or "2 h 5 min".
fn remaining(until: u64) -> String {
    let mins = until.saturating_sub(now_unix()).div_ceil(60);
    match (mins / 60, mins % 60) {
        (0, 0) => "under a minute".to_string(),
        (0, m) => format!("{m} min"),
        (h, 0) => format!("{h} h"),
        (h, m) => format!("{h} h {m} min"),
    }
}

fn grant_command(command: GrantCommand) -> Result<u8, String> {
    let store = GrantStore::at(&Home::resolve().map_err(|e| e.to_string())?);
    match command {
        GrantCommand::List => {
            let grants = store.list(now_unix());
            let mut out = String::new();
            if grants.is_empty() {
                out.push_str("No live grants.\n");
            }
            for grant in grants {
                out.push_str(&format!(
                    "{}  ends in {}  approved on {}\n",
                    grant.scope,
                    remaining(grant.until),
                    grant.device
                ));
            }
            let _ = std::io::stdout().write_all(out.as_bytes());
        }
        GrantCommand::Revoke {
            scope: Some(scope), ..
        } => {
            if store.revoke(&scope).map_err(|e| e.to_string())? {
                eprintln!("Revoked the grant for {scope}.");
            } else {
                eprintln!("There is no grant for {scope}.");
            }
        }
        GrantCommand::Revoke { scope: None, .. } => {
            let n = store.revoke_all().map_err(|e| e.to_string())?;
            eprintln!("Revoked {n} grant{}.", if n == 1 { "" } else { "s" });
        }
    }
    Ok(0)
}

fn ask_command(spec: AskSpec, json: bool) -> u8 {
    let timeout = spec.timeout_secs;
    let result = match Home::resolve() {
        Ok(home) => ask(&home, &spec, &mut say_on_stderr),
        Err(e) => AskResult {
            outcome: AskOutcome::Unavailable {
                reason: UnavailableReason::BadConfig,
                message: e.to_string(),
            },
            request_id: None,
            waited_ms: 0,
            grant: None,
        },
    };
    let line = match &result.outcome {
        AskOutcome::Approved { device } => match &result.grant {
            Some(grant) => format!(
                "Approved on {device}; the grant for {} ends in {}.",
                grant.scope,
                remaining(grant.until)
            ),
            None => format!(
                "Approved on {device} after {:.1} s.",
                result.waited_ms as f64 / 1000.0
            ),
        },
        AskOutcome::Denied { device, .. } => format!("Denied on {device}."),
        AskOutcome::TimedOut => format!("No answer within {timeout} s."),
        AskOutcome::Pending => {
            "No answer yet. The request stays open until it is answered or expires.".to_string()
        }
        AskOutcome::Invalid { device, reason } => invalid_line(device, reason),
        AskOutcome::Unavailable { message, .. } => message.clone(),
    };
    eprintln!("{line}");
    if json && let Ok(text) = serde_json::to_string(&result.report()) {
        let mut out = std::io::stdout().lock();
        let _ = writeln!(out, "{text}");
        let _ = out.flush();
    }
    result.outcome.exit_code()
}

fn invalid_line(device: &str, reason: &str) -> String {
    format!("No valid answer: {device} sent an answer that failed verification ({reason}).")
}

/// Says what became of the open request: news on stdout, a failure on stderr.
fn wait_command(key: &str) -> u8 {
    let outcome = match Home::resolve() {
        Ok(home) => wait_for_answer(&home, key, &mut say_on_stderr),
        Err(e) => AskOutcome::Unavailable {
            reason: UnavailableReason::BadConfig,
            message: e.to_string(),
        },
    };
    let news = match &outcome {
        AskOutcome::Approved { device } => format!(
            "Approved on {device}. Run the command that asked once more to use this yes: it counts once, until the request expires."
        ),
        AskOutcome::Denied { device, .. } => format!("Denied on {device}."),
        AskOutcome::TimedOut | AskOutcome::Pending => {
            "The request ended without an answer.".to_string()
        }
        AskOutcome::Invalid { device, reason } => invalid_line(device, reason),
        AskOutcome::Unavailable { message, .. } => {
            eprintln!("{message}");
            return outcome.exit_code();
        }
    };
    let _ = writeln!(std::io::stdout(), "{news}");
    outcome.exit_code()
}

fn notify_command(spec: NoticeSpec) -> u8 {
    let result = match Home::resolve() {
        Ok(home) => notify(&home, &spec, &mut say_on_stderr),
        Err(e) => Err(AskOutcome::Unavailable {
            reason: UnavailableReason::BadConfig,
            message: e.to_string(),
        }),
    };
    match result {
        Ok(sent) => {
            eprintln!("Sent to {}.", sent.delivered.join(", "));
            0
        }
        Err(AskOutcome::Unavailable { message, .. }) => {
            eprintln!("{message}");
            FAILED
        }
        Err(_) => {
            eprintln!("could not send the notice");
            FAILED
        }
    }
}

fn unpair_command(device: Option<String>, all: bool) -> Result<u8, String> {
    let target = parse_target(device.as_deref(), all)?;
    let home = Home::resolve().map_err(|e| e.to_string())?;
    for gone in unpair(&home, &target, &mut say_on_stderr)? {
        eprintln!("Removed {}.", gone.device);
    }
    Ok(0)
}

fn doctor_command(hub: Option<String>) -> u8 {
    let home = match Home::resolve() {
        Ok(home) => home,
        Err(e) => {
            println!("PROBLEM  state directory: {e}");
            return FAILED;
        }
    };
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    let mut all_ok = true;
    let mut out = String::new();
    for check in doctor(&home, hub.as_deref(), now) {
        all_ok &= check.ok;
        out.push_str(&format!(
            "{}{}: {}\n",
            if check.ok { "ok       " } else { "PROBLEM  " },
            check.label,
            check.detail
        ));
    }
    let _ = std::io::stdout().write_all(out.as_bytes());
    if all_ok { 0 } else { FAILED }
}
