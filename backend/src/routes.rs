//! HTTP surface.
//!
//! ```text
//! GET|POST /api/q/{op}      read operation (arguments from the query string or a JSON body)
//! POST     /api/x/{op}      write operation
//! POST     /api/batch       several reads in one request, run concurrently
//! POST     /api/auth/login | logout | password | recover        GET /api/auth/session
//! POST     /api/hooks/cache database webhook -> cache invalidation
//! GET      /healthz | /readyz
//! ```

use std::{collections::HashMap, time::Duration};

use axum::{
    Extension, Json, Router,
    body::Body,
    extract::{DefaultBodyLimit, Path, Query, Request, State},
    http::{HeaderMap, HeaderValue, Method, StatusCode, header},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{get, post},
};
use bytes::Bytes;
use serde::Deserialize;
use serde_json::{Map, Value, json};
use tower_http::{compression::CompressionLayer, timeout::TimeoutLayer, trace::TraceLayer};

use crate::{
    auth::{ACCESS_COOKIE, REFRESH_COOKIE, Session, Tokens, read_cookie},
    cache::Tag,
    error::AppError,
    mail, ops,
    state::AppState,
};

/// Largest request body accepted, in bytes (2 MiB): a journal with hundreds of lines fits easily.
const MAX_BODY_BYTES: usize = 2 * 1024 * 1024;

/// Largest attachment accepted, in bytes (10 MiB, as Jurnal).
const MAX_FILE_BYTES: usize = 20 * 1024 * 1024;

/// A stored attachment is kept zstd-compressed only when that saves at least this share.
const MIN_PACK_SAVING: f64 = 0.05;

/// Formats whose bytes are already compressed; zstd would only spend time on them.
fn already_compressed(mime: &str) -> bool {
    mime.starts_with("image/")
        || mime == "application/zip"
        || mime == "application/x-zip-compressed"
        || mime.contains("openxmlformats")
}

/// Compresses an attachment for storage with zstd, the strongest level the size
/// allows in a second or two; `None` when it would not save [`MIN_PACK_SAVING`].
fn pack(body: &[u8]) -> Option<Vec<u8>> {
    let level = if body.len() <= 4 * 1024 * 1024 { 19 } else { 12 };
    let packed = zstd::bulk::compress(body, level).ok()?;
    #[allow(clippy::cast_precision_loss)]
    let worth = (packed.len() as f64) <= (body.len() as f64) * (1.0 - MIN_PACK_SAVING);
    worth.then_some(packed)
}

/// Restores a stored attachment packed by [`pack`].
fn unpack(stored: &[u8]) -> Result<Vec<u8>, AppError> {
    zstd::stream::decode_all(stored).map_err(|_| AppError::Internal)
}

/// Longest a request may take before it is answered with a gateway timeout.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(30);

/// Most reads accepted in one batch request.
const MAX_BATCH_CALLS: usize = 24;

/// Header a state-changing request must carry (see [`csrf_layer`]).
const CSRF_HEADER: &str = "x-requested-with";

/// Value [`CSRF_HEADER`] must have.
const CSRF_VALUE: &str = "fin";

/// The session a request arrived with, if any. Set by [`session_layer`].
#[derive(Clone)]
struct Caller(Option<Session>);

impl Caller {
    /// The signed-in caller.
    ///
    /// # Returns
    ///
    /// The verified session.
    ///
    /// # Errors
    ///
    /// Returns [`AppError::Unauthorized`] when the request carried no valid session.
    fn require(&self) -> Result<&Session, AppError> {
        self.0.as_ref().ok_or(AppError::Unauthorized)
    }
}

/// Builds the application router with all middleware.
///
/// # Arguments
///
/// * `state` - Shared application state.
///
/// # Returns
///
/// The router, ready to serve.
pub fn router(state: AppState) -> Router {
    let api = Router::new()
        .route("/api/q/{op}", get(read_get).post(read_post))
        .route("/api/x/{op}", post(write_post))
        .route("/api/batch", post(batch))
        .route("/api/auth/login", post(login))
        .route("/api/auth/logout", post(logout))
        .route("/api/auth/password", post(change_password))
        .route("/api/auth/recover", post(recover))
        .route("/api/auth/session", get(session_info))
        .route(
            "/api/files",
            post(upload_file).layer(DefaultBodyLimit::max(MAX_FILE_BYTES + 64 * 1024)),
        )
        .route("/api/files/{id}", get(download_file).delete(delete_file))
        .layer(middleware::from_fn_with_state(state.clone(), session_layer))
        .layer(middleware::from_fn(csrf_layer));

    Router::new()
        .merge(api)
        .route("/api/hooks/cache", post(cache_hook))
        .route("/healthz", get(|| async { "ok" }))
        .route("/readyz", get(ready))
        .fallback(|| async { AppError::UnknownOperation("this address".to_owned()) })
        .layer(DefaultBodyLimit::max(MAX_BODY_BYTES))
        .layer(TimeoutLayer::with_status_code(
            StatusCode::GATEWAY_TIMEOUT,
            REQUEST_TIMEOUT,
        ))
        // Brotli and Zstandard first, gzip for anything older. JSON reports shrink about tenfold.
        .layer(CompressionLayer::new().br(true).zstd(true).gzip(true))
        .layer(TraceLayer::new_for_http())
        .with_state(state)
}

