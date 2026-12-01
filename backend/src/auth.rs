//! Sessions.
//!
//! Sign-in is Supabase Auth (`GoTrue`). The browser never holds a token: the
//! access and refresh tokens live in `HttpOnly` cookies set by this API. Every
//! request's access token is verified here, locally, against the project's
//! published ES256 keys (no network call), and its `sub` becomes the identity
//! the database enforces row level security for.

use std::{
    collections::HashMap,
    sync::Arc,
    time::{Duration, Instant},
};

use axum::http::{HeaderMap, HeaderValue, header};
use jsonwebtoken::{Algorithm, DecodingKey, Validation, decode, decode_header};
use moka::future::Cache;
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::RwLock;
use uuid::Uuid;

use crate::{config::Config, error::AppError};

/// Cookie holding the short-lived access token (a JWT).
pub const ACCESS_COOKIE: &str = "fin_at";

/// Cookie holding the refresh token.
pub const REFRESH_COOKIE: &str = "fin_rt";

/// Lifetime of the refresh cookie in seconds: thirty days, a working month.
const REFRESH_MAX_AGE: i64 = 60 * 60 * 24 * 30;

/// Clock skew tolerated when checking a token's expiry, in seconds.
const EXPIRY_LEEWAY_SECS: u64 = 15;

/// Minimum time between two fetches of the signing keys.
///
/// An unknown key id triggers a re-fetch (keys rotate); this floor stops forged
/// tokens from turning the API into a load generator against the auth server.
const KEY_REFETCH_FLOOR: Duration = Duration::from_secs(60);

/// Private storage bucket holding transaction attachments.
const ATTACHMENT_BUCKET: &str = "fin-attachments";

/// A verified caller.
#[derive(Debug, Clone)]
pub struct Session {
    /// Supabase Auth user id (`sub`).
    pub user_id: Uuid,

    /// E-mail address from the token, for the audit trail.
    pub email: String,

    /// The access token itself, needed to act on the user's behalf at the auth server.
    pub access_token: String,
}

impl Session {
    /// Claims the database sees for this caller.
    ///
    /// # Returns
    ///
    /// The JSON placed in `request.jwt.claims`; `auth.uid()` reads its `sub`.
    pub fn claims(&self) -> Value {
        json!({ "sub": self.user_id, "role": "authenticated", "email": self.email })
    }
}

/// A token pair as Supabase Auth returns it.
#[derive(Debug, Clone, Deserialize)]
pub struct Tokens {
    /// Signed JWT presented on every request.
    pub access_token: String,

    /// Opaque token that buys a new pair once the access token has expired.
    pub refresh_token: String,

    /// Lifetime of the access token in seconds.
    pub expires_in: i64,
}

/// The parts of an access token's payload this API relies on.
#[derive(Debug, Deserialize)]
struct Claims {
    /// User id.
    sub: Uuid,

    /// E-mail address, absent for some identity providers.
    #[serde(default)]
    email: String,

    /// Database role the token is for; only `authenticated` is accepted.
    #[serde(default)]
    role: String,
}

/// One published signing key (RFC 7517).
#[derive(Debug, Deserialize)]
struct Jwk {
    /// Key id, matched against the token header.
    kid: String,

    /// Key type; only `EC` is used.
    kty: String,

    /// Curve; only `P-256` is used.
    #[serde(default)]
    crv: String,

    /// Public key x coordinate, base64url.
    #[serde(default)]
    x: String,

    /// Public key y coordinate, base64url.
    #[serde(default)]
    y: String,
}

/// The published key set (RFC 7517, section 5).
#[derive(Debug, Deserialize)]
struct Jwks {
    /// All currently valid signing keys.
    keys: Vec<Jwk>,
}

/// Decoded signing keys and when they were last fetched.
struct KeySet {
    /// Verification keys by key id.
    keys: HashMap<String, DecodingKey>,

    /// When the set was last downloaded; `None` before the first fetch.
    fetched_at: Option<Instant>,
}

/// Session verification and the Supabase Auth client.
pub struct Auth {
    /// HTTP client for the auth server (connection-pooled).
    http: reqwest::Client,

    /// Base URL of the auth API, `<project>/auth/v1`.
    base: String,

    /// Base URL of the storage API, `<project>/storage/v1` (attachments).
    storage_base: String,

