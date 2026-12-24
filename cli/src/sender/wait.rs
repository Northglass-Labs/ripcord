//! Waiting for a request to settle: over a hibernating WebSocket first, by
//! long polling when that cannot be used (SPEC §8.5).

use crate::encoding::is_valid_id;
use crate::sender::hub::{HubClient, LONG_POLL_TIMEOUT, Settlement, parse_settlement};
use std::fmt;
use std::io::{Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::sync::{Arc, OnceLock};
use std::thread;
use std::time::{Duration, Instant};
use tungstenite::client::IntoClientRequest;
use tungstenite::{HandshakeError, Message, WebSocket};

/// How often the text `ping` goes out to keep an idle connection open.
pub const PING_INTERVAL: Duration = Duration::from_secs(30);
/// The limit on the TCP connect, the TLS and WebSocket handshake.
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
/// How long one read waits, so the deadline and the ping timer are checked.
const READ_SLICE: Duration = Duration::from_secs(1);

/// The least time between the starts of two polls after a `pending` answer.
const POLL_FLOOR: Duration = Duration::from_secs(1);
/// What a poll may run past the wait's deadline, so an answer sent at the
/// last moment is still read.
const POLL_GRACE: Duration = Duration::from_secs(1);
/// The pause after each failed attempt; the last step repeats.
const BACKOFF_SECS: [u64; 5] = [1, 2, 4, 8, 10];

/// How a wait ended.
#[derive(Debug, Clone, PartialEq)]
pub enum WaitEnd {
    /// The hub reported how the request ended; never `Pending`.
    Settled(Settlement),
    /// The deadline passed first.
    Deadline,
}

fn sleep_until(moment: Instant, deadline: Instant) {
    let target = moment.min(deadline);
    let now = Instant::now();
    if target > now {
        thread::sleep(target - now);
    }
}

/// Long polls H12 until the request settles or `deadline` passes. Each poll
/// gets at most the time left plus a second, so a hub holding the poll can't
/// keep the wait past its deadline. A hub that answers `pending` at once is not
/// asked again within a second of the last poll; errors are retried after 1, 2,
/// 4, 8, then 10 seconds, never past the deadline; a revoked credential or a
/// missing request ends the wait as gone.
pub fn wait_long_poll(
    hub: &HubClient,
    inbox_id: &str,
    sender_token: &str,
    request_id: &str,
    deadline: Instant,
) -> WaitEnd {
    let mut failures = 0usize;
    while Instant::now() < deadline {
        let started = Instant::now();
        let limit = LONG_POLL_TIMEOUT.min(deadline - started + POLL_GRACE);
        match hub.wait_poll(inbox_id, sender_token, request_id, limit) {
            Ok(Settlement::Pending) => {
                failures = 0;
                sleep_until(started + POLL_FLOOR, deadline);
            }
            Ok(settled) => return WaitEnd::Settled(settled),
            Err(e) if e.is_gone() => return WaitEnd::Settled(Settlement::Gone),
            Err(_) => {
                let step = BACKOFF_SECS[failures.min(BACKOFF_SECS.len() - 1)];
                failures += 1;
                sleep_until(Instant::now() + Duration::from_secs(step), deadline);
            }
        }
    }
    WaitEnd::Deadline
}

/// Why the WebSocket could not be used.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WsError {
    /// The hub answered the handshake with this status instead of 101.
    Refused {
        /// The HTTP status.
        status: u16,
    },
    /// Anything else: connect, TLS, handshake, framing or a bad message.
    Failed(String),
}

impl fmt::Display for WsError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            WsError::Refused { status } => write!(f, "the hub refused the WebSocket ({status})"),
            WsError::Failed(why) => write!(f, "the WebSocket failed: {why}"),
        }
    }
}

impl std::error::Error for WsError {}

fn failed(why: impl fmt::Display) -> WsError {
    WsError::Failed(why.to_string())
}

fn tls_config() -> Arc<rustls::ClientConfig> {
    static CONFIG: OnceLock<Result<Arc<rustls::ClientConfig>, String>> = OnceLock::new();
    CONFIG
        .get_or_init(|| {
            // Deprecated since rustls 0.23.48, because ring has no key exchange that withstands a quantum computer. TLS is
            // not what keeps a request secret from the network: the card is encrypted for the phone (SPEC 3.4).
            #[allow(deprecated)]
            let provider = Arc::new(rustls::crypto::ring::default_provider());
            let builder = rustls::ClientConfig::builder_with_provider(provider)
                .with_safe_default_protocol_versions()
                .map_err(|e| e.to_string())?;
            Ok(Arc::new(
                builder
                    .with_root_certificates(rustls::RootCertStore {
                        roots: webpki_roots::TLS_SERVER_ROOTS.to_vec(),
                    })
                    .with_no_client_auth(),
            ))
        })
        .clone()
        .unwrap_or_else(|why| panic!("the TLS configuration is invalid: {why}"))
}

/// The WebSocket URL for H12: the hub URL's scheme becomes `ws` or `wss`.
fn websocket_url(hub: &HubClient, inbox_id: &str, request_id: &str) -> Result<String, WsError> {
    if !is_valid_id(inbox_id) || !is_valid_id(request_id) {
        return Err(failed("an ID is not valid"));
    }
    let base = hub.url();
    let rest = if let Some(rest) = base.strip_prefix("https://") {
        format!("wss://{rest}")
    } else if let Some(rest) = base.strip_prefix("http://") {
        format!("ws://{rest}")
    } else {
        return Err(failed("the hub URL is not http or https"));
    };
    Ok(format!(
        "{rest}/v1/inboxes/{inbox_id}/requests/{request_id}/wait"
    ))
}