/// Rejects state-changing requests that could have come from another site.
///
/// Such requests must carry a header a cross-site form cannot set. Together
/// with `SameSite=Lax` cookies this closes CSRF without any server-side state.
///
/// # Arguments
///
/// * `request` - The incoming request.
/// * `next` - The rest of the stack.
///
/// # Returns
///
/// The downstream response, or 403 when the header is missing.
async fn csrf_layer(request: Request, next: Next) -> Response {
    let safe = request.method() == Method::GET || request.method() == Method::HEAD;
    let marked = request.headers().get(CSRF_HEADER).is_some_and(|v| v == CSRF_VALUE);
    if !safe && !marked {
        return AppError::Forbidden("Request refused (request origin check).".to_owned()).into_response();
    }
    next.run(request).await
}

/// Resolves the caller from the session cookies.
///
/// An expired access token is renewed with the refresh token, and the renewed
/// cookies are written back on the response. Cookies that no longer identify
/// anyone are cleared.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `request` - The incoming request.
/// * `next` - The rest of the stack.
///
/// # Returns
///
/// The downstream response, possibly with refreshed or cleared session cookies.
async fn session_layer(State(state): State<AppState>, mut request: Request, next: Next) -> Response {
    let access = read_cookie(request.headers(), ACCESS_COOKIE).map(str::to_owned);
    let refresh = read_cookie(request.headers(), REFRESH_COOKIE).map(str::to_owned);
    let had_cookies = access.is_some() || refresh.is_some();

    let mut session = None;
    let mut renewed: Option<Tokens> = None;
    if let Some(token) = &access {
        session = state.auth.verify(token).await.ok();
    }
    if session.is_none()
        && let Some(token) = &refresh
        && let Ok(tokens) = state.auth.refresh(token).await
    {
        session = state.auth.verify(&tokens.access_token).await.ok();
        if session.is_some() {
            renewed = Some(tokens);
        }
    }

    let signed_in = session.is_some();
    request.extensions_mut().insert(Caller(session));
    let mut response = next.run(request).await;

    // Login and logout manage the cookies themselves.
    if !response.headers().contains_key(header::SET_COOKIE) {
        if let Some(tokens) = renewed {
            state.auth.set_session_cookies(response.headers_mut(), &tokens);
        } else if had_cookies && !signed_in {
            state.auth.clear_session_cookies(response.headers_mut());
        }
    }
    response
}

/// Wraps JSON text in a response that no shared cache may store.
///
/// # Arguments
///
/// * `body` - JSON text, passed through untouched.
///
/// # Returns
///
/// A `200 OK` JSON response marked `private, no-store`.
fn json_response(body: Bytes) -> Response {
    let mut response = Response::new(Body::from(body));
    response
        .headers_mut()
        .insert(header::CONTENT_TYPE, HeaderValue::from_static("application/json"));
    response
        .headers_mut()
        .insert(header::CACHE_CONTROL, HeaderValue::from_static("private, no-store"));
    response
}

/// Finds an operation and checks it is being called through the right door.
///
/// # Arguments
///
/// * `name` - Operation name from the path.
/// * `write` - Whether the request came in on the write route.
///
/// # Returns
///
/// The operation.
///
/// # Errors
///
/// Returns [`AppError::UnknownOperation`] for an unknown name and
/// [`AppError::BadRequest`] when a read is sent to the write route or vice versa.
fn find_op(name: &str, write: bool) -> Result<&'static ops::Op, AppError> {
    let op = ops::find(name).ok_or_else(|| AppError::UnknownOperation(name.to_owned()))?;
    if op.write == write {
        return Ok(op);
    }
    Err(AppError::BadRequest(if op.write {
        format!("Operation \"{name}\" changes data and must be sent to /api/x/{name}.")
    } else {
        format!("Operation \"{name}\" only reads data and must be sent to /api/q/{name}.")
    }))
}

