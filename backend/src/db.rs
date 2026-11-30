//! `PostgreSQL` access through the Supabase transaction pooler.
//!
//! Every operation is exactly one statement, `select public.fin__api(claims, sql, args)`:
//! the database adopts the verified session, drops to the `authenticated` role
//! and runs the operation, all in one implicit transaction. No `BEGIN`, no
//! `SET ROLE`, no `COMMIT` travel separately.
//!
//! The database is in another region than this service, so what a request costs
//! is the number of network round trips. Two ways to send that one statement:
//!
//! * **Prepared** (default). Bound parameters over the extended protocol. With
//!   the statement cache off, which a transaction-mode pooler requires, the
//!   driver prepares and then executes: two round trips.
//! * **Single round trip** (`DB_SINGLE_ROUND_TRIP=true`). The simple query
//!   protocol: one round trip. The three values are embedded as dollar-quoted
//!   literals whose tag is random per call and checked not to occur in the
//!   value, so no value can end its own literal; see [`quote`].
//!
//! Either way the result comes back as JSON *text* and is handed to the client
//! as-is, so a large report is never parsed and re-serialised here.

use std::{str::FromStr, time::Duration};

use bytes::Bytes;
use serde_json::Value;
use sqlx::{
    AssertSqlSafe, Connection, PgPool, Row,
    postgres::{PgConnectOptions, PgPoolOptions},
    types::Json,
};
use uuid::Uuid;

use crate::config::Config;

/// A pooled connection idle for longer than this is checked before it is used again.
///
/// Checking costs a round trip to the database region, so it is only paid when a
/// connection has sat long enough that a proxy or NAT table may have dropped it.
const STALE_AFTER: Duration = Duration::from_secs(60);

/// The one statement this service ever sends for an operation.
const CALL_SQL: &str = "select public.fin__api($1, $2, $3)::text";

/// Database handle: the pool plus how statements are sent.
pub struct Db {
    /// Connection pool to the transaction pooler.
    pool: PgPool,

    /// Use the simple query protocol (one round trip) instead of prepared statements.
    single_round_trip: bool,
}

/// Wraps a value in a dollar-quoted `PostgreSQL` string literal.
///
/// Inside `$tag$ … $tag$` nothing is special except the closing tag itself, so
/// a literal is safe exactly when its tag does not occur in the value. The tag
/// is 122 random bits; it is still checked, and redrawn in the (practically
/// impossible) case of a collision.
///
/// # Arguments
///
/// * `value` - Arbitrary text.
///
/// # Returns
///
/// The literal, or `None` if `value` contains a NUL byte (which `PostgreSQL` text cannot hold).
fn quote(value: &str) -> Option<String> {
    if value.contains('\0') {
        return None;
    }
    loop {
        let tag = format!("$q{}$", Uuid::new_v4().simple());
        if !value.contains(&tag) {
            return Some(format!("{tag}{value}{tag}"));
        }
    }
}

impl Db {
    /// Creates the connection pool. No connection is opened until first use.
    ///
    /// # Arguments
    ///
    /// * `config` - Supplies the pooler URL, the pool size and the protocol choice.
    ///
    /// # Returns
    ///
    /// A lazily connecting handle tuned for a transaction-mode pooler.
    ///
    /// # Errors
    ///
    /// Returns [`sqlx::Error`] when `DATABASE_URL` cannot be parsed.
    pub fn connect(config: &Config) -> Result<Self, sqlx::Error> {
        let options = PgConnectOptions::from_str(&config.database_url)?
            // Mandatory behind a transaction-mode pooler: a named prepared statement
            // would live on a server connection the next query may not get.
            .statement_cache_capacity(0)
            .application_name("treelogy-finance-api");

        let pool = PgPoolOptions::new()
            .max_connections(config.db_max_connections)
            // Kept warm so a page that fires several reads at once does not pay
            // for TLS handshakes to another region.
            .min_connections(config.db_min_connections.min(config.db_max_connections))
            .acquire_timeout(Duration::from_secs(8))
            .idle_timeout(Some(Duration::from_secs(1800)))
            .max_lifetime(Some(Duration::from_secs(3600)))
            // The default pings on every checkout: one extra round trip (hundreds of
            // milliseconds to another region) on every request. Ping only connections
            // that have been idle long enough to have gone stale.
            .test_before_acquire(false)
            .before_acquire(|conn, meta| {
                Box::pin(async move {
                    if meta.idle_for < STALE_AFTER {
                        return Ok(true);
                    }
                    // A failed ping discards the connection; the pool hands out another.
                    Ok(conn.ping().await.is_ok())
                })
            })
            // Lazy: the API starts (and reports unhealthy) even if the database is briefly away.
            .connect_lazy_with(options);

        Ok(Self {
            pool,
            single_round_trip: config.db_single_round_trip,
        })
    }

