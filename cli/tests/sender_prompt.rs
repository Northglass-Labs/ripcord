#![cfg(feature = "cli")]
//! The prompt at the terminal: copying the link, and what counts as an answer.

use ripcord::sender::prompt::{Clipboard, Prompt, is_yes, osc52};
use std::io::{PipeWriter, Write, pipe};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const LINK: &str = "ripcord://pair?v=1&hub=https://hub.example.com&p=pairing-0001";

/// What the prompt wrote to the terminal.
#[derive(Clone, Default)]
struct Screen(Arc<Mutex<Vec<u8>>>);

impl Screen {
    fn text(&self) -> String {
        String::from_utf8(self.0.lock().unwrap().clone()).unwrap()
    }
    fn wait_for(&self, needle: &str) {
        let started = Instant::now();
        while !self.text().contains(needle) {
            assert!(
                started.elapsed() < Duration::from_secs(5),
                "never shown: {needle:?} in {:?}",
                self.text()
            );
            std::thread::sleep(Duration::from_millis(5));
        }
    }
}

impl Write for Screen {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(buf);
        Ok(buf.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

fn start() -> (PipeWriter, Screen, Prompt) {
    let (reader, keyboard) = pipe().unwrap();
    let screen = Screen::default();
    let prompt = Prompt::start(reader, screen.clone(), Clipboard::Terminal);
    (keyboard, screen, prompt)
}

/// The prompt while the link is on screen.
fn start_with_link() -> (PipeWriter, Screen, Prompt) {
    let (keyboard, screen, prompt) = start();
    prompt.offer_link(Some(LINK.to_owned()));
    (keyboard, screen, prompt)
}

#[test]
fn osc52_carries_the_text_in_standard_base64() {
    assert_eq!(osc52("hi?>"), "\u{1b}]52;c;aGk/Pg==\u{7}");
}

#[test]
fn over_ssh_the_link_goes_to_the_terminal_not_to_this_computer() {
    assert_eq!(Clipboard::choose(true, true), Clipboard::Terminal);
    assert_eq!(Clipboard::choose(false, true), Clipboard::ThisMac);
    assert_eq!(Clipboard::choose(true, false), Clipboard::Terminal);
    assert_eq!(Clipboard::choose(false, false), Clipboard::Terminal);
}

#[test]
fn c_copies_the_link_while_the_phone_is_awaited() {
    let (mut keyboard, screen, prompt) = start_with_link();
    keyboard.write_all(b"c\n").unwrap();
    screen.wait_for(&osc52(LINK));
    // Again, and in capitals: a phone keyboard starts a line with one.
    let once = screen.text().len();
    keyboard.write_all(b" C \n").unwrap();
    screen.wait_for(&format!("{}{}", &screen.text()[..once], osc52(LINK)));
    drop((keyboard, prompt));
}

#[test]
fn only_a_line_typed_after_the_question_answers_it() {
    let (mut keyboard, screen, prompt) = start_with_link();
    // An early yes, then a copy that proves the yes was read.
    keyboard.write_all(b"y\nc\n").unwrap();
    screen.wait_for(&osc52(LINK));
    let asked = std::thread::spawn(move || prompt.confirm("iPhone", "536 990"));
    screen.wait_for("Pair \"iPhone\" (code 536 990)? [y/N] ");
    keyboard.write_all(b"n\n").unwrap();
    assert_eq!(asked.join().unwrap(), Ok(false));
}

#[test]
fn copying_at_the_question_is_not_an_answer() {
    let (mut keyboard, screen, prompt) = start_with_link();
    let asked = std::thread::spawn(move || prompt.confirm("iPhone", "536 990"));
    screen.wait_for("[y/N] ");
    keyboard.write_all(b"c\n").unwrap();
    screen.wait_for(&osc52(LINK));
    keyboard.write_all(b"Yes\n").unwrap();
    assert_eq!(asked.join().unwrap(), Ok(true));
}

#[test]
fn a_terminal_that_goes_away_is_never_a_yes() {
    let (keyboard, _screen, prompt) = start();
    drop(keyboard);
    assert!(prompt.confirm("iPhone", "536 990").is_err());
}

#[test]
fn lines_typed_while_nothing_is_asked_are_dropped() {
    let (mut keyboard, screen, prompt) = start_with_link();
    // Somebody presses Return while the phone is awaited; the copy proves that all of it was read.
    keyboard.write_all(b"\n\ny\nc\n").unwrap();
    screen.wait_for(&osc52(LINK));
    let asked = std::thread::spawn(move || prompt.ask("Go on? "));
    screen.wait_for("Go on? ");
    keyboard.write_all(b"  Later \n").unwrap();
    assert_eq!(asked.join().unwrap(), Ok("later".to_owned()));
}

#[test]
fn c_is_an_ordinary_answer_when_no_link_is_offered() {
    let (mut keyboard, screen, prompt) = start_with_link();
    prompt.offer_link(None);
    let asked = std::thread::spawn(move || prompt.ask("Which one? "));
    screen.wait_for("Which one? ");
    keyboard.write_all(b"c\n").unwrap();
    assert_eq!(asked.join().unwrap(), Ok("c".to_owned()));
    assert!(!screen.text().contains(&osc52(LINK)));
}

#[test]
fn the_link_is_gone_once_the_codes_were_compared() {
    // It holds the pairing secret, and later questions take a `c` like any other line.
    let (mut keyboard, screen, prompt) = start_with_link();
    let asked = std::thread::spawn(move || {
        let same = prompt.confirm("iPhone", "536 990");
        (same, prompt.ask("Next? "))
    });
    screen.wait_for("[y/N] ");
    keyboard.write_all(b"y\n").unwrap();
    screen.wait_for("Next? ");
    keyboard.write_all(b"c\n").unwrap();
    // The terminal ends here, so a line that was not taken as the answer fails the test.
    drop(keyboard);
    assert_eq!(asked.join().unwrap(), (Ok(true), Ok("c".to_owned())));
    assert!(!screen.text().contains(&osc52(LINK)));
}

#[test]
fn each_question_gets_its_own_answer() {
    let (mut keyboard, screen, prompt) = start();
    let asked = std::thread::spawn(move || (prompt.ask("First? "), prompt.ask("Second? ")));
    screen.wait_for("First? ");
    keyboard.write_all(b"one\n").unwrap();
    screen.wait_for("Second? ");
    keyboard.write_all(b"\n").unwrap();
    assert_eq!(
        asked.join().unwrap(),
        (Ok("one".to_owned()), Ok(String::new()))
    );
}

#[test]
fn only_y_and_yes_mean_yes() {
    for yes in ["y", "yes"] {
        assert!(is_yes(yes), "{yes}");
    }
    for no in ["", "n", "no", "yep", "s", "ye", "yes please"] {
        assert!(!is_yes(no), "{no}");
    }
}
