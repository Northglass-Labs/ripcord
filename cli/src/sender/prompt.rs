//! What a person types at the terminal while `ripcord pair` or `ripcord setup`
//! runs: `c` copies the pairing link, and other lines answer the questions.

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::process::{Command, Stdio};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

/// The OSC 52 sequence that asks a terminal to put `text` on its own
/// computer's or phone's clipboard, over SSH too.
pub fn osc52(text: &str) -> String {
    format!("\u{1b}]52;c;{}\u{7}", STANDARD.encode(text))
}

/// Where `c` puts the link.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Clipboard {
    /// The clipboard of the Mac this runs on.
    ThisMac,
    /// The clipboard of whatever shows the terminal, through [`osc52`].
    Terminal,
}

impl Clipboard {
    /// Over SSH the person is at another device, so this computer's clipboard
    /// is the wrong one.
    pub fn choose(ssh: bool, macos: bool) -> Clipboard {
        if macos && !ssh {
            Clipboard::ThisMac
        } else {
            Clipboard::Terminal
        }
    }

    /// Copies `text` and says so. A terminal never reports whether it took the
    /// text, so that note says what to do if it did not.
    fn copy(self, text: &str, output: &mut dyn Write) -> io::Result<()> {
        match self {
            Clipboard::ThisMac => match pbcopy(text) {
                Ok(()) => writeln!(output, "Copied the link."),
                Err(e) => writeln!(output, "Could not copy the link ({e}); copy it from above."),
            },
            Clipboard::Terminal => writeln!(
                output,
                "{}Sent the link to your clipboard. If it isn't there, this terminal doesn't allow it: copy the link from above.",
                osc52(text)
            ),
        }?;
        output.flush()
    }
}

/// The link goes in on stdin, so it is never in the process list.
fn pbcopy(text: &str) -> io::Result<()> {
    let mut child = Command::new("/usr/bin/pbcopy")
        .stdin(Stdio::piped())
        .spawn()?;
    if let Some(mut stdin) = child.stdin.take() {
        stdin.write_all(text.as_bytes())?;
    }
    let status = child.wait()?;
    if status.success() {
        Ok(())
    } else {
        Err(io::Error::other(format!("pbcopy: {status}")))
    }
}

struct Screen {
    output: Box<dyn Write + Send>,
    /// The question on screen, while one waits for its answer.
    question: Option<String>,
    /// The link that `c` copies, while one is offered.
    link: Option<String>,
}

/// Reads the terminal for a whole run. One reader serves every use, so a `c` is
/// never taken for an answer, nor a line typed early for the answer to a later
/// question.
pub struct Prompt {
    screen: Arc<Mutex<Screen>>,
    answers: Receiver<String>,
}

impl Prompt {
    /// Starts reading `input`.
    pub fn start(
        input: impl Read + Send + 'static,
        output: impl Write + Send + 'static,
        clipboard: Clipboard,
    ) -> Prompt {
        let screen = Arc::new(Mutex::new(Screen {
            output: Box::new(output),
            question: None,
            link: None,
        }));
        let (sender, answers) = channel();
        let shared = Arc::clone(&screen);
        std::thread::spawn(move || read_lines(input, &shared, &sender, clipboard));
        Prompt { screen, answers }
    }

    /// From now on a line that says `c` copies `link`; `None` ends that.
    pub fn offer_link(&self, link: Option<String>) {
        lock(&self.screen).link = link;
    }

    /// Shows `question` and returns the line typed after it, trimmed and in
    /// lower case. `Err` when the terminal is gone.
    pub fn ask(&self, question: &str) -> Result<String, String> {
        {
            let mut screen = lock(&self.screen);
            write!(screen.output, "{question}")
                .and_then(|()| screen.output.flush())
                .map_err(|e| e.to_string())?;
            screen.question = Some(question.to_owned());
        }
        self.answers
            .recv()
            .map_err(|_| "the terminal closed".to_owned())
    }

    /// Asks whether the phone shows the same code. The link is of no use after
    /// that, and it holds the pairing secret, so it is no longer offered.
    pub fn confirm(&self, device_name: &str, code: &str) -> Result<bool, String> {
        let answer = self.ask(&format!("Pair \"{device_name}\" (code {code})? [y/N] "));
        self.offer_link(None);
        answer.map(|answer| is_yes(&answer))
    }
}

/// Whether an answer from [`Prompt::ask`] is a yes: only `y` and `yes` are.
pub fn is_yes(answer: &str) -> bool {
    matches!(answer, "y" | "yes")
}

fn lock(screen: &Mutex<Screen>) -> MutexGuard<'_, Screen> {
    screen.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Ends when the input does, which leaves a question without an answer.
fn read_lines(
    input: impl Read,
    screen: &Mutex<Screen>,
    answers: &Sender<String>,
    clipboard: Clipboard,
) {
    let mut input = BufReader::new(input);
    let mut line = String::new();
    while matches!(input.read_line(&mut line), Ok(n) if n > 0) {
        let typed = line.trim().to_ascii_lowercase();
        line.clear();
        let mut screen = lock(screen);
        if let Some(link) = screen.link.clone().filter(|_| typed == "c") {
            let question = screen.question.clone().unwrap_or_default();
            let shown = clipboard
                .copy(&link, &mut screen.output)
                .and_then(|()| write!(screen.output, "{question}"))
                .and_then(|()| screen.output.flush());
            if shown.is_err() {
                return;
            }
        } else if screen.question.take().is_some() && answers.send(typed).is_err() {
            return;
        }
    }
}
