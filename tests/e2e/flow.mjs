#!/usr/bin/env node
/**
 * End-to-end check of the whole stack: browser-facing API (through the web
 * server's /api proxy) -> Rust backend -> database, plus every detail page.
 *
 * Run it against the LOCAL development database only; it creates and voids
 * documents. See README, "Menjalankan secara lokal".
 *
 *   node tests/e2e/flow.mjs <cookie-jar>     # jar written by: curl -c <jar> .../api/auth/login
 */
import { readFileSync } from "node:fs";
const A = process.env.BASE_URL ?? "http://127.0.0.1:4321";
if (!/^http:\/\/(127\.0\.0\.1|localhost)[:/]/.test(A)) { console.error("refusing to run against a non-local address: " + A); process.exit(2); }
if (!process.argv[2]) { console.error("usage: node tests/e2e/flow.mjs <cookie-jar>"); process.exit(2); }
const jar = readFileSync(process.argv[2], "utf8").split("\n").filter((l) => l && (!l.startsWith("#") || l.startsWith("#HttpOnly_"))).map((l) => l.split("\t")).filter((p) => p.length >= 7).map((p) => `${p[5]}=${p[6]}`).join("; ");
const H = { cookie: jar, "content-type": "application/json", "x-requested-with": "fin" };
let fails = 0;
async function call(kind, op, args = {}) {
  const r = await fetch(`${A}/api/${kind}/${op}`, { method: "POST", headers: H, body: JSON.stringify(args) });
  const body = await r.json().catch(() => null);
  return { status: r.status, body };
}
const w = (op, args) => call("x", op, args);
const q = (op, args) => call("q", op, args);
function ok(label, cond, extra = "") { if (!cond) fails++; console.log(`${cond ? "ok  " : "FAIL"} ${label}${extra ? "  " + extra : ""}`); }
async function page(path) { const r = await fetch(A + path, { headers: { cookie: jar }, redirect: "manual" }); const t = await r.text(); ok(`page ${path}`, r.status === 200 && !t.includes("Halaman tidak dapat dimuat"), `[${r.status}]`); return t; }
const day = (o) => new Date(Date.now() + 7 * 3600_000 + o * 86_400_000).toISOString().slice(0, 10);

const accounts = (await q("accounts.options")).body;
const acc = (code) => accounts.find((a) => a.code === code).id;
const products = (await q("products.options")).body;
const prod = (sku) => products.find((p) => p.sku === sku).id;
const taxes = (await q("taxes.list")).body;
const ppn = taxes.find((t) => t.name === "PPN 11%").id;

const cust = await w("contact.save", { name: "PT Uji Pelanggan", is_customer: true, is_active: true });
const supp = await w("contact.save", { name: "CV Uji Supplier", is_supplier: true, is_active: true });
ok("contact.save x2", cust.status === 200 && supp.status === 200);
await page(`/kontak/${cust.body}`); await page(`/kontak/${cust.body}/ubah`);

const inv = await w("document.save", { doc_type: "sales_invoice", date: day(-5), due_date: day(9), contact_id: cust.body, lines: [
  { product_id: prod("OMC-90-001"), qty: 2, unit_price: 565000, tax_id: ppn },
  { account_id: acc("71.02.03"), description: "Jasa kirim", qty: 1, unit_price: 50000 }, {} ] });
ok("invoice save", inv.status === 200, JSON.stringify(inv.body).slice(0, 80));
let d = (await q("documents.get", { id: inv.body })).body;
ok("invoice totals", d.subtotal === 1180000 && d.tax_total === 124300 && d.total === 1304300 && d.status === "open", `${d.subtotal}/${d.tax_total}/${d.total}`);
ok("invoice journal balanced with COGS", d.journal.lines.some((l) => l.code === "51.01.01" && l.debit === 190000));
await page(`/penjualan/faktur/${inv.body}`); await page(`/penjualan/faktur/${inv.body}/ubah`);
const pay = await w("payment.save", { direction: "in", date: day(-3), cash_account_id: acc("11.02.04"), allocations: [{ document_id: inv.body, amount: 500000 }] });
d = (await q("documents.get", { id: inv.body })).body;
ok("partial payment", pay.status === 200 && d.status === "partial" && d.balance_due === 804300, `${d.status} ${d.balance_due}`);
const over = await w("payment.save", { direction: "in", date: day(-3), cash_account_id: acc("11.02.04"), allocations: [{ document_id: inv.body, amount: 9e6 }] });
ok("overpayment refused with a readable message", over.status === 422 && /exceeds the balance due/.test(over.body.error), over.body?.error);
const edit = await w("document.save", { id: inv.body, doc_type: "sales_invoice", date: day(-5), due_date: day(9), contact_id: cust.body, lines: [{ product_id: prod("OMC-90-001"), qty: 3, unit_price: 565000, tax_id: ppn }] });
d = (await q("documents.get", { id: inv.body })).body;
ok("edit keeps number and payment", edit.status === 200 && d.doc_no === "INV-00001" && d.amount_paid === 500000 && d.total === 1881450, `${d.total}`);
await page(`/penjualan/faktur/${inv.body}`);

