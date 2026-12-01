#!/usr/bin/env node
/**
 * Brings the attachments of Mekari Jurnal's purchase invoices and expenses into Finance.
 *
 *   node scripts/import-jurnal-attachments.mjs <manifest.json> [--dry-run]
 *
 * The manifest lists the files already downloaded from Jurnal (my.jurnal.id, in Chrome):
 *   [{ "txn_type": "Expense" | "Purchase Invoice", "txn_no": "10006", "file": "/abs/path/inv.pdf",
 *      "name": "INV-466655.pdf" }]
 * Each one is attached to the Finance document that transaction became
 * (fin_staging.jurnal_map), stored the way the API stores an upload: in the private
 * `fin-attachments` bucket, zstd-compressed when that saves at least 5%. A file already
 * attached to that document under the same name and size is skipped, so it can be re-run.
 *
 * Needs `NEW_DB_URL` (database owner) and `NEW_SECRET_KEY` from
 * ~/.config/treelogy-finance/migrate-sg.env, and SUPABASE_URL from backend/.env.
 */
import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { basename, extname, join } from "node:path";
import { constants, zstdCompressSync } from "node:zlib";

const MAX_BYTES = 20 * 1024 * 1024;
const MIME = {
  ".pdf": "application/pdf", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png", ".webp": "image/webp",
  ".zip": "application/zip", ".xls": "application/vnd.ms-excel", ".csv": "text/csv",
  ".xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  ".doc": "application/msword",
  ".docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
};

function env(file) {
  const out = {};
  for (const line of readFileSync(file, "utf8").split("\n")) {
    const m = line.match(/^([A-Z_]+)=(.*)$/);
    if (m) out[m[1]] = m[2].replace(/^['"]|['"]$/g, "");
  }
  return out;
}

const [manifestPath, flag] = process.argv.slice(2);
if (!manifestPath) {
  console.error("usage: import-jurnal-attachments.mjs <manifest.json> [--dry-run]");
  process.exit(1);
}
const dry = flag === "--dry-run";
const secrets = env(join(homedir(), ".config/treelogy-finance/migrate-sg.env"));
const supabaseUrl = env(new URL("../backend/.env", import.meta.url).pathname).SUPABASE_URL.replace(/\/$/, "");
const dbUrl = secrets.NEW_DB_URL;
const key = secrets.NEW_SECRET_KEY;

const lit = (v) => (v === null || v === undefined ? "null" : `'${String(v).replaceAll("'", "''")}'`);
const sql = (q) => execFileSync("psql", [dbUrl, "-X", "-At", "-v", "ON_ERROR_STOP=1", "-c", q], { encoding: "utf8" }).trim();
const safe = (name) => {
  const s = [...name].map((c) => (/[A-Za-z0-9.\-_]/.test(c) ? c : "_")).slice(0, 100).join("");
  return s.replace(/^[._]+|[._]+$/g, "") ? s : "file";
};
const alreadyCompressed = (mime) => mime.startsWith("image/") || mime.includes("zip") || mime.includes("openxmlformats");

const tally = { attached: 0, skipped: 0, missing: 0, failed: 0 };
for (const item of JSON.parse(readFileSync(manifestPath, "utf8"))) {
  const label = `${item.txn_type} #${item.txn_no} · ${item.name ?? basename(item.file)}`;
  try {
    const doc = sql(`select document_id from fin_staging.jurnal_map where txn_type = ${lit(item.txn_type)} and txn_no = ${lit(item.txn_no)} and document_id is not null`);
    if (!doc) {
      tally.missing += 1;
      console.log(`no Finance document  ${label}`);
      continue;
    }
    const name = (item.name ?? basename(item.file)).trim().slice(0, 200);
    const size = statSync(item.file).size;
    if (size < 1 || size > MAX_BYTES) throw new Error(`size ${size} bytes is outside 1 B – 20 MB`);
    const dup = sql(`select count(*) from public.fin_attachments where owner_type = 'document' and owner_id = ${lit(doc)} and file_name = ${lit(name)} and size_bytes = ${size}`);
    if (dup !== "0") {
      tally.skipped += 1;
      console.log(`already attached     ${label}`);
      continue;
    }
    const mime = MIME[extname(name).toLowerCase()] ?? MIME[extname(item.file).toLowerCase()] ?? "application/octet-stream";
    const body = readFileSync(item.file);
    let stored = body;
    let encoding = "";
    if (!alreadyCompressed(mime)) {
      const packed = zstdCompressSync(body, { params: { [constants.ZSTD_c_compressionLevel]: body.length <= 4 << 20 ? 19 : 12 } });
      if (packed.length <= body.length * 0.95) {
        stored = packed;
        encoding = "zstd";
      }
    }
    const path = `document/${doc}/${randomUUID()}-${safe(name)}`;
    if (dry) {
      tally.attached += 1;
      console.log(`would attach         ${label} → ${doc} (${size} B${encoding ? `, stored ${stored.length} B zstd` : ""})`);
      continue;
    }
    const res = await fetch(`${supabaseUrl}/storage/v1/object/fin-attachments/${path}`, {
      method: "POST",
      headers: { apikey: key, authorization: `Bearer ${key}`, "content-type": encoding ? "application/zstd" : mime, "x-upsert": "false" },
      body: stored,
    });
    if (!res.ok) throw new Error(`storage HTTP ${res.status}: ${await res.text()}`);
    sql(`insert into public.fin_attachments (owner_type, owner_id, path, file_name, mime_type, size_bytes, encoding, stored_bytes, original_name, original_bytes)
         values ('document', ${lit(doc)}, ${lit(path)}, ${lit(name)}, ${lit(mime)}, ${size}, ${lit(encoding)}, ${stored.length}, ${lit(name)}, ${size})`);
    tally.attached += 1;
    console.log(`attached             ${label}`);
  } catch (error) {
    tally.failed += 1;
    console.log(`FAILED               ${label}: ${error.message}`);
  }
}
console.log(JSON.stringify(tally));