    /// Publishable key sent as `apikey`.
    api_key: String,

    /// Expected `iss` claim.
    issuer: String,

    /// Whether cookies are marked `Secure`.
    secure_cookies: bool,

    /// Signing keys, refreshed on demand.
    keys: RwLock<KeySet>,

    /// De-duplicates concurrent refreshes of the same token (a page that fires
    /// several requests at once must not burn the refresh token several times).
    refreshes: Cache<String, Tokens>,
}

impl Auth {
    /// Creates the auth client.
    ///
    /// # Arguments
    ///
    /// * `config` - Supplies the project URL, the publishable key and the cookie policy.
    ///
    /// # Returns
    ///
    /// The client. Signing keys are fetched on first use.
    ///
    /// # Errors
    ///
    /// Returns [`reqwest::Error`] when the HTTP client cannot be built (TLS initialisation).
    pub fn new(config: &Config) -> Result<Self, reqwest::Error> {
        let base = format!("{}/auth/v1", config.supabase_url);
        Ok(Self {
            http: reqwest::Client::builder()
                .connect_timeout(Duration::from_secs(4))
                .timeout(Duration::from_secs(10))
                // Sign-ins are rare, so pooled connections sit idle for long stretches. Proxies
                // and NAT tables drop idle connections without telling anyone, and reusing one
                // of those hangs until the timeout. Keep the pool short-lived and probe it.
                .pool_idle_timeout(Duration::from_secs(30))
                .tcp_keepalive(Duration::from_secs(15))
                .build()?,
            issuer: base.clone(),
            base,
            storage_base: format!("{}/storage/v1", config.supabase_url),
            api_key: config.supabase_publishable_key.clone(),
            secure_cookies: config.cookie_secure,
            keys: RwLock::new(KeySet {
                keys: HashMap::new(),
                fetched_at: None,
            }),
            refreshes: Cache::builder()
                .max_capacity(10_000)
                .time_to_live(Duration::from_secs(8))
                .build(),
        })
    }

    /// Downloads the project's signing keys and replaces the cached set.
    ///
    /// # Returns
    ///
    /// Nothing; the key set is updated in place.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::AuthUpstream`] when the keys cannot be fetched or parsed.
    async fn load_keys(&self) -> Result<(), AppError> {
        let jwks: Jwks = self
            .http
            .get(format!("{}/.well-known/jwks.json", self.base))
            .send()
            .await
            .and_then(reqwest::Response::error_for_status)
            .map_err(|error| {
                tracing::error!(error = ?error, "cannot fetch signing keys");
                AppError::AuthUpstream
            })?
            .json()
            .await
            .map_err(|_| AppError::AuthUpstream)?;

        let keys = jwks
            .keys
            .into_iter()
            .filter(|jwk| jwk.kty == "EC" && jwk.crv == "P-256")
            .filter_map(|jwk| {
                DecodingKey::from_ec_components(&jwk.x, &jwk.y)
                    .ok()
                    .map(|key| (jwk.kid, key))
            })
            .collect();

        let mut guard = self.keys.write().await;
        guard.keys = keys;
        guard.fetched_at = Some(Instant::now());
        Ok(())
    }

    /// Finds the verification key a token was signed with.
    ///
    /// # Arguments
    ///
    /// * `kid` - Key id from the token header.
    ///
    /// # Returns
    ///
    /// The verification key.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::Unauthorized`] for an unknown key id and
    /// [`AppError::AuthUpstream`] when the keys cannot be fetched.
    async fn key_for(&self, kid: &str) -> Result<DecodingKey, AppError> {
        {
            let guard = self.keys.read().await;
            if let Some(key) = guard.keys.get(kid) {
                return Ok(key.clone());
            }
            if guard.fetched_at.is_some_and(|at| at.elapsed() < KEY_REFETCH_FLOOR) {
                return Err(AppError::Unauthorized);
            }
        }
        self.load_keys().await?;
        self.keys
            .read()
            .await
            .keys
            .get(kid)
            .cloned()
            .ok_or(AppError::Unauthorized)
    }