/// `GET /api/q/{op}`: a read whose arguments are the query string.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `caller` - Session resolved by [`session_layer`].
/// * `name` - Operation name.
/// * `query` - Query-string arguments, all strings.
///
/// # Returns
///
/// The operation's JSON result.
///
/// # Errors
///
/// Returns [`AppError`] when not signed in, for an unknown operation, or when the operation fails.
async fn read_get(
    State(state): State<AppState>,
    Extension(caller): Extension<Caller>,
    Path(name): Path<String>,
    Query(query): Query<HashMap<String, String>>,
) -> Result<Response, AppError> {
    let op = find_op(&name, false)?;
    let args = Value::Object(
        query
            .into_iter()
            .map(|(k, v)| (k, Value::String(v)))
            .collect::<Map<_, _>>(),
    );
    Ok(json_response(state.run(caller.require()?, op, &args).await?))
}

/// `POST /api/q/{op}`: a read whose arguments are a JSON body (for long filters).
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `caller` - Session resolved by [`session_layer`].
/// * `name` - Operation name.
/// * `args` - JSON arguments.
///
/// # Returns
///
/// The operation's JSON result.
///
/// # Errors
///
/// Returns [`AppError`] when not signed in, for an unknown operation, or when the operation fails.
async fn read_post(
    State(state): State<AppState>,
    Extension(caller): Extension<Caller>,
    Path(name): Path<String>,
    Json(args): Json<Value>,
) -> Result<Response, AppError> {
    let op = find_op(&name, false)?;
    Ok(json_response(state.run(caller.require()?, op, &args).await?))
}

/// `POST /api/x/{op}`: an operation that changes data.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `caller` - Session resolved by [`session_layer`].
/// * `name` - Operation name.
/// * `args` - JSON arguments.
///
/// # Returns
///
/// The operation's JSON result (usually the id of what was saved).
///
/// # Errors
///
/// Returns [`AppError`] when not signed in, for an unknown operation, or when the
/// database refuses the change (role, closed period, accounting rule).
async fn write_post(
    State(state): State<AppState>,
    Extension(caller): Extension<Caller>,
    Path(name): Path<String>,
    Json(args): Json<Value>,
) -> Result<Response, AppError> {
    let op = find_op(&name, true)?;
    let session = caller.require()?;
    if op.name == "user.invite" {
        return invite(&state, session, op, &args).await;
    }
    Ok(json_response(state.run(session, op, &args).await?))
}

/// `POST /api/x/user.invite`: adds a member with no password and e-mails them a
/// one-time link to choose their own; for an existing member, sends the link again.
///
/// The database decides who may invite whom (owner/admin rules) and creates the
/// account; then the link is made at the auth server and e-mailed. If sending fails
/// after the account was made, inviting the same address again simply resends.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `session` - The inviting owner or admin.
/// * `op` - The `user.invite` operation.
/// * `args` - `{email, full_name, role}`.
///
/// # Returns
///
/// `{"ok":true,"email":…,"resent":…}` once the e-mail is on its way.
///
/// # Errors
///
/// Returns [`AppError::Rule`] when inviting by email is not set up on the server or a
/// rule refuses, and [`AppError`] for permission, auth-server and mail failures.
async fn invite(state: &AppState, session: &Session, op: &ops::Op, args: &Value) -> Result<Response, AppError> {
    let (Some(secret), Some(smtp)) = (state.config.supabase_secret_key.as_deref(), state.config.smtp.as_ref()) else {
        return Err(AppError::Rule(
            "Inviting by email is not set up on the server (SUPABASE_SECRET_KEY and SMTP settings).".to_owned(),
        ));
    };
    let created: Value =
        serde_json::from_slice(&state.run(session, op, args).await?).map_err(|_| AppError::Internal)?;
    let email = created.get("email").and_then(Value::as_str).ok_or(AppError::Internal)?;
    let name = created.get("full_name").and_then(Value::as_str).unwrap_or_default();
    let resent = created.get("resent").and_then(Value::as_bool).unwrap_or(false);

    let profile: Value = serde_json::from_slice(&state.profile(session).await?).unwrap_or(Value::Null);
    let inviter = ["/member/full_name", "/member/email"]
        .iter()
        .filter_map(|p| profile.pointer(p).and_then(Value::as_str))
        .find(|s| !s.trim().is_empty())
        .unwrap_or("An owner")
        .to_owned();

    let sent = async {
        let token = state.auth.recovery_token(secret, email).await?;
        let link = format!("{}/atur-sandi?token={token}", state.config.public_url);
        mail::send_invitation(
            smtp,
            &mail::Invitation {
                to: email,
                name,
                link: &link,
                invited_by: &inviter,
                resent,
            },
        )
        .await
    }
    .await;
    if let Err(error) = sent {
        if resent {
            return Err(error);
        }
        let reason = match error {
            AppError::Rule(message) => message,
            _ => "The sign-in service did not answer.".to_owned(),
        };
        return Err(AppError::Rule(format!(
            "{email} was added, but the email did not go out: {reason} Use \"Send link\" on their row to try again."
        )));
    }
    tracing::info!(to = email, resent, "invitation sent");
    Ok(json_response(Bytes::from(
        json!({ "ok": true, "email": email, "resent": resent }).to_string(),
    )))
}

