#![allow(dead_code)]
//! Helpers shared by the end-to-end tests: the hub address, throwaway state
//! directories and the `ripcord` binary run as a child process.

use crate::device::{Claim, DeviceLink, SimDevice};
use ripcord::card::Card;
use ripcord::encoding::b64url_encode;
use ripcord::envelope::seal_card;
use ripcord::pairing::PairingInvite;
use ripcord::sender::cards::{AskSpec, approval_card};
use ripcord::sender::hub::{HubClient, HubError, Submission};
use ripcord::sender::pair::{PairError, PairOutcome, PairUi, pair};
use ripcord::sender::store::{Home, Link};
use std::io::Read;
use std::os::unix::fs::DirBuilderExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::sync::OnceLock;
use std::sync::mpsc::{self, Receiver, Sender};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// The local hub's address, set by `scripts/cli-e2e.sh`.
pub fn hub_url() -> String {
    std::env::var("RIPCORD_E2E_HUB").unwrap_or_else(|_| panic!("run scripts/cli-e2e.sh"))
}

fn random_hex(bytes: usize) -> String {
    let mut buf = vec![0u8; bytes];
    getrandom::fill(&mut buf).expect("system randomness");
    buf.iter().map(|b| format!("{b:02x}")).collect()
}

/// A unique 0700 state directory, removed on drop.
pub struct TempHome {
    dir: PathBuf,
}

impl TempHome {
    pub fn new() -> TempHome {
        let dir = std::env::temp_dir().join(format!("ripcord-home-{}", random_hex(8)));
        std::fs::DirBuilder::new()
            .mode(0o700)
            .create(&dir)
            .expect("create the test home");
        TempHome { dir }
    }

    pub fn path(&self) -> &Path {
        &self.dir
    }

    pub fn home(&self) -> Home {
        Home::at(&self.dir)
    }
}

impl Drop for TempHome {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

/// `prefix`, a space, and 8 random hex digits.
pub fn unique_title(prefix: &str) -> String {
    format!("{prefix} {}", random_hex(4))
}

fn command(home: &Path, args: &[&str]) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_ripcord"));
    cmd.args(args)
        .env("RIPCORD_HOME", home)
        .env_remove("RIPCORD_HUB")
        .stdin(Stdio::null());
    cmd
}

/// Run the CLI to completion; panics after 120 seconds.
pub fn run_cli(home: &Path, args: &[&str]) -> Output {
    let mut cmd = command(home, args);
    cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
    let child = cmd.spawn().expect("start ripcord");
    finish(child, Duration::from_secs(120))
}

/// Start the CLI with stdout and stderr piped.
pub fn spawn_cli(home: &Path, args: &[&str]) -> Child {
    let mut cmd = command(home, args);
    cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
    cmd.spawn().expect("start ripcord")
}

fn drain(pipe: Option<impl Read + Send + 'static>) -> thread::JoinHandle<Vec<u8>> {
    thread::spawn(move || {
        let mut out = Vec::new();
        if let Some(mut pipe) = pipe {
            let _ = pipe.read_to_end(&mut out);
        }
        out
    })
}

/// Wait for the child to exit; kills it and panics after `within`.
pub fn finish(mut child: Child, within: Duration) -> Output {
    let stdout = drain(child.stdout.take());
    let stderr = drain(child.stderr.take());
    let start = Instant::now();
    let status = loop {
        match child.try_wait().expect("poll the child") {
            Some(status) => break status,
            None if start.elapsed() > within => {
                let _ = child.kill();
                let _ = child.wait();
                panic!("ripcord did not finish within {within:?}");
            }
            None => thread::sleep(Duration::from_millis(50)),
        }
    };
    Output {
        status,
        stdout: stdout.join().expect("stdout reader"),
        stderr: stderr.join().expect("stderr reader"),
    }
}

/// The sender name every pairing in the tests uses.
pub const SENDER_NAME: &str = "studio mac";

/// What a pairing run produced.
pub struct PairRun<T> {
    pub result: Result<PairOutcome, PairError>,
    /// The device name and code that `confirm` received.
    pub shown: Option<(String, String)>,
    pub device: T,
}

struct TestUi<'a> {
    invites: Sender<String>,
    confirm: bool,
    release: Option<&'a Receiver<()>>,
    shown: &'a mut Option<(String, String)>,
}

impl PairUi for TestUi<'_> {
    fn show_invite(&mut self, invite: &PairingInvite) {
        self.invites
            .send(invite.to_uri())
            .expect("the device side is waiting");
    }

    fn confirm(&mut self, device_name: &str, code: &str) -> Result<bool, String> {
        *self.shown = Some((device_name.to_owned(), code.to_owned()));
        if let Some(release) = self.release {
            let _ = release.recv_timeout(Duration::from_secs(60));
        }
        Ok(self.confirm)
    }
}

/// Runs `pair` against the local hub on this thread, and `device_side` (given
/// the invite URI) on another. A 429 is waited out and tried again.
pub fn pair_with<T: Send>(
    home: &Home,
    confirm: bool,
    release: Option<Receiver<()>>,
    device_side: impl FnOnce(String) -> T + Send,
) -> PairRun<T> {
    let hub = HubClient::new(&hub_url()).expect("the hub URL");
    let (tx, rx) = mpsc::channel::<String>();
    thread::scope(|scope| {
        let handle = scope.spawn(move || {
            let uri = rx
                .recv_timeout(Duration::from_secs(300))
                .expect("pair never showed an invite");
            device_side(uri)
        });
        let mut shown = None;
        let mut attempt = 1;
        let result = loop {
            let mut ui = TestUi {
                invites: tx.clone(),
                confirm,
                release: release.as_ref(),
                shown: &mut shown,
            };
            let result = pair(home, &hub, SENDER_NAME, &mut ui);
            match result {
                Err(PairError::Hub(HubError::Status {
                    status: 429,
                    retry_after,
                    ..
                })) if attempt < 4 => {
                    attempt += 1;
                    thread::sleep(Duration::from_secs(retry_after.unwrap_or(60)));
                }
                other => break other,
            }
        };
        drop(tx);
        match handle.join() {
            Ok(device) => PairRun {
                result,
                shown,
                device,
            },
            Err(panic) => {
                eprintln!("the device side panicked; pair returned {result:?}");
                std::panic::resume_unwind(panic)
            }
        }
    })
}