    /// Verifies an access token: signature, expiry, issuer, audience and role.
    ///
    /// # Arguments
    ///
    /// * `token` - The JWT from the access cookie.
    ///
    /// # Returns
    ///
    /// The caller the token identifies.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::Unauthorized`] when any check fails, and
    /// [`AppError::AuthUpstream`] when the signing keys cannot be obtained.
    pub async fn verify(&self, token: &str) -> Result<Session, AppError> {
        let header = decode_header(token).map_err(|_| AppError::Unauthorized)?;
        // Pin the algorithm: never let the token choose how it is verified.
        if header.alg != Algorithm::ES256 {
            return Err(AppError::Unauthorized);
        }
        let kid = header.kid.ok_or(AppError::Unauthorized)?;
        let key = self.key_for(&kid).await?;

        let mut validation = Validation::new(Algorithm::ES256);
        validation.set_audience(&["authenticated"]);
        validation.set_issuer(&[self.issuer.as_str()]);
        validation.leeway = EXPIRY_LEEWAY_SECS;

        let data = decode::<Claims>(token, &key, &validation).map_err(|_| AppError::Unauthorized)?;
        if data.claims.role != "authenticated" {
            return Err(AppError::Unauthorized);
        }
        Ok(Session {
            user_id: data.claims.sub,
            email: data.claims.email,
            access_token: token.to_owned(),
        })
    }

    /// Sends a token request to the auth server.
    ///
    /// # Arguments
    ///
    /// * `grant` - Grant type: `password` or `refresh_token`.
    /// * `body` - JSON body for that grant.
    ///
    /// # Returns
    ///
    /// The raw response, whatever its status.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::AuthUpstream`] when the auth server cannot be reached.
    async fn token_request(&self, grant: &str, body: Value) -> Result<reqwest::Response, AppError> {
        let send = || {
            self.http
                .post(format!("{}/token?grant_type={grant}", self.base))
                .header("apikey", &self.api_key)
                .json(&body)
                .send()
        };
        match send().await {
            Ok(response) => Ok(response),
            // A connection that could not be made, or one that died in the pool, never reached
            // the auth server, so one more attempt on a fresh connection is safe.
            Err(error) if error.is_connect() || error.is_timeout() || error.is_request() => {
                tracing::warn!(error = ?error, "auth request failed, retrying once");
                send().await.map_err(|error| {
                    tracing::error!(error = ?error, "auth server unreachable");
                    AppError::AuthUpstream
                })
            }
            Err(error) => {
                tracing::error!(error = ?error, "auth server unreachable");
                Err(AppError::AuthUpstream)
            }
        }
    }

    /// Signs a user in with e-mail and password.
    ///
    /// # Arguments
    ///
    /// * `email` - Account e-mail, already normalised.
    /// * `password` - The password as typed.
    ///
    /// # Returns
    ///
    /// A fresh token pair.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::Rule`] for wrong credentials or rate limiting (worded
    /// for the user), and [`AppError::AuthUpstream`] for anything else.
    pub async fn sign_in(&self, email: &str, password: &str) -> Result<Tokens, AppError> {
        let response = self
            .token_request("password", json!({ "email": email, "password": password }))
            .await?;
        let status = response.status();
        if status.is_success() {
            return response.json().await.map_err(|_| AppError::AuthUpstream);
        }
        Err(match status.as_u16() {
            // One message for "no such user" and "wrong password": do not reveal which.
            400 | 401 | 403 => AppError::Rule("Wrong email or password.".to_owned()),
            429 => AppError::Rule("Too many attempts. Wait a moment and try again.".to_owned()),
            _ => AppError::AuthUpstream,
        })
    }

    /// Exchanges a refresh token for a new token pair.
    ///
    /// Concurrent calls with the same token share one exchange.
    ///
    /// # Arguments
    ///
    /// * `refresh_token` - The token from the refresh cookie.
    ///
    /// # Returns
    ///
    /// A fresh token pair.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::Unauthorized`] when the token is expired or revoked,
    /// and [`AppError::AuthUpstream`] when the auth server cannot be reached.
    pub async fn refresh(&self, refresh_token: &str) -> Result<Tokens, AppError> {
        let token = refresh_token.to_owned();
        self.refreshes
            .try_get_with(token.clone(), async move {
                let response = self
                    .token_request("refresh_token", json!({ "refresh_token": token }))
                    .await?;
                if !response.status().is_success() {
                    return Err(AppError::Unauthorized);
                }
                response.json::<Tokens>().await.map_err(|_| AppError::AuthUpstream)
            })
            .await
            .map_err(|error: Arc<AppError>| match *error {
                AppError::AuthUpstream => AppError::AuthUpstream,
                _ => AppError::Unauthorized,
            })
    }