/// One read inside a batch request.
#[derive(Deserialize)]
struct BatchCall {
    /// Operation name.
    op: String,

    /// Its arguments.
    #[serde(default)]
    args: Value,
}

/// `POST /api/batch`: several reads in one request.
///
/// A page usually needs several reads. Sending them together and running them
/// concurrently costs one HTTP round trip and, in wall-clock terms, one
/// database round trip: the slowest of them, not their sum.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `caller` - Session resolved by [`session_layer`].
/// * `calls` - Reads to run, keyed by the name each result is returned under.
///
/// # Returns
///
/// A JSON object with one result per key.
///
/// # Errors
///
/// Returns [`AppError`] when not signed in, when the batch is too large or contains
/// a write, or when any of the reads fails.
async fn batch(
    State(state): State<AppState>,
    Extension(caller): Extension<Caller>,
    Json(calls): Json<HashMap<String, BatchCall>>,
) -> Result<Response, AppError> {
    let session = caller.require()?;
    if calls.len() > MAX_BATCH_CALLS {
        return Err(AppError::BadRequest("Too many operations in one request.".to_owned()));
    }
    let mut tasks = tokio::task::JoinSet::new();
    for (key, call) in calls {
        let op = find_op(&call.op, false)?;
        let (state, session) = (state.clone(), session.clone());
        tasks.spawn(async move { (key, state.run(&session, op, &call.args).await) });
    }

    // Results are already JSON text: splice them into one object without re-parsing.
    let mut body = Vec::with_capacity(4096);
    body.push(b'{');
    while let Some(joined) = tasks.join_next().await {
        let (key, result) = joined.map_err(|_| AppError::Internal)?;
        let value = result?;
        if body.len() > 1 {
            body.push(b',');
        }
        body.extend_from_slice(serde_json::to_string(&key).map_err(|_| AppError::Internal)?.as_bytes());
        body.push(b':');
        body.extend_from_slice(&value);
    }
    body.push(b'}');
    Ok(json_response(Bytes::from(body)))
}

/// Body of a sign-in request.
#[derive(Deserialize)]
struct LoginBody {
    /// Account e-mail.
    email: String,

    /// Password as typed.
    password: String,
}

/// `POST /api/auth/login`: signs in and sets the session cookies.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `body` - E-mail and password.
///
/// # Returns
///
/// The caller's profile, with the session cookies set.
///
/// # Errors
///
/// Returns [`AppError`] for missing fields, wrong credentials or an unreachable auth server.
async fn login(State(state): State<AppState>, Json(body): Json<LoginBody>) -> Result<Response, AppError> {
    let email = body.email.trim().to_lowercase();
    if email.is_empty() || body.password.is_empty() {
        return Err(AppError::BadRequest("Enter your email and password.".to_owned()));
    }
    let tokens = state.auth.sign_in(&email, &body.password).await?;
    let session = state.auth.verify(&tokens.access_token).await?;
    let mut response = json_response(state.profile(&session).await?);
    state.auth.set_session_cookies(response.headers_mut(), &tokens);
    Ok(response)
}

/// `POST /api/auth/logout`: ends the session and clears the cookies.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `caller` - Session resolved by [`session_layer`], if any.
///
/// # Returns
///
/// `{"ok":true}` with both session cookies expired.
async fn logout(State(state): State<AppState>, Extension(caller): Extension<Caller>) -> Response {
    if let Some(session) = &caller.0 {
        state.auth.sign_out(&session.access_token).await;
    }
    let mut response = json_response(Bytes::from_static(b"{\"ok\":true}"));
    state.auth.clear_session_cookies(response.headers_mut());
    response
}