const bill = await w("document.save", { doc_type: "purchase_invoice", date: day(-6), contact_id: supp.body, lines: [{ product_id: prod("OMC-90-001"), qty: 100, unit_price: 95000 }] });
ok("purchase save", bill.status === 200); await page(`/pembelian/${bill.body}`); await page(`/pembelian/${bill.body}/ubah`);
const bp = await w("payment.save", { direction: "out", date: day(-4), cash_account_id: acc("11.02.04"), allocations: [{ document_id: bill.body, amount: 9500000 }] });
ok("bill paid", bp.status === 200 && (await q("documents.get", { id: bill.body })).body.status === "paid");

const exp = await w("document.save", { doc_type: "expense", date: day(-4), cash_account_id: acc("11.02.04"), lines: [{ account_id: acc("61.01.01"), description: "Iklan Meta", qty: 1, unit_price: 2500000 }] });
const exl = await w("document.save", { doc_type: "expense", date: day(-4), due_date: day(10), contact_id: supp.body, lines: [{ account_id: acc("62.04.02"), description: "Sewa gudang", qty: 1, unit_price: 4000000 }] });
ok("expense paid + pay-later", exp.status === 200 && exl.status === 200, JSON.stringify([exp.body, exl.body]).slice(0, 90));
await page(`/biaya/${exp.body}`); await page(`/biaya/${exl.body}`); await page(`/biaya/${exl.body}/ubah`);
const noContact = await w("document.save", { doc_type: "expense", date: day(-4), lines: [{ account_id: acc("62.04.02"), qty: 1, unit_price: 1 }] });
ok("pay-later expense needs a contact", noContact.status === 422, noContact.body?.error);

const rm = await w("document.save", { doc_type: "receive_money", date: day(-20), cash_account_id: acc("11.02.04"), lines: [{ account_id: acc("31.01.02"), description: "Setoran modal", qty: 1, unit_price: 50000000 }] });
const sm = await w("document.save", { doc_type: "spend_money", date: day(-4), cash_account_id: acc("11.02.04"), lines: [{ account_id: acc("62.07.01"), description: "Admin bank", qty: 1, unit_price: 15000 }] });
const tr = await w("document.save", { doc_type: "transfer", date: day(-4), cash_account_id: acc("11.02.04"), to_account_id: acc("11.01.02"), amount: 1000000 });
ok("receive/spend/transfer", rm.status === 200 && sm.status === 200 && tr.status === 200, JSON.stringify(tr.body).slice(0, 60));
for (const id of [rm.body, sm.body, tr.body]) { await page(`/kas-bank/transaksi/${id}`); await page(`/kas-bank/transaksi/${id}/ubah`); }
await page(`/kas-bank/${acc("11.02.04")}`); await page(`/kas-bank/${acc("11.01.02")}/rekonsiliasi`); await page(`/akun/${acc("41.01.01")}`);

const je = await w("journal.save", { date: day(-2), memo: "Penyesuaian uji", lines: [{ account_id: acc("62.07.11"), debit: 100000 }, { account_id: acc("22.02.01"), credit: 100000 }] });
ok("journal save", je.status === 200); await page(`/jurnal/${je.body}`); await page(`/jurnal/${je.body}/ubah`);
const unb = await w("journal.save", { date: day(-2), lines: [{ account_id: acc("62.07.11"), debit: 100 }, { account_id: acc("22.02.01"), credit: 90 }] });
ok("unbalanced journal refused", unb.status === 422 && /not balanced/.test(unb.body.error), unb.body?.error);

const ob = await w("opening.save", { date: day(-46), lines: [{ account_id: acc("11.01.04"), debit: 2000000, credit: 0 }] });
ok("opening balances", ob.status === 200, JSON.stringify(ob.body).slice(0, 60)); await page("/akun/saldo-awal");