    /// Redeems a one-time recovery token for a session.
    ///
    /// The token is the `hashed_token` of a recovery link generated with the admin API
    /// (`scripts/send-password-link.mjs`). Redeeming it signs the user in; it can be
    /// used once and expires after the project's e-mail OTP lifetime (one hour).
    ///
    /// # Arguments
    ///
    /// * `token_hash` - The token from the link, already checked for shape.
    ///
    /// # Returns
    ///
    /// A fresh token pair for the account the link was made for.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::Rule`] when the link is expired, used or unknown (worded
    /// for the user), and [`AppError::AuthUpstream`] when the auth server cannot be reached.
    pub async fn redeem_recovery(&self, token_hash: &str) -> Result<Tokens, AppError> {
        let response = self
            .http
            .post(format!("{}/verify", self.base))
            .header("apikey", &self.api_key)
            .json(&json!({ "type": "recovery", "token_hash": token_hash }))
            .send()
            .await
            .map_err(|error| {
                tracing::error!(error = ?error, "auth server unreachable");
                AppError::AuthUpstream
            })?;
        let status = response.status();
        if status.is_success() {
            return response.json().await.map_err(|_| AppError::AuthUpstream);
        }
        Err(match status.as_u16() {
            400 | 401 | 403 | 404 | 410 | 422 => AppError::Rule(
                "This link has expired or has already been used. Ask an owner or admin for a new link.".to_owned(),
            ),
            429 => AppError::Rule("Too many attempts. Wait a moment and try again.".to_owned()),
            _ => AppError::AuthUpstream,
        })
    }

    /// Makes a one-time password link for an account, without sending anything.
    ///
    /// Uses the admin API (`generate_link`, type `recovery`), so it needs the project's
    /// secret key. The token is redeemed by [`Auth::redeem_recovery`] on `/atur-sandi`.
    ///
    /// # Arguments
    ///
    /// * `secret_key` - The project's secret API key.
    /// * `email` - The account's e-mail address.
    ///
    /// # Returns
    ///
    /// The hashed token to put in the link.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::Rule`] when the auth server refuses (worded for the user),
    /// and [`AppError::AuthUpstream`] when it cannot be reached or answers oddly.
    pub async fn recovery_token(&self, secret_key: &str, email: &str) -> Result<String, AppError> {
        let response = self
            .http
            .post(format!("{}/admin/generate_link", self.base))
            .header("apikey", secret_key)
            .bearer_auth(secret_key)
            .json(&json!({ "type": "recovery", "email": email }))
            .send()
            .await
            .map_err(|error| {
                tracing::error!(error = ?error, "auth server unreachable");
                AppError::AuthUpstream
            })?;
        let status = response.status();
        let body: Value = response.json().await.unwrap_or(Value::Null);
        if !status.is_success() {
            tracing::error!(status = status.as_u16(), body = %body, "generate_link refused");
            return Err(match status.as_u16() {
                429 => AppError::Rule("Too many links in a short time. Wait a minute and try again.".to_owned()),
                400 | 404 | 422 => {
                    AppError::Rule("The sign-in service could not make a link for this address.".to_owned())
                }
                _ => AppError::AuthUpstream,
            });
        }
        body.get("hashed_token")
            .or_else(|| body.pointer("/properties/hashed_token"))
            .and_then(Value::as_str)
            .map(str::to_owned)
            .ok_or(AppError::AuthUpstream)
    }

    /// Ends the session at the auth server. Best effort: the cookies are cleared regardless.
    ///
    /// # Arguments
    ///
    /// * `access_token` - The session's access token.
    pub async fn sign_out(&self, access_token: &str) {
        let result = self
            .http
            .post(format!("{}/logout?scope=local", self.base))
            .header("apikey", &self.api_key)
            .bearer_auth(access_token)
            .send()
            .await;
        if let Err(error) = result {
            tracing::warn!(%error, "sign-out did not reach the auth server");
        }
    }