/// Body of a password change.
#[derive(Deserialize)]
struct PasswordBody {
    /// The new password.
    password: String,

    /// The new password again, to catch typing mistakes.
    confirm: String,
}

/// `POST /api/auth/password`: sets the caller's own password.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `caller` - Session resolved by [`session_layer`].
/// * `body` - The new password and its confirmation.
///
/// # Returns
///
/// `{"ok":true}` once the password is changed and the "must change" flag is cleared.
///
/// # Errors
///
/// Returns [`AppError`] when not signed in, when the password is too weak or the
/// confirmation differs, or when the auth server rejects it.
async fn change_password(
    State(state): State<AppState>,
    Extension(caller): Extension<Caller>,
    Json(body): Json<PasswordBody>,
) -> Result<Response, AppError> {
    let session = caller.require()?;
    check_new_password(&body.password, &body.confirm)?;
    set_password(&state, session, &body.password).await?;
    Ok(json_response(Bytes::from_static(b"{\"ok\":true}")))
}

/// The local password policy, shared by every way of choosing a password.
///
/// # Arguments
///
/// * `password` - The new password.
/// * `confirm` - The same password typed again.
///
/// # Returns
///
/// Nothing when the password is acceptable.
///
/// # Errors
///
/// Returns [`AppError::Rule`] naming the first rule the password breaks.
fn check_new_password(password: &str, confirm: &str) -> Result<(), AppError> {
    if password.chars().count() < 10 {
        return Err(AppError::Rule("Password must be at least 10 characters.".to_owned()));
    }
    let has_letter = password.chars().any(|c| c.is_ascii_alphabetic());
    let has_digit = password.chars().any(|c| c.is_ascii_digit());
    if !has_letter || !has_digit {
        return Err(AppError::Rule(
            "Password must contain both letters and numbers.".to_owned(),
        ));
    }
    if password != confirm {
        return Err(AppError::Rule("The password confirmation does not match.".to_owned()));
    }
    Ok(())
}

/// Sets a session's password at the auth server and clears the "must change" flag.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `session` - The account whose password changes.
/// * `password` - The new password, already checked by [`check_new_password`].
///
/// # Returns
///
/// Nothing on success.
///
/// # Errors
///
/// Returns [`AppError`] when the auth server rejects the password or the flag cannot be cleared.
async fn set_password(state: &AppState, session: &Session, password: &str) -> Result<(), AppError> {
    state.auth.update_password(&session.access_token, password).await?;
    let ack = ops::find("password.ack").ok_or(AppError::Internal)?;
    state.run(session, ack, &Value::Null).await?;
    Ok(())
}

/// Body of a password set through an e-mailed link.
#[derive(Deserialize)]
struct RecoverBody {
    /// The one-time token from the link (`?token=`).
    token: String,

    /// The new password.
    password: String,

    /// The new password again, to catch typing mistakes.
    confirm: String,
}