fn connect_tcp(host: &str, port: u16) -> Result<TcpStream, WsError> {
    let addrs = (host, port).to_socket_addrs().map_err(failed)?;
    let mut last = failed("no address");
    for addr in addrs {
        match TcpStream::connect_timeout(&addr, HANDSHAKE_TIMEOUT) {
            Ok(tcp) => return Ok(tcp),
            Err(e) => last = failed(e),
        }
    }
    Err(last)
}

trait Stream: Read + Write {
    fn tcp(&self) -> &TcpStream;
}

impl Stream for TcpStream {
    fn tcp(&self) -> &TcpStream {
        self
    }
}

impl Stream for rustls::StreamOwned<rustls::ClientConnection, TcpStream> {
    fn tcp(&self) -> &TcpStream {
        &self.sock
    }
}

fn handshake<S: Stream>(
    request: tungstenite::handshake::client::Request,
    stream: S,
) -> Result<WebSocket<S>, WsError> {
    match tungstenite::client::client(request, stream) {
        Ok((ws, _)) => Ok(ws),
        Err(HandshakeError::Failure(tungstenite::Error::Http(response))) => Err(WsError::Refused {
            status: response.status().as_u16(),
        }),
        Err(HandshakeError::Failure(e)) => Err(failed(e)),
        Err(HandshakeError::Interrupted(_)) => Err(failed("the handshake did not finish")),
    }
}

/// The frame loop, the same over a plain or a TLS stream.
fn frames<S: Stream>(
    mut ws: WebSocket<S>,
    deadline: Instant,
    ping_every: Duration,
) -> Result<WaitEnd, WsError> {
    let tcp_timeouts = |ws: &WebSocket<S>, t: Duration| {
        let tcp = ws.get_ref().tcp();
        tcp.set_read_timeout(Some(t)).map_err(failed)?;
        tcp.set_write_timeout(Some(HANDSHAKE_TIMEOUT))
            .map_err(failed)
    };
    tcp_timeouts(&ws, READ_SLICE)?;
    let mut last_ping = Instant::now();
    loop {
        if Instant::now() >= deadline {
            let _ = ws.close(None);
            return Ok(WaitEnd::Deadline);
        }
        if last_ping.elapsed() >= ping_every {
            ws.send(Message::text("ping")).map_err(failed)?;
            last_ping = Instant::now();
        }
        match ws.read() {
            Ok(Message::Text(text)) => {
                let text = text.as_str();
                if text == "pong" {
                    continue;
                }
                match parse_settlement(text).map_err(failed)? {
                    Settlement::Pending => {}
                    settled => {
                        let _ = ws.close(None);
                        return Ok(WaitEnd::Settled(settled));
                    }
                }
            }
            Ok(Message::Close(_)) => return Err(failed("the hub closed the connection")),
            Ok(_) => {}
            Err(tungstenite::Error::Io(e))
                if matches!(
                    e.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) => {}
            Err(e) => return Err(failed(e)),
        }
    }
}

/// Waits for H12 over a WebSocket until the request settles or `deadline`
/// passes, sending the text `ping` every `ping_every`. The hub sends one
/// `Settlement` text message and closes; `pending` is ignored.
pub fn wait_websocket(
    hub: &HubClient,
    inbox_id: &str,
    sender_token: &str,
    request_id: &str,
    deadline: Instant,
    ping_every: Duration,
) -> Result<WaitEnd, WsError> {
    let url = websocket_url(hub, inbox_id, request_id)?;
    let mut request = url.as_str().into_client_request().map_err(failed)?;
    let auth = format!("Bearer {sender_token}")
        .parse()
        .map_err(|_| failed("the token is not a header value"))?;
    request.headers_mut().insert("Authorization", auth);
    let uri = request.uri().clone();
    let secure = uri.scheme_str() == Some("wss");
    let host = uri.host().ok_or_else(|| failed("no host"))?.to_owned();
    let port = uri.port_u16().unwrap_or(if secure { 443 } else { 80 });
    let tcp = connect_tcp(&host, port)?;
    tcp.set_read_timeout(Some(HANDSHAKE_TIMEOUT))
        .map_err(failed)?;
    tcp.set_write_timeout(Some(HANDSHAKE_TIMEOUT))
        .map_err(failed)?;
    if secure {
        let name = rustls::pki_types::ServerName::try_from(host).map_err(failed)?;
        let conn = rustls::ClientConnection::new(tls_config(), name).map_err(failed)?;
        let stream = rustls::StreamOwned::new(conn, tcp);
        frames(handshake(request, stream)?, deadline, ping_every)
    } else {
        frames(handshake(request, tcp)?, deadline, ping_every)
    }
}

/// Waits for the request to settle: over a WebSocket when the hub allows it,
/// otherwise by long polling, with the same deadline. A WebSocket refused as
/// unauthorized or not found means the request or credential is gone.
pub fn wait_for_settlement(
    hub: &HubClient,
    inbox_id: &str,
    sender_token: &str,
    request_id: &str,
    deadline: Instant,
) -> WaitEnd {
    match wait_websocket(
        hub,
        inbox_id,
        sender_token,
        request_id,
        deadline,
        PING_INTERVAL,
    ) {
        Ok(end) => end,
        Err(WsError::Refused { status: 401 | 404 }) => WaitEnd::Settled(Settlement::Gone),
        Err(_) => wait_long_poll(hub, inbox_id, sender_token, request_id, deadline),
    }
}
