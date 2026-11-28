//! Keeps the ledger in step with the omnichannel orders without anyone
//! pressing a button: every few minutes, pull whatever changed.

use std::time::Duration;

use serde_json::{Value, json};

use crate::{cache::Tag, ops, state::AppState};

/// Starts the periodic order sync in the background.
///
/// # Arguments
///
/// * `state` - Shared state; supplies the interval and the database pool.
pub fn spawn(state: AppState) {
    let every = state.config.sync_interval;
    if every.is_zero() {
        tracing::info!("scheduled order sync is off (SYNC_INTERVAL_SECS=0)");
        return;
    }
    tokio::spawn(async move {
        let mut ticker = tokio::time::interval(every);
        ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        // Let the server finish starting before the first run.
        tokio::time::sleep(Duration::from_secs(5)).await;
        loop {
            ticker.tick().await;
            run_once(&state).await;
        }
    });
}

/// Pulls every new or changed order into the ledger, a batch per statement.
///
/// Failures are logged and retried at the next tick; they never stop the server.
///
/// # Arguments
///
/// * `state` - Shared state.
async fn run_once(state: &AppState) {
    let Some(op) = ops::find("sync.run") else {
        return;
    };
    // The backend acts for itself here, not for a user.
    let claims = json!({ "role": "service_role" });
    let (mut posted, mut updated, mut reversed) = (0i64, 0i64, 0i64);

    // A batch per call keeps every statement short; stop when nothing is left.
    for _ in 0..200 {
        let raw = match state.db.call(&claims, op.sql, &json!({ "limit": 500 })).await {
            Ok(raw) => raw,
            Err(error) => {
                tracing::warn!(%error, "scheduled order sync failed");
                return;
            }
        };
        let result: Value = serde_json::from_slice(&raw).unwrap_or(Value::Null);
        let n = |key: &str| result.get(key).and_then(Value::as_i64).unwrap_or(0);
        posted += n("posted");
        updated += n("updated");
        reversed += n("reversed");
        let busy = result.get("busy").and_then(Value::as_bool).unwrap_or(false);
        let caught_up = result.get("caught_up").and_then(Value::as_bool).unwrap_or(true);
        if busy || caught_up || n("remaining") == 0 {
            break;
        }
    }

    if posted + updated + reversed > 0 {
        // New SKUs and customers may have been created along the way.
        state.invalidate(&[Tag::Products, Tag::Contacts]);
        tracing::info!(posted, updated, reversed, "order sync");
    }
}