/// Whether a string has the shape of a recovery token: URL-safe characters, sane length.
///
/// # Arguments
///
/// * `token` - The token from the request.
///
/// # Returns
///
/// `true` when it is worth sending to the auth server at all.
fn looks_like_token(token: &str) -> bool {
    (16..=256).contains(&token.len())
        && token
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

/// `POST /api/auth/recover`: sets a password from an e-mailed one-time link and signs in.
///
/// The local policy is checked before the token is redeemed, because redeeming uses the
/// link up: a typo in the confirmation must not cost the user their link. The auth server
/// has checks of its own that can only run after redeeming (leaked-password protection),
/// so a refusal there still leaves the browser signed in by the link; the next attempt
/// from that browser finds the link used and carries on with that session instead. To
/// the user it is simply "choose another password".
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `caller` - Session resolved by [`session_layer`], if any.
/// * `body` - The token, the new password and its confirmation.
///
/// # Returns
///
/// The caller's profile, with the session cookies set when the link was redeemed now.
///
/// # Errors
///
/// Returns [`AppError`] for a malformed, expired or used link with no session to fall back
/// on, a password that breaks the policy or that the auth server refuses, or an
/// unreachable auth server. A refusal after redeeming still sets the session cookies.
async fn recover(
    State(state): State<AppState>,
    Extension(caller): Extension<Caller>,
    Json(body): Json<RecoverBody>,
) -> Result<Response, AppError> {
    let token = body.token.trim();
    if !looks_like_token(token) && caller.0.is_none() {
        return Err(AppError::Rule(
            "The link is incomplete. Open the link from the email again, or ask for a new link.".to_owned(),
        ));
    }
    check_new_password(&body.password, &body.confirm)?;

    let redeemed = if looks_like_token(token) {
        state.auth.redeem_recovery(token).await
    } else {
        Err(AppError::Rule(String::new()))
    };
    let (session, fresh) = match (redeemed, caller.0) {
        (Ok(tokens), _) => (state.auth.verify(&tokens.access_token).await?, Some(tokens)),
        // Used or expired, but this browser is already signed in (by this link, a moment ago).
        (Err(AppError::Rule(_)), Some(session)) => (session, None),
        (Err(error), _) => return Err(error),
    };

    let outcome = set_password(&state, &session, &body.password).await;
    let mut response = match outcome {
        Ok(()) => json_response(state.profile(&session).await?),
        Err(error) => error.into_response(),
    };
    if let Some(tokens) = fresh {
        state.auth.set_session_cookies(response.headers_mut(), &tokens);
    }
    Ok(response)
}

/// `GET /api/auth/session`: who is signed in.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `caller` - Session resolved by [`session_layer`].
///
/// # Returns
///
/// The caller's profile.
///
/// # Errors
///
/// Returns [`AppError::Unauthorized`] when no valid session came with the request.
async fn session_info(
    State(state): State<AppState>,
    Extension(caller): Extension<Caller>,
) -> Result<Response, AppError> {
    Ok(json_response(state.profile(caller.require()?).await?))
}

/// Compares two byte strings without revealing where they first differ.
///
/// # Arguments
///
/// * `given` - Value presented by the caller.
/// * `expected` - The secret.
///
/// # Returns
///
/// `true` when both are identical.
fn constant_time_eq(given: &[u8], expected: &[u8]) -> bool {
    given.len() == expected.len() && given.iter().zip(expected).fold(0u8, |acc, (a, b)| acc | (a ^ b)) == 0
}

/// `POST /api/hooks/cache`: the database reports that master data changed.
///
/// Called by a database webhook when data changes outside this API (the SQL
/// editor, another instance, a migration). Accepts `{"table": "fin_accounts"}`
/// or Supabase's webhook payload, which carries the same field. Anything
/// unrecognised clears everything.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `headers` - Request headers; `x-hook-secret` must match the configured secret.
/// * `body` - Webhook payload.
///
/// # Returns
///
/// `{"ok":true}`; 401 for a wrong secret; 404 when no secret is configured.
async fn cache_hook(State(state): State<AppState>, headers: HeaderMap, body: Bytes) -> Response {
    let Some(expected) = &state.config.cache_hook_secret else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let given = headers
        .get("x-hook-secret")
        .map(HeaderValue::as_bytes)
        .unwrap_or_default();
    if !constant_time_eq(given, expected.as_bytes()) {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    let payload: Value = serde_json::from_slice(&body).unwrap_or(Value::Null);
    let tags = payload
        .get("table")
        .and_then(Value::as_str)
        .map_or(&[][..], Tag::for_table);
    if tags.is_empty() {
        state.invalidate(&Tag::ALL);
    } else {
        state.invalidate(tags);
    }
    Json(json!({ "ok": true, "entries": state.cache.entry_count() })).into_response()
}

/// `GET /readyz`: whether the database answers (for the load balancer and monitoring).
///
/// # Arguments
///
/// * `state` - Shared application state.
///
/// # Returns
///
/// `200 ready`, or `503` when the database cannot be reached.
async fn ready(State(state): State<AppState>) -> Response {
    match state.db.ping().await {
        Ok(()) => "ready".into_response(),
        Err(_) => (StatusCode::SERVICE_UNAVAILABLE, "database unreachable").into_response(),
    }
}

/// A file name made safe for a storage path: letters, digits, dot, dash, underscore.
///
/// # Arguments
///
/// * `name` - The name the browser sent.
///
/// # Returns
///
/// At most 100 safe characters, never empty.
fn safe_file_name(name: &str) -> String {
    let safe: String = name
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_') {
                c
            } else {
                '_'
            }
        })
        .take(100)
        .collect();
    if safe.trim_matches(['.', '_']).is_empty() {
        "file".to_owned()
    } else {
        safe
    }
}