    /// Sets a new password for the signed-in user.
    ///
    /// # Arguments
    ///
    /// * `access_token` - The caller's access token.
    /// * `password` - The new password, already checked against the local policy.
    ///
    /// # Returns
    ///
    /// Nothing on success.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::Rule`] when the auth server rejects the password (worded
    /// for the user), [`AppError::Unauthorized`] for an invalid session, and
    /// [`AppError::AuthUpstream`] otherwise.
    pub async fn update_password(&self, access_token: &str, password: &str) -> Result<(), AppError> {
        let response = self
            .http
            .put(format!("{}/user", self.base))
            .header("apikey", &self.api_key)
            .bearer_auth(access_token)
            .json(&json!({ "password": password }))
            .send()
            .await
            .map_err(|_| AppError::AuthUpstream)?;
        if response.status().is_success() {
            return Ok(());
        }
        let status = response.status().as_u16();
        let body: Value = response.json().await.unwrap_or(Value::Null);
        let code = body
            .get("error_code")
            .or_else(|| body.get("code"))
            .and_then(Value::as_str)
            .unwrap_or_default();
        Err(match (status, code) {
            (_, "same_password") => AppError::Rule("The new password must be different from the old one.".to_owned()),
            (_, "weak_password") => AppError::Rule(weak_password_message(&body).to_owned()),
            (401 | 403, _) => AppError::Unauthorized,
            (422, _) => {
                AppError::Rule("Password not accepted. Use at least 10 characters with letters and numbers.".to_owned())
            }
            _ => AppError::AuthUpstream,
        })
    }

    /// Builds one `Set-Cookie` header value.
    ///
    /// # Arguments
    ///
    /// * `name` - Cookie name.
    /// * `value` - Cookie value (a token: base64url characters and dots only).
    /// * `max_age` - Lifetime in seconds; zero deletes the cookie.
    ///
    /// # Returns
    ///
    /// The header value, or `None` if `value` contains a character a header cannot carry.
    fn cookie(&self, name: &str, value: &str, max_age: i64) -> Option<HeaderValue> {
        let secure = if self.secure_cookies { "; Secure" } else { "" };
        // HttpOnly keeps the token away from scripts; SameSite=Lax keeps it off cross-site requests.
        HeaderValue::from_str(&format!(
            "{name}={value}; Path=/; HttpOnly; SameSite=Lax; Max-Age={max_age}{secure}"
        ))
        .ok()
    }

    /// Stores a file in the attachments bucket, as the signed-in user (storage
    /// policies admit writers only).
    ///
    /// # Arguments
    ///
    /// * `access_token` - The caller's access token.
    /// * `path` - Object path inside the bucket.
    /// * `mime` - The file's media type.
    /// * `body` - The file's bytes.
    ///
    /// # Returns
    ///
    /// Nothing on success.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::Forbidden`] when storage refuses the caller and
    /// [`AppError::AuthUpstream`] when it cannot be reached or fails.
    pub async fn storage_upload(
        &self,
        access_token: &str,
        path: &str,
        mime: &str,
        body: bytes::Bytes,
    ) -> Result<(), AppError> {
        let response = self
            .http
            .post(format!("{}/object/{ATTACHMENT_BUCKET}/{path}", self.storage_base))
            .header("apikey", &self.api_key)
            .header("content-type", mime)
            .header("x-upsert", "false")
            .bearer_auth(access_token)
            .timeout(Duration::from_secs(60))
            .body(body)
            .send()
            .await
            .map_err(|_| AppError::AuthUpstream)?;
        match response.status().as_u16() {
            200..=299 => Ok(()),
            401 | 403 => Err(AppError::Forbidden("You may not add attachments.".to_owned())),
            413 => Err(AppError::Rule("The file is larger than 20 MB.".to_owned())),
            415 => Err(AppError::Rule(
                "Files can be Excel, Word, PDF, JPG, PNG, CSV or ZIP.".to_owned(),
            )),
            status => {
                tracing::warn!(status, "attachment upload failed");
                Err(AppError::AuthUpstream)
            }
        }
    }

