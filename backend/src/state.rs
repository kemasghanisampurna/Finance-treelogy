//! Shared application state and the one function every data request goes through.

use std::{sync::Arc, time::Duration};

use bytes::Bytes;
use moka::future::Cache;
use serde_json::Value;
use uuid::Uuid;

use crate::{
    auth::{Auth, Session},
    cache::{DataCache, Tag},
    config::Config,
    db::Db,
    error::AppError,
    ops::{self, Op},
};

/// How long a user's profile is trusted before the database is asked again.
///
/// It bounds how long a deactivated user could still read *cached master data*;
/// everything else is checked by the database on every request regardless.
const PROFILE_TTL: Duration = Duration::from_secs(30);

/// State shared by all requests.
pub struct Inner {
    /// Start-up configuration.
    pub config: Config,

    /// Database access.
    pub db: Db,

    /// Session verification and the Supabase Auth client.
    pub auth: Auth,

    /// Cached master data.
    pub cache: DataCache,

    /// `fin_me()` per user, briefly. It is read on every page, and it is what
    /// lets cached master data be served without asking the database who is asking.
    profiles: Cache<Uuid, Bytes>,
}

/// Cheaply clonable handle to the shared state.
pub type AppState = Arc<Inner>;

impl Inner {
    /// Assembles the shared state.
    ///
    /// # Arguments
    ///
    /// * `config` - Start-up configuration.
    /// * `db` - Database access.
    /// * `auth` - Session verifier and auth client.
    ///
    /// # Returns
    ///
    /// The state, with empty caches.
    pub fn new(config: Config, db: Db, auth: Auth) -> Self {
        Self {
            cache: DataCache::new(config.cache_ttl),
            profiles: Cache::builder().max_capacity(10_000).time_to_live(PROFILE_TTL).build(),
            config,
            db,
            auth,
        }
    }

    /// The caller's profile (`fin_me()`), from memory when fresh.
    ///
    /// # Arguments
    ///
    /// * `session` - The verified caller.
    ///
    /// # Returns
    ///
    /// JSON with the caller's membership and the company basics.
    ///
    /// # Errors
    ///
    /// Returns [`AppError`] when the database cannot be reached.
    pub async fn profile(&self, session: &Session) -> Result<Bytes, AppError> {
        if let Some(hit) = self.profiles.get(&session.user_id).await {
            return Ok(hit);
        }
        let op = ops::find("me").ok_or(AppError::Internal)?;
        let fresh = self.db.call(&session.claims(), op.sql, &Value::Null).await?;
        self.profiles.insert(session.user_id, fresh.clone()).await;
        Ok(fresh)
    }

    /// Confirms the caller is an active finance member.
    ///
    /// Cached data is the same for every member, so before serving it the
    /// caller must be shown to be one. Uncached data needs no such check
    /// here: the database applies row level security to it directly.
    ///
    /// # Arguments
    ///
    /// * `session` - The verified caller.
    ///
    /// # Returns
    ///
    /// Nothing when the caller is an active member.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::Forbidden`] for non-members and deactivated members.
    async fn require_member(&self, session: &Session) -> Result<(), AppError> {
        let profile = self.profile(session).await?;
        let active = serde_json::from_slice::<Value>(&profile)
            .ok()
            .and_then(|v| v.pointer("/member/is_active").and_then(Value::as_bool))
            .unwrap_or(false);
        if active {
            Ok(())
        } else {
            Err(AppError::Forbidden(
                "Access denied: your account is not registered or has been deactivated.".to_owned(),
            ))
        }
    }

    /// Drops cached data that depends on the given tags.
    ///
    /// # Arguments
    ///
    /// * `tags` - Tags whose underlying data changed.
    pub fn invalidate(&self, tags: &[Tag]) {
        self.cache.invalidate(tags);
        // Profiles carry the role and the period lock.
        if tags.contains(&Tag::Members) || tags.contains(&Tag::Settings) {
            self.profiles.invalidate_all();
        }
    }

    /// Runs one operation for the signed-in user.
    ///
    /// # Arguments
    ///
    /// * `session` - The verified caller.
    /// * `op` - The operation to run.
    /// * `args` - Its arguments.
    ///
    /// # Returns
    ///
    /// The operation's JSON result, from the cache when the operation is cacheable and fresh.
    ///
    /// # Errors
    ///
    /// Returns [`AppError`] for permission failures, broken business rules and database outages.
    pub async fn run(&self, session: &Session, op: &Op, args: &Value) -> Result<Bytes, AppError> {
        if op.name == "me" {
            return self.profile(session).await;
        }
        if !op.cache.is_empty() {
            self.require_member(session).await?;
            // serde_json keeps object keys sorted, so equal arguments give equal text.
            let key = self.cache.key(op.name, &args.to_string(), op.cache);
            if let Some(hit) = self.cache.get(&key).await {
                return Ok(hit);
            }
            let fresh = self.db.call(&session.claims(), op.sql, args).await?;
            // Stored under the generation read *before* the query: if a write
            // landed meanwhile, this entry is already unreachable.
            self.cache.put(key, fresh.clone()).await;
            return Ok(fresh);
        }
        // The database already hides every row from non-members and refuses their
        // writes; checking here as well answers them with a clear 403 instead of
        // empty results. `password.ack` must stay open to someone mid-way through
        // their first sign-in.
        if op.name == "password.ack" {
            return Ok(self.db.call(&session.claims(), op.sql, args).await?);
        }
        if op.write {
            self.require_member(session).await?;
            let result = self.db.call(&session.claims(), op.sql, args).await?;
            self.invalidate(op.invalidates);
            return Ok(result);
        }
        // Reads: run the check alongside the query so a cold profile cache costs
        // no extra round trip; a refused caller's result is simply dropped.
        let claims = session.claims();
        let (allowed, result) = tokio::join!(self.require_member(session), self.db.call(&claims, op.sql, args));
        allowed?;
        Ok(result?)
    }
}
