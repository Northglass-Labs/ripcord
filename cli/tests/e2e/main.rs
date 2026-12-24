#![cfg(feature = "cli")]
//! End-to-end tests against the local hub. Run them with `scripts/cli-e2e.sh`.

mod asking;
mod device;
#[path = "../fakehub/mod.rs"]
mod fakehub;
mod harness;
mod hub_client;
mod managing;
mod pairing;
mod setup;
mod waiting;