/// `POST /api/files?owner_type=document&owner_id=<uuid>&name=<file name>`: attaches a
/// file (the raw request body) to a transaction.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `caller` - Session resolved by [`session_layer`].
/// * `query` - Owner and file name.
/// * `headers` - The file's media type in `Content-Type`.
/// * `body` - The file.
///
/// # Returns
///
/// The new attachment's id.
///
/// # Errors
///
/// Returns [`AppError`] when not signed in, for a missing owner or name, an empty or
/// oversized file, a storage refusal, or a database rule (five files at most).
async fn upload_file(
    State(state): State<AppState>,
    Extension(caller): Extension<Caller>,
    Query(query): Query<HashMap<String, String>>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Response, AppError> {
    let session = caller.require()?;
    let owner_type = query.get("owner_type").map(String::as_str).unwrap_or_default();
    let owner_id = query
        .get("owner_id")
        .and_then(|v| uuid::Uuid::parse_str(v).ok())
        .ok_or_else(|| AppError::BadRequest("Which transaction is the file for?".to_owned()))?;
    let name = query
        .get("name")
        .map(|n| n.trim())
        .filter(|n| !n.is_empty())
        .unwrap_or("file");
    if body.is_empty() {
        return Err(AppError::Rule("The file is empty.".to_owned()));
    }
    if body.len() > MAX_FILE_BYTES {
        return Err(AppError::Rule("The file is larger than 20 MB.".to_owned()));
    }
    let mime = headers
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("application/octet-stream")
        .to_owned();
    let path = format!(
        "{owner_type}/{owner_id}/{}-{}",
        uuid::Uuid::new_v4(),
        safe_file_name(name)
    );
    let size = body.len();
    // Stored zstd-compressed when that pays; served decompressed (see download_file).
    let packed = if already_compressed(&mime) {
        None
    } else {
        let raw = body.clone();
        tokio::task::spawn_blocking(move || pack(&raw))
            .await
            .map_err(|_| AppError::Internal)?
    };
    let (stored, encoding, stored_mime) = match packed {
        Some(bytes) => (Bytes::from(bytes), "zstd", "application/zstd"),
        None => (body, "", mime.as_str()),
    };
    let stored_bytes = stored.len();
    state
        .auth
        .storage_upload(&session.access_token, &path, stored_mime, stored)
        .await?;
    let original_name = query
        .get("original_name")
        .map(|n| n.trim())
        .filter(|n| !n.is_empty())
        .unwrap_or(name);
    let original_bytes = query
        .get("original_bytes")
        .and_then(|n| n.parse::<u64>().ok())
        .filter(|n| *n > 0)
        .unwrap_or(size as u64);
    let op = find_op("attachment.add", true)?;
    let args = json!({
        "owner_type": owner_type, "owner_id": owner_id, "path": path,
        "file_name": name, "mime_type": mime, "size_bytes": size,
        "encoding": encoding, "stored_bytes": stored_bytes,
        "original_name": original_name, "original_bytes": original_bytes,
    });
    match state.run(session, op, &args).await {
        Ok(result) => Ok(json_response(result)),
        Err(error) => {
            // The record was refused (five already, or not a writer): drop the file too.
            state.auth.storage_delete(&session.access_token, &path).await;
            Err(error)
        }
    }
}

/// `GET /api/files/{id}`: the attachment itself, shown in the browser when it can be.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `caller` - Session resolved by [`session_layer`].
/// * `id` - Attachment id.
///
/// # Returns
///
/// The file.
///
/// # Errors
///
/// Returns [`AppError`] when not signed in, for an unknown attachment, or when storage fails.
async fn download_file(
    State(state): State<AppState>,
    Extension(caller): Extension<Caller>,
    Path(id): Path<uuid::Uuid>,
) -> Result<Response, AppError> {
    let session = caller.require()?;
    let found = state
        .run(session, find_op("attachment.get", false)?, &json!({ "id": id }))
        .await?;
    let info: Value = serde_json::from_slice(&found).map_err(|_| AppError::Internal)?;
    let path = info
        .get("path")
        .and_then(Value::as_str)
        .ok_or_else(|| AppError::BadRequest("Attachment not found.".to_owned()))?;
    let name = info.get("file_name").and_then(Value::as_str).unwrap_or("file");
    let mime = info
        .get("mime_type")
        .and_then(Value::as_str)
        .unwrap_or("application/octet-stream");
    let file = state.auth.storage_download(&session.access_token, path).await?;
    let mut bytes = file.bytes().await.map_err(|_| AppError::AuthUpstream)?;
    if info.get("encoding").and_then(Value::as_str) == Some("zstd") {
        bytes = tokio::task::spawn_blocking(move || unpack(&bytes))
            .await
            .map_err(|_| AppError::Internal)??
            .into();
    }
    let mut response = Response::new(Body::from(bytes));
    let headers = response.headers_mut();
    headers.insert(
        header::CONTENT_TYPE,
        HeaderValue::from_str(mime).unwrap_or(HeaderValue::from_static("application/octet-stream")),
    );
    headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("private, no-store"));
    let disposition = format!("inline; filename=\"{}\"", safe_file_name(name));
    if let Ok(value) = HeaderValue::from_str(&disposition) {
        headers.insert(header::CONTENT_DISPOSITION, value);
    }
    Ok(response)
}

