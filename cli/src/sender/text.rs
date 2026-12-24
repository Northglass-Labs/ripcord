//! Text helpers: names from the hub, codes, dates, card fields and the QR code.

use crate::card::CardField;
use qrcode::QrCode;
use qrcode::render::unicode::Dense1x2;
use std::process::Command;

fn is_control(c: char) -> bool {
    matches!(c, '\u{0}'..='\u{1f}' | '\u{7f}'..='\u{9f}')
}

fn is_neutralized(c: char) -> bool {
    is_control(c)
        || matches!(
            c,
            '\u{61c}' | '\u{200e}' | '\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'
        )
}

/// Makes a name from the hub or a phone safe to print: control and
/// bidirectional-formatting characters become U+FFFD, the result is trimmed and
/// cut to 64 code points, and an empty result reads `(no name)`.
pub fn display_name(raw: &str) -> String {
    let cleaned: String = raw
        .chars()
        .map(|c| if is_neutralized(c) { '\u{fffd}' } else { c })
        .collect();
    let name: String = cleaned.trim().chars().take(64).collect();
    if name.is_empty() {
        "(no name)".to_owned()
    } else {
        name
    }
}

/// The hub's rule for a sender name: 1 to 64 code points, not blank, no control characters.
pub fn valid_sender_name(name: &str) -> bool {
    (1..=64).contains(&name.chars().count())
        && !name.trim().is_empty()
        && !name.chars().any(is_control)
}

/// The short host name, cleaned, or `ripcord` when it is missing or not a valid name.
pub fn default_sender_name() -> String {
    let output = Command::new("hostname").arg("-s").output().ok();
    let raw = output
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_owned())
        .unwrap_or_default();
    if raw.is_empty() {
        return "ripcord".to_owned();
    }
    let name = display_name(&raw);
    if valid_sender_name(&name) {
        name
    } else {
        "ripcord".to_owned()
    }
}

/// Shows a six-digit code in two groups: `536990` becomes `536 990`.
pub fn format_code(code: &str) -> String {
    let mid = code.char_indices().nth(3).map_or(code.len(), |(i, _)| i);
    format!("{} {}", &code[..mid], &code[mid..])
}

/// `YYYY-MM-DD` in UTC (civil-from-days arithmetic).
pub fn utc_date(unix: u64) -> String {
    let z = (unix / 86_400) as i64 + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!("{year:04}-{month:02}-{day:02}")
}

/// Splits `key=value` at the first `=`. The key is trimmed and must not be empty.
pub fn parse_field(arg: &str) -> Result<CardField, String> {
    match arg.split_once('=') {
        Some((k, v)) if !k.trim().is_empty() => Ok(CardField {
            k: k.trim().to_owned(),
            v: v.to_owned(),
        }),
        _ => Err("fields look like key=value".to_owned()),
    }
}

/// Draws `uri` as a QR code in block characters. With `ansi` each line is
/// black on white, so it scans on a dark terminal.
pub fn qr_text(uri: &str, ansi: bool) -> String {
    let Ok(code) = QrCode::new(uri) else {
        return String::new();
    };
    let art = code
        .render::<Dense1x2>()
        .dark_color(Dense1x2::Dark)
        .light_color(Dense1x2::Light)
        .quiet_zone(true)
        .build();
    if !ansi {
        return art;
    }
    art.lines()
        .map(|line| format!("\u{1b}[30;47m{line}\u{1b}[0m\n"))
        .collect()
}
