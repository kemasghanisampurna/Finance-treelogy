#!/usr/bin/env node
/**
 * E-mails a finance member a one-time link to set their password.
 *
 *   ssh treelogy-vps
 *   sudo systemd-run --quiet --wait --pipe --collect -p User=treelogy -p Group=treelogy \
 *     -p WorkingDirectory=/opt/treelogy/app -p EnvironmentFile=/etc/treelogy/env \
 *     /usr/bin/node /tmp/send-password-link.mjs someone@treelogy.com
 *
 * The link is made with Supabase Auth's admin API (`generate_link`, type `recovery`), which
 * creates the one-time token without sending anything; the mail goes out through the SMTP
 * account omnichannel already uses, with omnichannel's own sender (`src/mail/smtp.js`).
 * That is why it runs with omnichannel's environment and working directory: it needs the
 * project's secret key and the SMTP settings, and both live there.
 *
 * The link opens `/atur-sandi` on the finance site, which redeems the token (once, within an
 * hour), sets the password and signs the member in. Only active finance members get a link.
 */
import { sendMail } from "/opt/treelogy/app/src/mail/smtp.js";

const SITE = process.env.FINANCE_URL ?? "https://finance.treelogy-services.my.id";
const email = (process.argv[2] ?? "").trim().toLowerCase();
const url = process.env.SUPABASE_URL;
const key = process.env.SUPABASE_SECRET_KEY;

function fail(message) {
  console.error(`gagal: ${message}`);
  process.exit(1);
}

if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) fail("pakai: send-password-link.mjs <email>");
if (!url || !key?.startsWith("sb_secret_")) fail("SUPABASE_URL / SUPABASE_SECRET_KEY tidak ada di environment");

const headers = { apikey: key, authorization: `Bearer ${key}`, "content-type": "application/json" };

async function call(path, init = {}) {
  const response = await fetch(`${url}${path}`, { ...init, headers: { ...headers, ...init.headers } });
  const text = await response.text();
  let body = null;
  try {
    body = text ? JSON.parse(text) : null;
  } catch {
    body = text;
  }
  return { ok: response.ok, status: response.status, body };
}

// 1. Only active members of the finance app.
const members = await call(
  `/rest/v1/fin_members?select=full_name,is_active,user_id&email=eq.${encodeURIComponent(email)}`,
);
if (!members.ok) fail(`tidak bisa membaca anggota (HTTP ${members.status})`);
const member = Array.isArray(members.body) ? members.body[0] : null;
if (!member) fail(`${email} bukan anggota Treelogy Finance`);
if (!member.is_active) fail(`${email} dinonaktifkan; aktifkan dulu di Pengaturan → Pengguna`);

// 2. A one-time recovery token. Nothing is e-mailed by Supabase here.
const link = await call("/auth/v1/admin/generate_link", {
  method: "POST",
  body: JSON.stringify({ type: "recovery", email }),
});
if (!link.ok) fail(`token tidak dibuat (HTTP ${link.status}: ${JSON.stringify(link.body)})`);
const hashed = link.body?.hashed_token ?? link.body?.properties?.hashed_token;
if (!hashed) fail("jawaban generate_link tidak berisi hashed_token");

const target = `${SITE}/atur-sandi?token=${encodeURIComponent(hashed)}`;
const name = member.full_name || email;

// 3. The e-mail.
const text = [
  `Halo ${name},`,
  "",
  "Buka link berikut untuk membuat kata sandi Treelogy Finance Anda:",
  target,
  "",
  "Link hanya bisa dipakai sekali dan berlaku satu jam. Setelah kata sandi disimpan, Anda langsung masuk.",
  "Kalau Anda tidak meminta ini, abaikan saja email ini; kata sandi Anda tidak berubah.",
  "",
  "Treelogy Finance",
].join("\n");

const escape = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
const html = `<!doctype html><html><body style="margin:0;background:#f4f6f4;font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;color:#1c2b22">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr><td align="center" style="padding:32px 16px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:480px;background:#ffffff;border-radius:12px;padding:32px">
<tr><td style="font-size:18px;font-weight:600;padding-bottom:16px">Treelogy Finance</td></tr>
<tr><td style="font-size:15px;line-height:1.6;padding-bottom:24px">Halo ${escape(name)},<br>klik tombol di bawah untuk membuat kata sandi akun Anda.</td></tr>
<tr><td style="padding-bottom:24px"><a href="${escape(target)}" style="display:inline-block;background:#1f5135;color:#ffffff;text-decoration:none;font-weight:600;padding:12px 20px;border-radius:8px">Buat kata sandi</a></td></tr>
<tr><td style="font-size:13px;line-height:1.6;color:#5b6b61">Link hanya bisa dipakai sekali dan berlaku satu jam. Setelah kata sandi disimpan, Anda langsung masuk.<br>Kalau Anda tidak meminta ini, abaikan email ini; kata sandi Anda tidak berubah.</td></tr>
</table></td></tr></table></body></html>`;

await sendMail({ to: email, subject: "Buat kata sandi Treelogy Finance", text, html });
console.log(`terkirim ke ${email} · link berlaku 1 jam · sekali pakai`);