/// `DELETE /api/files/{id}`: removes an attachment and its file.
///
/// # Arguments
///
/// * `state` - Shared application state.
/// * `caller` - Session resolved by [`session_layer`].
/// * `id` - Attachment id.
///
/// # Returns
///
/// `{"ok": true}`.
///
/// # Errors
///
/// Returns [`AppError`] when not signed in, not a writer, or the attachment is unknown.
async fn delete_file(
    State(state): State<AppState>,
    Extension(caller): Extension<Caller>,
    Path(id): Path<uuid::Uuid>,
) -> Result<Response, AppError> {
    let session = caller.require()?;
    let removed = state
        .run(session, find_op("attachment.remove", true)?, &json!({ "id": id }))
        .await?;
    let path: Value = serde_json::from_slice(&removed).map_err(|_| AppError::Internal)?;
    if let Some(path) = path.as_str() {
        state.auth.storage_delete(&session.access_token, path).await;
    }
    Ok(json_response(Bytes::from_static(b"{\"ok\":true}")))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Stored attachments come back byte for byte; incompressible ones are left alone.
    #[test]
    fn attachments_pack_losslessly() {
        let csv = "date,account,amount\n2026-11-30,62.01.25,414000\n".repeat(2_000);
        let packed = pack(csv.as_bytes()).expect("text compresses");
        assert!(packed.len() < csv.len() / 10);
        assert_eq!(unpack(&packed).expect("unpacks"), csv.as_bytes());
        let mut x = 0x9E37_79B9_7F4A_7C15_u64;
        let noise: Vec<u8> = (0..65_536)
            .map(|_| {
                x ^= x << 13;
                x ^= x >> 7;
                x ^= x << 17;
                x.to_le_bytes()[3]
            })
            .collect();
        assert!(pack(&noise).is_none());
        assert!(already_compressed("image/webp") && !already_compressed("application/pdf"));
    }

    /// The hook secret comparison accepts only an exact match.
    #[test]
    fn hook_secret_must_match_exactly() {
        assert!(constant_time_eq(b"s3cret", b"s3cret"));
        assert!(!constant_time_eq(b"s3cre", b"s3cret"));
        assert!(!constant_time_eq(b"s3creT", b"s3cret"));
        assert!(!constant_time_eq(b"", b"s3cret"));
    }

    /// A write cannot be smuggled through the read route (which GET can reach), and vice versa.
    #[test]
    fn operations_are_bound_to_their_route() {
        assert!(find_op("dashboard", false).is_ok());
        assert!(matches!(find_op("dashboard", true), Err(AppError::BadRequest(_))));
        assert!(find_op("document.save", true).is_ok());
        assert!(matches!(find_op("document.save", false), Err(AppError::BadRequest(_))));
        assert!(matches!(
            find_op("drop.everything", true),
            Err(AppError::UnknownOperation(_))
        ));
    }

    /// The password policy: length, letters and digits, and a matching confirmation.
    #[test]
    fn the_password_policy_names_the_broken_rule() {
        let rule = |p: &str, c: &str| match check_new_password(p, c) {
            Err(AppError::Rule(message)) => message,
            other => panic!("expected a rule error, got {other:?}"),
        };
        assert!(rule("short1", "short1").contains("10 characters"));
        assert!(rule("onlyletterslong", "onlyletterslong").contains("letters and numbers"));
        assert!(rule("1234567890123", "1234567890123").contains("letters and numbers"));
        assert!(rule("goodpassword1", "goodpassword2").contains("confirmation"));
        assert!(check_new_password("goodpassword1", "goodpassword1").is_ok());
    }

    /// Only URL-safe tokens of a plausible length reach the auth server.
    #[test]
    fn recovery_tokens_are_shape_checked() {
        assert!(looks_like_token(
            "pkce_0123456789abcdef0123456789abcdef0123456789abcdef01234567"
        ));
        assert!(looks_like_token(&"a".repeat(56)));
        assert!(!looks_like_token("short"));
        assert!(!looks_like_token(&"a".repeat(257)));
        assert!(!looks_like_token("abc def ghi jkl mno pqr"));
        assert!(!looks_like_token("../../../../etc/passwd/xx"));
    }
}