    /// Fetches a stored attachment, as the signed-in user.
    ///
    /// # Arguments
    ///
    /// * `access_token` - The caller's access token.
    /// * `path` - Object path inside the bucket.
    ///
    /// # Returns
    ///
    /// The storage response, whose body is the file.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::Forbidden`] when storage refuses the caller and
    /// [`AppError::AuthUpstream`] otherwise.
    pub async fn storage_download(&self, access_token: &str, path: &str) -> Result<reqwest::Response, AppError> {
        let response = self
            .http
            .get(format!(
                "{}/object/authenticated/{ATTACHMENT_BUCKET}/{path}",
                self.storage_base
            ))
            .header("apikey", &self.api_key)
            .bearer_auth(access_token)
            .timeout(Duration::from_secs(60))
            .send()
            .await
            .map_err(|_| AppError::AuthUpstream)?;
        match response.status().as_u16() {
            200..=299 => Ok(response),
            400 | 401 | 403 | 404 => Err(AppError::Forbidden("The file cannot be opened.".to_owned())),
            _ => Err(AppError::AuthUpstream),
        }
    }

    /// Deletes a stored attachment. Best effort: the record is already gone.
    ///
    /// # Arguments
    ///
    /// * `access_token` - The caller's access token.
    /// * `path` - Object path inside the bucket.
    pub async fn storage_delete(&self, access_token: &str, path: &str) {
        let result = self
            .http
            .delete(format!("{}/object/{ATTACHMENT_BUCKET}/{path}", self.storage_base))
            .header("apikey", &self.api_key)
            .bearer_auth(access_token)
            .send()
            .await;
        if let Err(error) = result {
            tracing::warn!(%error, "attachment file was not deleted");
        }
    }

    /// Writes the session cookies for a token pair onto a response.
    ///
    /// # Arguments
    ///
    /// * `headers` - Response headers to append to.
    /// * `tokens` - The token pair to store.
    pub fn set_session_cookies(&self, headers: &mut HeaderMap, tokens: &Tokens) {
        let pairs = [
            (ACCESS_COOKIE, tokens.access_token.as_str(), tokens.expires_in.max(60)),
            (REFRESH_COOKIE, tokens.refresh_token.as_str(), REFRESH_MAX_AGE),
        ];
        for (name, value, max_age) in pairs {
            if let Some(cookie) = self.cookie(name, value, max_age) {
                headers.append(header::SET_COOKIE, cookie);
            }
        }
    }

    /// Deletes the session cookies.
    ///
    /// # Arguments
    ///
    /// * `headers` - Response headers to append to.
    pub fn clear_session_cookies(&self, headers: &mut HeaderMap) {
        for name in [ACCESS_COOKIE, REFRESH_COOKIE] {
            if let Some(cookie) = self.cookie(name, "", 0) {
                headers.append(header::SET_COOKIE, cookie);
            }
        }
    }
}

/// Words the auth server's `weak_password` refusal for the user.
///
/// The server lists why in `weak_password.reasons`: `pwned` (found in a breach list by
/// leaked-password protection), `length` or `characters`.
///
/// # Arguments
///
/// * `body` - The refusal's JSON body.
///
/// # Returns
///
/// The message to show.
fn weak_password_message(body: &Value) -> &'static str {
    let reasons = body
        .pointer("/weak_password/reasons")
        .and_then(Value::as_array)
        .map(|reasons| reasons.iter().filter_map(Value::as_str).collect::<Vec<_>>())
        .unwrap_or_default();
    if reasons.contains(&"pwned") {
        "This password has appeared in a data breach, so it cannot be used. Choose a password you have never used anywhere else."
    } else {
        "Password is too weak. Use a longer, less common one."
    }
}