const adj = await w("inventory.adjust", { date: day(-1), mode: "opening", lines: [{ product_id: prod("OMO-30-001"), qty: 500 }] });
ok("opening stock", adj.status === 200);
const cost = await w("product.set_cost", { id: prod("OMC-270-001"), unit_cost: 250000 });
const after = (await q("products.get", { id: prod("OMC-270-001") })).body;
ok("set cost keeps the rest", cost.status === 200 && after.unit_cost === 250000 && after.sku === "OMC-270-001");
const gift = (await q("products.get", { id: prod("Mystery-Gift") })).body;
const giftCost = await w("product.set_cost", { id: prod("Mystery-Gift"), unit_cost: 13000 });
const gift2 = (await q("products.get", { id: prod("Mystery-Gift") })).body;
ok("set cost keeps the product's own accounts", giftCost.status === 200 && gift2.cogs_account_id === gift.cogs_account_id && gift.cogs_account_id !== null);
const bundle = (await q("products.get", { id: prod("Inside-Out-Protocol") })).body;
await w("product.set_cost", { id: prod("Inside-Out-Protocol"), unit_cost: 0 });
ok("set cost keeps a bundle's recipe", (await q("products.get", { id: prod("Inside-Out-Protocol") })).body.components.length === bundle.components.length && bundle.components.length === 2);
const rc = await w("recost.run", { from: day(-45), started_at: new Date().toISOString(), limit: 500 });
ok("recost", rc.status === 200 && rc.body.remaining === 0, JSON.stringify(rc.body));
await page(`/produk/${prod("OMC-90-001")}`); await page(`/produk/${prod("Inside-Out-Protocol")}`); await page(`/produk/${prod("Inside-Out-Protocol")}/ubah`);

const asset = await w("asset.save", { name: "Mesin kapsul", acquired_date: day(-40), cost: 24000000, residual_value: 0, useful_life_months: 24, asset_account_id: acc("15.03.01"), accum_account_id: acc("16.02.01"), expense_account_id: acc("64.01.05") });
const dep = await w("depreciation.run", { period: day(-40).slice(0, 8) + "01" });
ok("asset + depreciation", asset.status === 200 && dep.status === 200 && dep.body.amount === 1000000, JSON.stringify(dep.body)); await page("/aset-tetap");

const ch = (await q("channels.list")).body.find((c) => c.channel === "shopee");
const st = await w("settlement.save", { channel: "shopee", date: day(-1), cash_account_id: acc("11.02.04"), net_amount: ch.open_gross - 900000, fees: [{ account_id: acc("51.03.03"), description: "Komisi", amount: 900000 }], mark_through: day(0) });
const ch2 = (await q("channels.list")).body.find((c) => c.channel === "shopee");
ok("settlement clears the channel receivable", st.status === 200 && ch2.open_gross === 0, `${ch.open_gross} -> ${ch2.open_gross}`);
await page(`/penjualan/pencairan/${st.body}`); await page("/penjualan?tab=pencairan");

const ws = (await q("recon.workspace", { account_id: acc("11.01.02"), statement_date: day(0) })).body;
const rec = await w("recon.save", { account_id: acc("11.01.02"), statement_date: day(0), statement_balance: ws.book_balance, line_ids: ws.lines.map((l) => l.id) });
ok("reconciliation", rec.status === 200, JSON.stringify(rec.body).slice(0, 60)); await page(`/kas-bank/${acc("11.01.02")}/rekonsiliasi`);
const frozen = await w("document.void", { id: tr.body, reason: "uji" });
ok("reconciled transfer is frozen", frozen.status === 422 && /has been reconciled/.test(frozen.body.error), frozen.body?.error);

const bal = (await q("balances", {})).body;
ok("trial balance nets to zero", Math.abs(bal.reduce((s, b) => s + b.closing, 0)) < 0.005);
for (const p of ["/", "/laporan/laba-rugi", "/laporan/neraca", "/laporan/arus-kas", "/laporan/neraca-saldo", "/laporan/umur-piutang", `/laporan/umur-piutang?kontak=${cust.body}`, "/laporan/umur-hutang", "/laporan/penjualan-kanal", "/laporan/penjualan-produk", "/laporan/persediaan", "/laporan/pajak?periode=bulan-ini", "/pengaturan?tab=aktivitas", "/jurnal?sumber=semua", "/kontak", "/penjualan", "/biaya", "/pembelian", "/kas-bank", "/akun"]) await page(p);
const neraca = await page("/laporan/neraca");
ok("balance sheet page reports no imbalance", !neraca.includes("Neraca tidak seimbang"));
const kas = await page("/laporan/arus-kas");
ok("cash flow page explains the whole change", !kas.includes("tidak menjelaskan"));

