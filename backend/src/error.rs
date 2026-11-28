//! One error type for every handler, rendered as `{ "error": "<pesan>" }`.
//!
//! The database functions already phrase their errors for the person at the
//! keyboard (in Indonesian), so those are passed through. Anything else is
//! logged in full and answered with a generic message.

use std::borrow::Cow;

use axum::{
    Json,
    http::StatusCode,
    response::{IntoResponse, Response},
};
use serde_json::json;

/// Everything that can go wrong while serving a request.
#[derive(Debug, thiserror::Error)]
pub enum AppError {
    /// No valid session: the caller must sign in (again).
    #[error("Sesi Anda berakhir. Silakan masuk kembali.")]
    Unauthorized,

    /// Signed in, but not allowed to do this.
    #[error("{0}")]
    Forbidden(String),

    /// The request itself is malformed.
    #[error("{0}")]
    BadRequest(String),

    /// No operation or route with that name.
    #[error("Operasi \"{0}\" tidak dikenal.")]
    UnknownOperation(String),

    /// A rule enforced by the database (unbalanced journal, closed period, …).
    #[error("{0}")]
    Rule(String),

    /// Supabase Auth could not be reached or answered unexpectedly.
    #[error("Layanan masuk sedang tidak dapat dihubungi. Coba lagi sebentar.")]
    AuthUpstream,

    /// A bug or an unexpected database error; details are in the log.
    #[error("Terjadi kesalahan pada server. Coba lagi.")]
    Internal,

    /// The database could not be reached or the pool is exhausted.
    #[error("Database sedang sibuk atau tidak dapat dihubungi. Coba lagi sebentar.")]
    Unavailable,
}

impl AppError {
    /// HTTP status that represents this error.
    ///
    /// # Returns
    ///
    /// The status code sent with the JSON error body.
    fn status(&self) -> StatusCode {
        match self {
            Self::Unauthorized => StatusCode::UNAUTHORIZED,
            Self::Forbidden(_) => StatusCode::FORBIDDEN,
            Self::BadRequest(_) => StatusCode::BAD_REQUEST,
            Self::UnknownOperation(_) => StatusCode::NOT_FOUND,
            Self::Rule(_) => StatusCode::UNPROCESSABLE_ENTITY,
            Self::AuthUpstream | Self::Unavailable => StatusCode::SERVICE_UNAVAILABLE,
            Self::Internal => StatusCode::INTERNAL_SERVER_ERROR,
        }
    }

    /// Translates a `PostgreSQL` error (SQLSTATE and message) into an API error.
    ///
    /// # Arguments
    ///
    /// * `code` - Five-character SQLSTATE.
    /// * `message` - Primary error message from the server.
    ///
    /// # Returns
    ///
    /// The error to answer with. Unknown codes are logged and become [`AppError::Internal`].
    fn from_sqlstate(code: &str, message: String) -> Self {
        match code {
            // RAISE EXCEPTION without a code: a business rule, worded for the user.
            "P0001" => Self::Rule(message),
            // insufficient_privilege: raised by the role checks, or by RLS/grants.
            "42501" if message.starts_with("Akses ditolak") => Self::Forbidden(message),
            "42501" => Self::Forbidden("Akses ditolak.".to_owned()),
            // The balanced-journal trigger raises a check violation with a readable message.
            "23514" if message.starts_with("Jurnal") => Self::Rule(message),
            "23505" => Self::Rule("Data dengan kode atau nomor yang sama sudah ada.".to_owned()),
            "23503" => Self::Rule("Data ini masih dipakai oleh data lain.".to_owned()),
            "57014" => {
                Self::Rule("Proses terlalu lama dan dihentikan. Coba lagi dengan rentang yang lebih kecil.".to_owned())
            }
            // Class 22: a malformed date, number or identifier among the arguments.
            _ if code.starts_with("22") => {
                Self::BadRequest("Isian tidak valid. Periksa kembali tanggal dan angka.".to_owned())
            }
            _ => {
                tracing::error!(%code, %message, "database error");
                Self::Internal
            }
        }
    }
}

impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        (self.status(), Json(json!({ "error": self.to_string() }))).into_response()
    }
}

impl From<sqlx::Error> for AppError {
    fn from(error: sqlx::Error) -> Self {
        match &error {
            sqlx::Error::Database(db) => {
                let code = db.code().map(Cow::into_owned).unwrap_or_default();
                Self::from_sqlstate(&code, db.message().to_owned())
            }
            sqlx::Error::PoolTimedOut | sqlx::Error::PoolClosed | sqlx::Error::Io(_) => {
                tracing::error!(%error, "database unavailable");
                Self::Unavailable
            }
            _ => {
                tracing::error!(%error, "database error");
                Self::Internal
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A rule raised by a database function reaches the user word for word, as a 422.
    #[test]
    fn business_rules_pass_through() {
        let error = AppError::from_sqlstate("P0001", "Periode sampai 31/10/2026 sudah ditutup.".to_owned());
        assert_eq!(error.status(), StatusCode::UNPROCESSABLE_ENTITY);
        assert_eq!(error.to_string(), "Periode sampai 31/10/2026 sudah ditutup.");
    }

    /// A raw permission error from Postgres must not leak object names.
    #[test]
    fn raw_permission_errors_are_generalised() {
        let error = AppError::from_sqlstate("42501", "permission denied for table orders".to_owned());
        assert_eq!(error.status(), StatusCode::FORBIDDEN);
        assert_eq!(error.to_string(), "Akses ditolak.");
        let worded = AppError::from_sqlstate("42501", "Akses ditolak: peran \"viewer\" tidak diizinkan.".to_owned());
        assert!(worded.to_string().contains("viewer"));
    }

    /// Unknown database failures never expose their message to the client.
    #[test]
    fn unexpected_errors_stay_internal() {
        let error = AppError::from_sqlstate("XX000", "cache lookup failed for relation 12345".to_owned());
        assert_eq!(error.status(), StatusCode::INTERNAL_SERVER_ERROR);
        assert!(!error.to_string().contains("12345"));
    }

    /// A malformed argument is the caller's mistake (400), not a server fault.
    #[test]
    fn malformed_arguments_are_bad_requests() {
        let error = AppError::from_sqlstate("22007", "invalid input syntax for type date".to_owned());
        assert_eq!(error.status(), StatusCode::BAD_REQUEST);
    }
}
