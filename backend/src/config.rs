//! Runtime configuration, read once from the environment at start-up.

use std::{env, str::FromStr, time::Duration};

/// Everything the API needs to know about its surroundings.
#[derive(Debug, Clone)]
pub struct Config {
    /// Supavisor transaction pooler (port 6543), as the least-privileged `fin_app` role.
    pub database_url: String,

    /// Upper bound of pooled database connections held by this process.
    pub db_max_connections: u32,

    /// Connections kept open while idle, so a burst does not wait for TLS handshakes.
    pub db_min_connections: u32,

    /// Send each operation with the simple query protocol (one network round
    /// trip) instead of as a prepared statement (two). See [`crate::db`].
    pub db_single_round_trip: bool,

    /// Base URL of the Supabase project, without a trailing slash.
    pub supabase_url: String,

    /// Publishable API key, sent to Supabase Auth with every call.
    pub supabase_publishable_key: String,

    /// Address the HTTP server listens on (loopback: nginx sits in front).
    pub bind_addr: String,

    /// Whether session cookies carry `Secure`. Off only for plain-http local development.
    pub cookie_secure: bool,

    /// Shared secret the database webhook presents to invalidate the cache.
    pub cache_hook_secret: Option<String>,

    /// How often new omnichannel orders are pulled into the ledger. Zero disables it.
    pub sync_interval: Duration,

    /// How long cached master data may be served without a database round trip.
    pub cache_ttl: Duration,

    /// Secret API key of the Supabase project. Only used to make one-time password
    /// links for invitations; without it, inviting by email is switched off.
    pub supabase_secret_key: Option<String>,

    /// Outgoing mail for invitations; `None` switches inviting by email off.
    pub smtp: Option<Smtp>,

    /// Public address of the web app, without a trailing slash: links in e-mails point here.
    pub public_url: String,
}

/// An SMTP account that sends the app's e-mail.
#[derive(Clone)]
pub struct Smtp {
    /// Server name, e.g. `smtp.gmail.com`.
    pub host: String,

    /// 465 for TLS from the first byte, anything else (587) for STARTTLS.
    pub port: u16,

    /// Login name.
    pub user: String,

    /// Login password (an app password for Google Workspace).
    pub pass: String,

    /// Sender, e.g. `Treelogy Finance <kemas@treelogy.com>`.
    pub from: String,
}

impl std::fmt::Debug for Smtp {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Smtp")
            .field("host", &self.host)
            .field("port", &self.port)
            .field("user", &self.user)
            .field("from", &self.from)
            .finish_non_exhaustive()
    }
}

/// A missing or malformed environment variable.
#[derive(Debug, thiserror::Error)]
#[error("incomplete configuration: {0}")]
pub struct ConfigError(String);

/// Reads an environment variable that must be present and non-empty.
///
/// # Arguments
///
/// * `key` - Name of the environment variable.
///
/// # Returns
///
/// The trimmed value.
///
/// # Errors
///
/// Returns [`ConfigError`] when the variable is unset or blank.
fn required(key: &str) -> Result<String, ConfigError> {
    optional(key).ok_or_else(|| ConfigError(format!("{key} is not set (see backend/.env.example)")))
}

/// Reads an environment variable that may be absent.
///
/// # Arguments
///
/// * `key` - Name of the environment variable.
///
/// # Returns
///
/// The trimmed value, or `None` when unset or blank.
fn optional(key: &str) -> Option<String> {
    env::var(key)
        .ok()
        .map(|v| v.trim().to_owned())
        .filter(|v| !v.is_empty())
}

/// Reads a numeric environment variable, falling back to a default.
///
/// # Arguments
///
/// * `key` - Name of the environment variable.
/// * `default` - Value used when the variable is unset.
///
/// # Returns
///
/// The parsed number, or `default`.
///
/// # Errors
///
/// Returns [`ConfigError`] when the variable is set but is not a number.
fn number<T: FromStr>(key: &str, default: T) -> Result<T, ConfigError> {
    match optional(key) {
        None => Ok(default),
        Some(raw) => raw.parse().map_err(|_| ConfigError(format!("{key} must be a number"))),
    }
}

impl Config {
    /// Builds the configuration from the process environment.
    ///
    /// # Returns
    ///
    /// The complete configuration.
    ///
    /// # Errors
    ///
    /// Returns [`ConfigError`] naming the first variable that is missing or malformed.
    pub fn from_env() -> Result<Self, ConfigError> {
        Ok(Self {
            database_url: required("DATABASE_URL")?,
            db_max_connections: number("DB_MAX_CONNECTIONS", 8)?,
            db_min_connections: number("DB_MIN_CONNECTIONS", 4)?,
            db_single_round_trip: optional("DB_SINGLE_ROUND_TRIP").is_some_and(|v| v == "true" || v == "1"),
            supabase_url: required("SUPABASE_URL")?.trim_end_matches('/').to_owned(),
            supabase_publishable_key: required("SUPABASE_PUBLISHABLE_KEY")?,
            bind_addr: optional("BIND_ADDR").unwrap_or_else(|| "127.0.0.1:8787".to_owned()),
            cookie_secure: optional("COOKIE_SECURE").is_none_or(|v| v != "false" && v != "0"),
            cache_hook_secret: optional("CACHE_HOOK_SECRET"),
            sync_interval: Duration::from_secs(number("SYNC_INTERVAL_SECS", 300)?),
            cache_ttl: Duration::from_secs(number("CACHE_TTL_SECS", 600)?),
            supabase_secret_key: optional("SUPABASE_SECRET_KEY"),
            smtp: match (optional("SMTP_HOST"), optional("SMTP_USER"), optional("SMTP_PASS")) {
                (Some(host), Some(user), Some(pass)) => Some(Smtp {
                    host,
                    port: number("SMTP_PORT", 465)?,
                    from: optional("SMTP_FROM").unwrap_or_else(|| format!("Treelogy Finance <{user}>")),
                    user,
                    pass,
                }),
                _ => None,
            },
            public_url: optional("PUBLIC_URL")
                .unwrap_or_else(|| "https://finance.treelogy-services.my.id".to_owned())
                .trim_end_matches('/')
                .to_owned(),
        })
    }
}
