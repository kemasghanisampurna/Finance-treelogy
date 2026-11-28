#!/usr/bin/env node
/**
 * Creates the database password for the backend role (fin_app).
 *
 * The plaintext is written only to backend/.env on this machine. What you
 * give the database is the SCRAM-SHA-256 verifier printed at the end, so the
 * password itself never appears in a SQL statement, a log or a chat.
 *
 *   node scripts/make-db-credentials.mjs            # create backend/.env
 *   node scripts/make-db-credentials.mjs --rotate   # new password, same file
 */
import { createHash, createHmac, pbkdf2Sync, randomBytes } from "node:crypto";
import { existsSync, readFileSync, writeFileSync, chmodSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const envPath = join(root, "backend", ".env");
const rotate = process.argv.includes("--rotate");

const PROJECT_REF = process.env.SUPABASE_PROJECT_REF ?? "ylkdmznaqnfeviqptrxi";
const POOLER_HOST = process.env.SUPABASE_POOLER_HOST ?? "aws-0-ap-southeast-2.pooler.supabase.com";

function scramVerifier(password) {
  const salt = randomBytes(16);
  const iterations = 4096;
  const salted = pbkdf2Sync(password, salt, iterations, 32, "sha256");
  const clientKey = createHmac("sha256", salted).update("Client Key").digest();
  const storedKey = createHash("sha256").update(clientKey).digest();
  const serverKey = createHmac("sha256", salted).update("Server Key").digest();
  return `SCRAM-SHA-256$${iterations}:${salt.toString("base64")}$${storedKey.toString("base64")}:${serverKey.toString("base64")}`;
}

let env = existsSync(envPath) ? readFileSync(envPath, "utf8") : "";
if (/^DATABASE_URL=/m.test(env) && !rotate) {
  console.error("backend/.env already has DATABASE_URL. Use --rotate to replace the password.");
  process.exit(1);
}

// URL-safe on purpose: no character needs escaping inside DATABASE_URL.
const password = randomBytes(30).toString("base64url");
const url = `postgres://fin_app.${PROJECT_REF}:${password}@${POOLER_HOST}:6543/postgres`;
const hookSecret = randomBytes(32).toString("base64url");

const set = (text, key, value) =>
  new RegExp(`^${key}=`, "m").test(text) ? text.replace(new RegExp(`^${key}=.*$`, "m"), `${key}=${value}`) : `${text}${key}=${value}\n`;

env = set(env, "DATABASE_URL", url);
if (!/^CACHE_HOOK_SECRET=/m.test(env)) env = set(env, "CACHE_HOOK_SECRET", hookSecret);
writeFileSync(envPath, env, { mode: 0o600 });
chmodSync(envPath, 0o600);

console.log("Wrote DATABASE_URL to backend/.env (mode 600).");
console.log("Run this in the Supabase SQL editor (it contains no password):\n");
console.log(`alter role fin_app password '${scramVerifier(password)}';`);