/// Reads one cookie from a request's `Cookie` header(s).
///
/// # Arguments
///
/// * `headers` - Request headers.
/// * `name` - Cookie name.
///
/// # Returns
///
/// The cookie's value, or `None` when it is absent or empty.
pub fn read_cookie<'a>(headers: &'a HeaderMap, name: &str) -> Option<&'a str> {
    headers
        .get_all(header::COOKIE)
        .iter()
        .filter_map(|value| value.to_str().ok())
        .flat_map(|value| value.split(';'))
        .filter_map(|pair| pair.trim().split_once('='))
        .find(|(key, value)| *key == name && !value.is_empty())
        .map(|(_, value)| value)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Builds an [`Auth`] that never talks to the network, for the pure helpers.
    fn auth(secure: bool) -> Auth {
        Auth {
            http: reqwest::Client::new(),
            base: "https://example.test/auth/v1".to_owned(),
            storage_base: "https://example.test/storage/v1".to_owned(),
            api_key: "key".to_owned(),
            issuer: "https://example.test/auth/v1".to_owned(),
            secure_cookies: secure,
            keys: RwLock::new(KeySet {
                keys: HashMap::new(),
                fetched_at: Some(Instant::now()),
            }),
            refreshes: Cache::builder().max_capacity(8).build(),
        }
    }

    /// The session cookie is found among unrelated cookies.
    #[test]
    fn reads_a_cookie_among_others() {
        let mut headers = HeaderMap::new();
        headers.insert(
            header::COOKIE,
            HeaderValue::from_static("theme=dark; fin_at=abc.def.ghi; other=1"),
        );
        assert_eq!(read_cookie(&headers, ACCESS_COOKIE), Some("abc.def.ghi"));
        assert_eq!(read_cookie(&headers, REFRESH_COOKIE), None);
    }

    /// A cleared cookie (empty value) must not be mistaken for a token.
    #[test]
    fn an_empty_cookie_counts_as_absent() {
        let mut headers = HeaderMap::new();
        headers.insert(header::COOKIE, HeaderValue::from_static("fin_at=; fin_rt=xyz"));
        assert_eq!(read_cookie(&headers, ACCESS_COOKIE), None);
        assert_eq!(read_cookie(&headers, REFRESH_COOKIE), Some("xyz"));
    }

    /// Session cookies are never readable by scripts and never sent cross-site.
    #[test]
    fn session_cookies_are_httponly_lax_and_secure() {
        let tokens = Tokens {
            access_token: "a.b.c".to_owned(),
            refresh_token: "r".to_owned(),
            expires_in: 3600,
        };
        let mut headers = HeaderMap::new();
        auth(true).set_session_cookies(&mut headers, &tokens);
        let cookies: Vec<_> = headers
            .get_all(header::SET_COOKIE)
            .iter()
            .filter_map(|v| v.to_str().ok())
            .collect();
        assert_eq!(cookies.len(), 2);
        for cookie in &cookies {
            assert!(cookie.contains("HttpOnly") && cookie.contains("SameSite=Lax") && cookie.contains("Secure"));
        }
        assert!(cookies[0].starts_with("fin_at=a.b.c;") && cookies[0].contains("Max-Age=3600"));
    }

    /// Clearing writes both cookies with a zero lifetime.
    #[test]
    fn clearing_expires_both_cookies() {
        let mut headers = HeaderMap::new();
        auth(false).clear_session_cookies(&mut headers);
        let cookies: Vec<_> = headers
            .get_all(header::SET_COOKIE)
            .iter()
            .filter_map(|v| v.to_str().ok())
            .collect();
        assert_eq!(cookies.len(), 2);
        assert!(cookies.iter().all(|c| c.contains("Max-Age=0") && !c.contains("Secure")));
    }

    /// Tokens that are not ES256, or not JWTs at all, are refused before any key lookup.
    #[tokio::test]
    async fn rejects_tokens_that_are_not_es256() {
        let auth = auth(true);
        // {"alg":"HS256","typ":"JWT"} . {} . signature
        let hs256 = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.e30.c2ln";
        assert!(matches!(auth.verify(hs256).await, Err(AppError::Unauthorized)));
        assert!(matches!(auth.verify("not-a-token").await, Err(AppError::Unauthorized)));
        // {"alg":"none"}: the classic downgrade.
        assert!(matches!(
            auth.verify("eyJhbGciOiJub25lIn0.e30.").await,
            Err(AppError::Unauthorized)
        ));
    }

    /// A breached password is named as such; anything else falls back to "too weak".
    #[test]
    fn weak_password_reasons_are_worded() {
        let pwned = json!({ "error_code": "weak_password", "weak_password": { "reasons": ["pwned"] } });
        assert!(weak_password_message(&pwned).contains("data breach"));
        let short = json!({ "error_code": "weak_password", "weak_password": { "reasons": ["length"] } });
        assert!(weak_password_message(&short).contains("too weak"));
        assert!(weak_password_message(&Value::Null).contains("too weak"));
    }

    /// An unknown key id right after a key fetch is rejected without another fetch.
    #[tokio::test]
    async fn an_unknown_key_id_is_unauthorized_without_refetching() {
        let auth = auth(true);
        // {"alg":"ES256","kid":"nope"}
        let token = "eyJhbGciOiJFUzI1NiIsImtpZCI6Im5vcGUifQ.e30.c2ln";
        assert!(matches!(auth.verify(token).await, Err(AppError::Unauthorized)));
    }
}