    /// Runs one operation as the given identity and returns its JSON result verbatim.
    ///
    /// # Arguments
    ///
    /// * `claims` - Identity the database enforces access for (`auth.uid()` reads `sub`).
    /// * `sql` - The operation: one statement returning a single `jsonb` value.
    /// * `args` - The operation's arguments, passed as its only parameter.
    ///
    /// # Returns
    ///
    /// The JSON text of the result (`null` when the statement returned no value).
    ///
    /// # Errors
    ///
    /// Returns [`sqlx::Error`] for connection failures and for errors raised by the
    /// database, including its business rules and permission checks.
    pub async fn call(&self, claims: &Value, sql: &str, args: &Value) -> Result<Bytes, sqlx::Error> {
        let text: Option<String> = if self.single_round_trip {
            let literals = (quote(&claims.to_string()), quote(sql), quote(&args.to_string()));
            let (Some(claims), Some(sql), Some(args)) = literals else {
                return Err(sqlx::Error::Protocol("argument contains a NUL byte".to_owned()));
            };
            let statement = format!("select public.fin__api({claims}::jsonb, {sql}::text, {args}::jsonb)::text");
            // Audited: the only dynamic parts are the three dollar-quoted literals built
            // by `quote`, which cannot be terminated by their own content; each is cast
            // to its type server-side. The statement text around them is constant.
            sqlx::raw_sql(AssertSqlSafe(statement))
                .fetch_one(&self.pool)
                .await?
                .try_get(0)?
        } else {
            sqlx::query_scalar(CALL_SQL)
                .persistent(false)
                .bind(Json(claims))
                .bind(sql)
                .bind(Json(args))
                .fetch_one(&self.pool)
                .await?
        };
        Ok(text.map_or_else(|| Bytes::from_static(b"null"), Bytes::from))
    }

    /// Opens the pool's idle connections ahead of the first request.
    ///
    /// A new connection costs a TLS handshake and a SCRAM exchange with another
    /// region: several round trips. Paying for them at start-up, concurrently,
    /// keeps that cost off the first page a person opens.
    ///
    /// # Arguments
    ///
    /// * `connections` - How many connections to open.
    pub async fn warm_up(&self, connections: u32) {
        let mut tasks = tokio::task::JoinSet::new();
        for _ in 0..connections {
            let pool = self.pool.clone();
            tasks.spawn(async move { pool.acquire().await.map(drop) });
        }
        let mut opened = 0u32;
        while let Some(result) = tasks.join_next().await {
            if matches!(result, Ok(Ok(()))) {
                opened += 1;
            }
        }
        if opened < connections {
            tracing::warn!(
                opened,
                wanted = connections,
                "database warm-up incomplete; will retry on demand"
            );
        } else {
            tracing::info!(opened, "database connections ready");
        }
    }

    /// Checks that the database answers.
    ///
    /// # Returns
    ///
    /// Nothing on success.
    ///
    /// # Errors
    ///
    /// Returns [`sqlx::Error`] when no connection can be obtained or the query fails.
    pub async fn ping(&self) -> Result<(), sqlx::Error> {
        sqlx::raw_sql("select 1").fetch_one(&self.pool).await.map(|_| ())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Splits a dollar-quoted literal back into (tag, body), as the server would read it.
    fn unquote(literal: &str) -> (&str, &str) {
        let tag_end = literal[1..].find('$').map_or(0, |i| i + 2);
        let (tag, rest) = literal.split_at(tag_end);
        (tag, rest.strip_suffix(tag).unwrap_or(rest))
    }

    /// Whatever the value contains, the literal carries it back unchanged.
    #[test]
    fn a_literal_round_trips_hostile_text() {
        for value in [
            "plain",
            "it's got 'quotes' and \\backslashes\\",
            "$$ nested $q$ dollar $tags$ ",
            "'; drop table fin_journal_lines; --",
            "$q00000000000000000000000000000000$",
            "{\"memo\":\"Biaya $1.000 — ''diskon''\"}",
            "",
        ] {
            let literal = quote(value).unwrap_or_default();
            let (tag, body) = unquote(&literal);
            assert_eq!(body, value);
            assert!(tag.starts_with("$q") && tag.ends_with('$') && tag.len() == 35);
            // The closing tag appears exactly once: at the very end.
            assert_eq!(literal.matches(tag).count(), 2);
            assert!(!value.contains(tag));
        }
    }

    /// Two calls never share a tag, so a value captured from one call cannot close another's literal.
    #[test]
    fn every_literal_gets_its_own_tag() {
        let first = quote("x").unwrap_or_default();
        let second = quote("x").unwrap_or_default();
        assert_ne!(unquote(&first).0, unquote(&second).0);
    }

    /// A NUL byte cannot be represented in a text literal and is refused, not truncated.
    #[test]
    fn a_nul_byte_is_refused() {
        assert!(quote("abc\0def").is_none());
    }
}
