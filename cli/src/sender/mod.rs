//! Sender-side code for the `ripcord` command-line tool. It sits behind the
//! default `cli` feature so the protocol core builds without it.

/// The skill and the rule for the coding agents on this computer.
pub mod agents;
/// Judging answers and deciding the outcome of a request.
pub mod ask;
/// Approval and notice cards built from command-line input.
pub mod cards;
/// Grants: an approval that covers a scope for a time.
pub mod grants;
/// The hub's HTTP client and wire types.
pub mod hub;
/// One lock per key in a private directory of the state folder.
mod keylock;
/// Removing paired phones and checking the setup.
pub mod manage;
/// The pairing flow.
pub mod pair;
/// The pairing prompt: copying the link and comparing the code.
pub mod prompt;
/// What `ask --key` remembers about each keyed request.
pub mod requests;
/// Pairing, a test request and the agents' instructions in one run.
pub mod setup;
pub mod store;
pub mod text;
/// Waiting for a request to settle.
pub mod wait;