/// Pairs `device` with the home: it claims, the sender confirms, and the
/// device waits for the confirmation.
pub fn pair_device(home: &Home, device: &SimDevice) -> DeviceLink {
    let run = pair_with(home, true, None, |uri| {
        let claim = device.claim(&uri);
        device.wait_confirmed(&claim)
    });
    assert!(
        matches!(run.result, Ok(PairOutcome::Paired(_))),
        "{:?}",
        run.result
    );
    run.device
}

/// A home paired with a simulated phone.
pub struct Phone {
    pub home: TempHome,
    pub device: SimDevice,
    pub link: DeviceLink,
    pub claim: Claim,
    /// The device name and code that the sender's prompt showed.
    pub shown: (String, String),
}

/// One home paired with `Test iPhone`, made once for all the tests.
pub fn shared() -> &'static Phone {
    static PHONE: OnceLock<Phone> = OnceLock::new();
    PHONE.get_or_init(|| {
        let home = TempHome::new();
        let device = SimDevice::new(&hub_url(), "Test iPhone");
        let run = pair_with(&home.home(), true, None, |uri| {
            let claim = device.claim(&uri);
            let link = device.wait_confirmed(&claim);
            (claim, link)
        });
        assert!(
            matches!(run.result, Ok(PairOutcome::Paired(_))),
            "{:?}",
            run.result
        );
        let (claim, link) = run.device;
        Phone {
            home,
            device,
            link,
            claim,
            shown: run.shown.expect("the prompt was shown"),
        }
    })
}

/// One home paired with two phones, `Test iPhone` and `Work iPad`.
pub struct PhoneSet {
    pub home: TempHome,
    pub phones: Vec<(SimDevice, DeviceLink)>,
}

/// One home paired with `Test iPhone` and then `Work iPad`, made once.
pub fn two_phones() -> &'static PhoneSet {
    static SET: OnceLock<PhoneSet> = OnceLock::new();
    SET.get_or_init(|| {
        let home = TempHome::new();
        let mut phones = Vec::new();
        for name in ["Test iPhone", "Work iPad"] {
            let device = SimDevice::new(&hub_url(), name);
            let link = pair_device(&home.home(), &device);
            phones.push((device, link));
        }
        PhoneSet { home, phones }
    })
}

/// A new home holding a copy of `from`'s sender key and links, modes kept.
pub fn copy_home(from: &Home) -> TempHome {
    let copy = TempHome::new();
    for name in ["sender-key", "links.json"] {
        std::fs::copy(from.dir().join(name), copy.path().join(name)).expect("copy a state file");
    }
    copy
}

/// `template` aimed at a hub that is not listening, under another name.
pub fn dead_link(template: &Link, name: &str) -> Link {
    let mut link = template.clone();
    link.hub = crate::fakehub::closed_port_url();
    link.device_name = name.to_owned();
    link
}

/// The single JSON line on the CLI's stdout.
pub fn report_of(output: &Output) -> serde_json::Value {
    let text = String::from_utf8_lossy(&output.stdout);
    let mut lines = text.lines();
    let line = lines.next().expect("a JSON line on stdout");
    assert!(
        lines.next().is_none(),
        "more than one line on stdout: {text}"
    );
    serde_json::from_str(line).unwrap_or_else(|e| panic!("not JSON ({e}): {line}"))
}

/// A request posted straight to the hub, without the CLI.
pub struct Posted {
    pub request_id: String,
    pub card: Card,
    pub card_hash: [u8; 32],
}

/// Builds an approval card, seals it for the phone and submits it (H7) with
/// the phone's link, so a test can wait for it without running `ask`.
pub fn post_request(phone: &Phone, title: &str, timeout_secs: u64) -> Posted {
    let home = phone.home.home();
    let key = home
        .load_key()
        .expect("the sender key loads")
        .expect("the sender key exists");
    let link = home
        .load_links()
        .expect("the links load")
        .into_iter()
        .next()
        .expect("the phone is linked");
    let request_id = ripcord::card::new_request_id();
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("the clock is after 1970")
        .as_secs();
    let spec = AskSpec {
        title: title.to_owned(),
        body: None,
        fields: Vec::new(),
        severity: ripcord::card::Severity::Warning,
        auth: None,
        timeout_secs,
        wait_secs: None,
        key: None,
        grant: None,
        reason: None,
    };
    let card = approval_card(&spec, &request_id, now).expect("a valid card");
    let keys = link.device_keys().expect("the device keys");
    let sealed =
        seal_card(&key, &keys.kem, &link.inbox_id, &link.sender_id, &card).expect("the card seals");
    let submission = Submission {
        request_id: request_id.clone(),
        sender_id: link.sender_id.clone(),
        kind: card.kind,
        expires_at: card.expires_at,
        enc: b64url_encode(&sealed.envelope.enc),
        ct: b64url_encode(&sealed.envelope.ct),
    };
    HubClient::new(&link.hub)
        .expect("the hub URL")
        .submit(&link.inbox_id, &link.sender_token, &submission)
        .expect("the hub takes the request");
    Posted {
        request_id,
        card,
        card_hash: sealed.card_hash,
    }
}
