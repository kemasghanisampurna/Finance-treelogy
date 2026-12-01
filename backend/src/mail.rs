//! Outgoing e-mail: the invitation that lets a new user choose their own password.

use lettre::{
    AsyncSmtpTransport, AsyncTransport, Message, Tokio1Executor, message::MultiPart,
    transport::smtp::authentication::Credentials,
};

use crate::{config::Smtp, error::AppError};

/// What an invitation says, for a new member or for a link sent again.
pub struct Invitation<'a> {
    /// Recipient address.
    pub to: &'a str,

    /// Recipient's name (falls back to the address).
    pub name: &'a str,

    /// The one-time link to `/atur-sandi`.
    pub link: &'a str,

    /// Who sent it, as shown in the e-mail.
    pub invited_by: &'a str,

    /// `true` for an existing member getting a fresh link.
    pub resent: bool,
}

/// Escapes text for HTML.
///
/// # Arguments
///
/// * `text` - Plain text.
///
/// # Returns
///
/// The text with `& < > "` escaped.
fn escape(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

/// Builds the subject, plain text and HTML of an invitation.
///
/// # Arguments
///
/// * `inv` - What to say.
///
/// # Returns
///
/// `(subject, text, html)`.
fn compose(inv: &Invitation<'_>) -> (String, String, String) {
    let name = if inv.name.trim().is_empty() { inv.to } else { inv.name };
    let (subject, lead) = if inv.resent {
        (
            "Your Treelogy Finance password link".to_owned(),
            "here is a new link to set your Treelogy Finance password.".to_owned(),
        )
    } else {
        (
            "You're invited to Treelogy Finance".to_owned(),
            format!(
                "{} has invited you to Treelogy Finance. Create your password to get started.",
                inv.invited_by
            ),
        )
    };
    let text = format!(
        "Hello {name},\n\n{lead}\n\nCreate your password:\n{link}\n\n\
         The link works once and is valid for one hour. Once your password is saved, you are signed in straight away.\n\
         If it has expired, ask an owner or admin to send it again.\n\nTreelogy Finance\n",
        link = inv.link,
    );
    let html = format!(
        r#"<!doctype html><html><body style="margin:0;background:#f4f6f4;font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;color:#1c2b22">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td align="center" style="padding:32px 16px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:480px;background:#ffffff;border-radius:12px;padding:32px">
<tr><td style="font-size:18px;font-weight:600;padding-bottom:16px">Treelogy Finance</td></tr>
<tr><td style="font-size:15px;line-height:1.6;padding-bottom:24px">Hello {name},<br>{lead}</td></tr>
<tr><td style="padding-bottom:24px"><a href="{link}" style="display:inline-block;background:#1f5135;color:#ffffff;text-decoration:none;font-weight:600;padding:12px 20px;border-radius:8px">Create password</a></td></tr>
<tr><td style="font-size:13px;line-height:1.6;color:#5b6b61">The link works once and is valid for one hour. Once your password is saved, you are signed in straight away.<br>If it has expired, ask an owner or admin to send it again.</td></tr>
</table></td></tr></table></body></html>"#,
        name = escape(name),
        lead = escape(&lead),
        link = escape(inv.link),
    );
    (subject, text, html)
}

/// Sends an invitation.
///
/// # Arguments
///
/// * `smtp` - The sending account.
/// * `inv` - What to send, and to whom.
///
/// # Returns
///
/// Nothing once the server has accepted the message.
///
/// # Errors
///
/// Returns [`AppError::Rule`] when an address is malformed or the mail server refuses
/// or cannot be reached (worded for the user; the details go to the log).
pub async fn send_invitation(smtp: &Smtp, inv: &Invitation<'_>) -> Result<(), AppError> {
    let refused = |what: &str| {
        AppError::Rule(format!(
            "The invitation email could not be sent ({what}). Try again later."
        ))
    };
    let (subject, text, html) = compose(inv);
    let message = Message::builder()
        .from(smtp.from.parse().map_err(|_| refused("sender address"))?)
        .to(inv
            .to
            .parse()
            .map_err(|_| AppError::Rule("Invalid email address.".to_owned()))?)
        .subject(subject)
        .multipart(MultiPart::alternative_plain_html(text, html))
        .map_err(|_| refused("message"))?;

    let builder = if smtp.port == 465 {
        AsyncSmtpTransport::<Tokio1Executor>::relay(&smtp.host)
    } else {
        AsyncSmtpTransport::<Tokio1Executor>::starttls_relay(&smtp.host)
    }
    .map_err(|error| {
        tracing::error!(%error, "smtp: bad server settings");
        refused("mail server settings")
    })?;
    let mailer = builder
        .port(smtp.port)
        .credentials(Credentials::new(smtp.user.clone(), smtp.pass.clone()))
        .timeout(Some(std::time::Duration::from_secs(15)))
        .build();
    mailer.send(message).await.map_err(|error| {
        tracing::error!(%error, to = inv.to, "smtp: invitation not sent");
        refused("mail server")
    })?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_invitation_names_the_inviter_and_escapes_the_link() {
        let inv = Invitation {
            to: "new@treelogy.com",
            name: "",
            link: "https://x/atur-sandi?token=a&b",
            invited_by: "Kemas",
            resent: false,
        };
        let (subject, text, html) = compose(&inv);
        assert!(subject.contains("invited"));
        assert!(text.contains("Hello new@treelogy.com"));
        assert!(text.contains("Kemas has invited you"));
        assert!(html.contains("token=a&amp;b"));
        let (subject, ..) = compose(&Invitation { resent: true, ..inv });
        assert!(subject.contains("password link"));
    }
}
