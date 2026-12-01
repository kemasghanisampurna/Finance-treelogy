//! Treelogy Finance API.
//!
//! A thin, fast layer between the browser and the accounting rules that live
//! in `PostgreSQL`: it authenticates the caller, runs one statement per request
//! as that caller, keeps hot master data in memory, and compresses responses.

#![deny(unsafe_code)]
#![cfg_attr(all(not(debug_assertions), not(test)), deny(clippy::all))]
#![cfg_attr(all(not(debug_assertions), not(test)), deny(clippy::pedantic))]
#![cfg_attr(all(not(debug_assertions), not(test)), deny(missing_docs))]
// Module-qualified names read naturally here (`auth::Auth`, `config::Config`).
#![allow(clippy::module_name_repetitions)]
// Most functions here return a value that is obviously meant to be used.
#![allow(clippy::must_use_candidate)]
// Every item is documented, private ones included: this is the reference for whoever maintains it next.
#![cfg_attr(all(not(debug_assertions), not(test)), deny(clippy::missing_docs_in_private_items))]

mod auth;
mod cache;
mod config;
mod db;
mod error;
mod mail;
mod ops;
mod routes;
mod state;
mod sync;

use std::sync::Arc;

use tracing_subscriber::EnvFilter;

/// Starts the API server and runs until it is told to stop.
///
/// # Returns
///
/// Nothing on a clean shutdown.
///
/// # Errors
///
/// Returns the configuration, bind or serve error that prevented the server from running.
#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    dotenvy::dotenv().ok();
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info,tower_http=warn,sqlx=warn")),
        )
        .init();

    let config = config::Config::from_env()?;
    let db = db::Db::connect(&config)?;
    let auth = auth::Auth::new(&config)?;
    let bind_addr = config.bind_addr.clone();
    let state: state::AppState = Arc::new(state::Inner::new(config, db, auth));

    // Open the idle connections in the background: the server answers health checks meanwhile.
    let warm = state.clone();
    tokio::spawn(async move { warm.db.warm_up(warm.config.db_min_connections).await });

    sync::spawn(state.clone());

    let listener = tokio::net::TcpListener::bind(&bind_addr).await?;
    tracing::info!(%bind_addr, operations = ops::OPS.len(), "treelogy finance api listening");
    axum::serve(listener, routes::router(state))
        .with_graceful_shutdown(shutdown())
        .await?;
    Ok(())
}

/// Resolves when the process receives Ctrl-C or SIGTERM, so in-flight requests can finish.
async fn shutdown() {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    #[cfg(unix)]
    let terminate = async {
        if let Ok(mut signal) = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()) {
            signal.recv().await;
        }
    };
    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();
    tokio::select! {
        () = ctrl_c => {},
        () = terminate => {},
    }
    tracing::info!("shutting down");
}