const lock = await w("lock.set", { date: day(-10) });
const locked = await w("journal.save", { date: day(-12), lines: [{ account_id: acc("62.07.11"), debit: 1 }, { account_id: acc("22.02.01"), credit: 1 }] });
ok("period lock", lock.status === 200 && locked.status === 422 && /is locked/.test(locked.body.error), locked.body?.error);
ok("reopen", (await w("lock.set", { date: "" })).status === 200);
const user = await w("user.create", { email: "staf@example.test", full_name: "Staf Uji", role: "accountant", password: "Sandi-Sementara-123" });
ok("user.create", user.status === 200, JSON.stringify(user.body).slice(0, 60));
const weak = await w("user.create", { email: "x@example.test", full_name: "X", role: "viewer", password: "pendek" });
ok("weak password refused", weak.status === 422, weak.body?.error);
const badRoute = await call("q", "document.save", {});
ok("write through read route refused", badRoute.status === 400);
console.log(fails === 0 ? "\nALL OK" : `\n${fails} FAILED`);
// ---- destructive actions really happen (and are refused when they must be)
{
  const day2 = (o) => new Date(Date.now() + 7 * 3600_000 + o * 86_400_000).toISOString().slice(0, 10);
  const acc2 = (code) => accounts.find((a) => a.code === code).id;
  const s = (await q("settings.get")).body;
  ok("reopen really cleared the lock", s.lock_date === null, String(s.lock_date));
  const c = await w("contact.save", { name: "Kontak Sementara", is_other: true, is_active: true });
  const del = await w("contact.delete", { id: c.body });
  ok("contact.delete really deletes", del.status === 200 && (await q("contacts.get", { id: c.body })).body === null);
  const used = await w("contact.delete", { id: cust.body });
  ok("contact with transactions cannot be deleted", used.status === 422, used.body?.error);
  const x = await w("document.save", { doc_type: "spend_money", date: day2(-1), cash_account_id: acc2("11.02.04"), lines: [{ account_id: acc2("62.07.11"), qty: 1, unit_price: 77000 }] });
  const v = await w("document.void", { id: x.body, reason: "uji batal" });
  const vd = (await q("documents.get", { id: x.body })).body;
  ok("document.void really voids", v.status === 200 && vd.status === "void" && vd.journal.status === "void" && vd.void_reason === "uji batal");
  const pays = (await q("documents.get", { id: inv.body })).body.payments;
  const pv = await w("payment.void", { id: pays[0].id, reason: "uji" });
  const after = (await q("documents.get", { id: inv.body })).body;
  ok("payment.void restores the balance", pv.status === 200 && after.amount_paid === 0 && after.status === "open", `${after.amount_paid} ${after.status}`);
  const jv = await w("journal.void", { id: je.body, reason: "uji" });
  ok("journal.void really voids", jv.status === 200 && (await q("journal.get", { id: je.body })).body.status === "void");
  const upd = await w("user.update", { user_id: user.body, full_name: "Staf Uji", role: "viewer", is_active: false });
  const m = (await q("members.list")).body.find((x) => x.user_id === user.body);
  ok("user.update really applies", upd.status === 200 && m.role === "viewer" && m.is_active === false);
  const link = (await q("links.list")).body.find((l) => l.key === "bank_fee");
  await w("link.set", { key: "bank_fee", account_id: acc2("62.07.11") });
  ok("link.set really applies", (await q("links.list")).body.find((l) => l.key === "bank_fee").account_id === acc2("62.07.11"));
  await w("link.set", { key: "bank_fee", account_id: link.account_id });
  const sv = await w("settlement.void", { id: st.body, reason: "uji" });
  const ch3 = (await q("channels.list")).body.find((c) => c.channel === "shopee");
  ok("settlement.void restores the receivable", sv.status === 200 && ch3.open_gross === ch.open_gross, `${ch3.open_gross}`);
  const rl = (await q("recon.list", { account_id: acc2("11.01.02") })).body;
  const rd = await w("recon.delete", { id: rl[0].id });
  ok("recon.delete really deletes", rd.status === 200 && (await q("recon.list", { account_id: acc2("11.01.02") })).body.length === 0);
  const tv = await w("document.void", { id: tr.body, reason: "uji" });
  ok("transfer can be voided once the reconciliation is undone", tv.status === 200 && (await q("documents.get", { id: tr.body })).body.status === "void");
  const bal2 = (await q("balances", {})).body;
  ok("books still balance at the end", Math.abs(bal2.reduce((s, b) => s + b.closing, 0)) < 0.005);
  console.log(fails === 0 ? "\nALL OK (incl. destructive)" : `\n${fails} FAILED (incl. destructive)`);
}
process.exit(fails === 0 ? 0 : 1);
