/**
 * Every read operation of the API (backend/src/ops.rs), run the way production
 * runs it: one `fin__api` call as a signed-in member, under row level security.
 *
 * The statements live in Rust as string literals, so nothing else would catch a
 * typo, a missing column or a privilege the API role lacks until a page broke.
 * The new reports are also checked against figures worked out by hand.
 */
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { beforeAll, describe, expect, it } from "vitest";
import { accountId, createDb, createMember, one, putOrder, rpc, type Db } from "./harness";

type Op = { name: string; sql: string };

/** The read operations declared in ops.rs, as (name, statement). */
function readOps(): Op[] {
  const source = readFileSync(join(process.cwd(), "backend", "src", "ops.rs"), "utf8");
  const pattern = /\b(?:read|cached)\(\s*"([^"]+)",(?:\s*&\[[^\]]*\],)?\s*"((?:[^"\\]|\\.)*)"\s*\)/gs;
  return [...source.matchAll(pattern)].map((m) => ({ name: m[1], sql: m[2].replace(/\\(.)/g, "$1") }));
}

let db: Db;
let viewer: string;
let bank: string;
const json = (value: unknown) => JSON.stringify(value);

/** ISO date n days from today in the business time zone (negative = past). */
function day(offset: number): string {
  return new Date(Date.now() + 8 * 3600_000 + offset * 86_400_000).toISOString().slice(0, 10);
}

/** One fin__api call exactly as the backend makes it: session user fin_app, verified claims. */
async function viaApi<T>(claims: unknown, sql: string, args: unknown): Promise<T> {
  await db.exec("set session authorization fin_app");
  try {
    const row = await one<{ result: T }>(db, "select public.fin__api($1::jsonb, $2, $3::jsonb) as result", [
      json(claims), sql, json(args),
    ]);
    return row.result;
  } finally {
    await db.exec("reset role; set session authorization postgres; select set_config('request.jwt.claims', '', false);");
  }
}

async function call<T = unknown>(name: string, args: Record<string, unknown>): Promise<T> {
  const op = readOps().find((o) => o.name === name);
  if (!op) throw new Error(`no read operation ${name}`);
  return viaApi<T>({ sub: viewer, role: "authenticated" }, op.sql, args);
}

beforeAll(async () => {
  db = await createDb();
  await rpc(db, "fin_save_settings", json({ books_start_date: day(-60) }));
  viewer = await createMember(db, "pembaca@example.test", "viewer");
  bank = await accountId(db, "11.02.04");

  // Capital in, a sale on credit, a bill, and two expenses (one paid, one owed).
  await rpc(db, "fin_save_journal", json({
    date: day(-40), memo: "Setoran modal",
    lines: [{ account_id: bank, debit: 10_000_000 }, { account_id: await accountId(db, "31.01.02"), credit: 10_000_000 }],
  }));
  const customer = await rpc<string>(db, "fin_save_contact", json({ name: "Toko Hijau", is_customer: true }));
  const supplier = await rpc<string>(db, "fin_save_contact", json({ name: "Tani Makmur", is_supplier: true }));
  await rpc(db, "fin_save_document", json({
    doc_type: "sales_invoice", date: day(-10), due_date: day(5), contact_id: customer,
    lines: [{ account_id: await accountId(db, "41.01.01"), description: "Daun kelor", qty: 2, unit_price: 500_000 }],
  }));
  await rpc(db, "fin_save_document", json({
    doc_type: "purchase_invoice", date: day(-9), due_date: day(20), contact_id: supplier,
    lines: [{ account_id: await accountId(db, "13.06.01"), description: "Bibit", qty: 4, unit_price: 100_000 }],
  }));
  await rpc(db, "fin_save_document", json({
    doc_type: "expense", date: day(-8), cash_account_id: bank,
    lines: [{ account_id: await accountId(db, "62.01.01"), description: "Iklan", qty: 1, unit_price: 300_000 }],
  }));
  await rpc(db, "fin_save_document", json({
    doc_type: "expense", date: day(-7), contact_id: supplier, due_date: day(60),
    lines: [{ account_id: await accountId(db, "62.01.01"), description: "Iklan lanjutan", qty: 1, unit_price: 200_000 }],
  }));
});

describe("every read operation", () => {
  it("runs as a member under row level security", async () => {
    const ops = readOps();
    expect(ops.length).toBeGreaterThan(40);
    const args = {
      from: day(-60), to: day(0), as_of: day(0), statement_date: day(0), account_id: bank,
      types: "sales_invoice,purchase_invoice,expense", kind: "receivable", direction: "in",
    };
    const failures: string[] = [];
    for (const op of ops) {
      try {
        await call(op.name, args);
      } catch (error) {
        failures.push(`${op.name}: ${(error as Error).message}`);
      }
    }
    expect(failures).toEqual([]);
  });
});

describe("reports added for parity with Mekari Jurnal", () => {
  const period = () => ({ from: day(-60), to: day(0) });

  it("general ledger lists each account that moved, with its lines", async () => {
    type Gl = { truncated: boolean; accounts: { code: string; debit: number; credit: number; lines: { debit: number }[] }[] };
    const gl = await call<Gl>("reports.general_ledger", period());
    expect(gl.truncated).toBe(false);
    const cash = gl.accounts.find((a) => a.code === "11.02.04");
    expect(cash?.debit).toBe(10_000_000);
    expect(cash?.credit).toBe(300_000);
    expect(cash?.lines).toHaveLength(2);
    const one = await call<Gl>("reports.general_ledger", { ...period(), account_id: bank });
    expect(one.accounts.map((a) => a.code)).toEqual(["11.02.04"]);
  });

  it("changes in equity carry the capital and the period's profit", async () => {
    type Eq = { accounts: { code: string; increase: number; closing: number }[]; profit_opening: number; profit_period: number };
    const eq = await call<Eq>("reports.equity_changes", period());
    expect(eq.accounts.find((a) => a.code === "31.01.02")?.closing).toBe(10_000_000);
    // 1,000,000 sales − 300,000 − 200,000 expenses.
    expect(eq.profit_period).toBe(500_000);
    expect(eq.profit_opening).toBe(0);
  });

  it("sales per customer and purchases per vendor", async () => {
    type Row = { name: string; count: number; total: number; balance: number };
    const sales = await call<Row[]>("reports.documents_by_contact", { ...period(), types: "sales_invoice" });
    expect(sales).toEqual([expect.objectContaining({ name: "Toko Hijau", count: 1, total: 1_000_000, balance: 1_000_000 })]);
    const bills = await call<Row[]>("reports.documents_by_contact", { ...period(), types: "purchase_invoice" });
    expect(bills[0]).toMatchObject({ name: "Tani Makmur", total: 400_000 });
  });

  it("purchases per product fall back to the account for lines without one", async () => {
    type Row = { code: string; is_product: boolean; qty: number; amount: number; avg_price: number };
    const rows = await call<Row[]>("reports.lines_by_product", { ...period(), types: "purchase_invoice" });
    expect(rows).toEqual([expect.objectContaining({ code: "13.06.01", is_product: false, qty: 4, amount: 400_000, avg_price: 100_000 })]);
  });

  it("expense details group by expense account", async () => {
    type Ex = { total: number; by_account: { account_code: string; amount: number; lines: number }[]; rows: unknown[] };
    const ex = await call<Ex>("reports.expense_details", period());
    expect(ex.total).toBe(2);
    expect(ex.by_account).toEqual([expect.objectContaining({ account_code: "62.01.01", amount: 500_000, lines: 2 })]);
    expect(ex.rows).toHaveLength(2);
  });

  it("the cash outlook counts what falls due within 30 days", async () => {
    const outlook = await call<Record<string, number>>("cash.outlook", {});
    expect(outlook).toMatchObject({ receivable_count: 1, receivable: 1_000_000, payable_count: 1, payable: 400_000 });
  });

  it("an expense list row names its category", async () => {
    type List = { rows: { doc_no: string; category: string }[] };
    const list = await call<List>("documents.list", { types: "expense" });
    expect(list.rows.map((r) => r.category)).toEqual(["Payroll Expenses:Admin/Office - Payroll Expenses", "Payroll Expenses:Admin/Office - Payroll Expenses"]);
  });

  it("filters the expense list by category", async () => {
    type Cat = { id: string; code: string; documents: number };
    const cats = await call<Cat[]>("documents.categories", { types: "expense" });
    expect(cats.map((c) => [c.code, c.documents])).toEqual([["62.01.01", 2]]);
    const hit = await call<{ total: number }>("documents.list", { types: "expense", category_id: cats[0].id });
    expect(hit.total).toBe(2);
    const other = await call<Cat[]>("documents.categories", { types: "purchase_invoice" });
    const miss = await call<{ total: number }>("documents.list", { types: "expense", category_id: other[0]?.id ?? "00000000-0000-0000-0000-000000000000" });
    expect(miss.total).toBe(0);
  });
});

/** The write operations declared in ops.rs, with `done!(...)` expanded as the macro does. */
function writeOps(): Op[] {
  const source = readFileSync(join(process.cwd(), "backend", "src", "ops.rs"), "utf8");
  const unescape = (s: string) => s.replace(/\\(.)/g, "$1");
  const ops: Op[] = [];
  const plain = /\bwrite\(\s*"([^"]+)",\s*&\[[^\]]*\],\s*"((?:[^"\\]|\\.)*)"\s*\)/gs;
  for (const m of source.matchAll(plain)) ops.push({ name: m[1], sql: unescape(m[2]) });
  const done = /\bwrite\(\s*"([^"]+)",\s*&\[[^\]]*\],\s*done!\(\s*"((?:[^"\\]|\\.)*)"\s*\)\s*\)/gs;
  for (const m of source.matchAll(done)) {
    ops.push({ name: m[1], sql: `select jsonb_build_object('ok', true, 'result', (${unescape(m[2])})::text)` });
  }
  return ops;
}

async function write<T = unknown>(name: string, args: Record<string, unknown>, as: string): Promise<T> {
  const op = writeOps().find((o) => o.name === name);
  if (!op) throw new Error(`no write operation ${name}`);
  return viaApi<T>({ sub: as, role: "authenticated" }, op.sql, args);
}

describe("tags", () => {
  let accountant: string;
  let farm1: string;
  let farm2: string;

  beforeAll(async () => {
    accountant = await createMember(db, "akuntan@example.test", "accountant");
  });

  it("an accountant creates tags; a duplicate name or a viewer is refused", async () => {
    farm1 = await write<string>("tag.save", { name: "Test A" }, accountant);
    farm2 = await write<string>("tag.save", { name: "Test B" }, accountant);
    await expect(write("tag.save", { name: "test a" }, accountant)).rejects.toThrow(/already exists/);
    await expect(write("tag.save", { name: "Website" }, viewer)).rejects.toThrow(/Access denied/);
  });

  it("tags a document, filters the list by tag and shows the tags", async () => {
    type List = { total: number; rows: { id: string; doc_no: string; tags: string[] }[] };
    const all = await call<List>("documents.list", { types: "expense" });
    const [newest, older] = all.rows;
    await write("document.tags", { id: newest.id, tag_ids: [farm2, farm1] }, accountant);
    await write("document.tags", { id: older.id, tag_ids: [farm1] }, accountant);
    const tagged = await call<List>("documents.list", { types: "expense", tag_id: farm2 });
    expect(tagged.rows.map((r) => r.id)).toEqual([newest.id]);
    expect(tagged.rows[0].tags).toEqual(["Test A", "Test B"]);
    const doc = await call<{ tag_list: { name: string }[] }>("documents.get", { id: newest.id });
    expect(doc.tag_list.map((t) => t.name)).toEqual(["Test A", "Test B"]);
    // Replacing the set removes what is no longer in it.
    await write("document.tags", { id: newest.id, tag_ids: [farm2] }, accountant);
    expect((await call<List>("documents.list", { types: "expense", tag_id: farm1 })).rows.map((r) => r.id)).toEqual([older.id]);
    await expect(write("document.tags", { id: newest.id, tag_ids: [] }, viewer)).rejects.toThrow(/Access denied/);
  });

  it("profit & loss per tag counts each tagged document's income and expense", async () => {
    type Row = { name: string; documents: number; income: number; expense: number; net: number };
    // Jurnal's own tags are seeded too; only the two made here carry these documents.
    const rows = (await call<Row[]>("reports.pl_by_tag", { from: day(-60), to: day(0) })).filter((r) => r.name.startsWith("Test"));
    // Expenses dated day(-8) = 300,000 (Farm 1) and day(-7) = 200,000 (Farm 2).
    expect(rows).toEqual([
      expect.objectContaining({ name: "Test A", documents: 1, income: 0, expense: 300_000, net: -300_000 }),
      expect.objectContaining({ name: "Test B", documents: 1, income: 0, expense: 200_000, net: -200_000 }),
    ]);
  });

  it("a tag in use cannot be deleted, only archived", async () => {
    await expect(write("tag.delete", { id: farm1 }, accountant)).rejects.toThrow(/Archive it instead/);
    await write("tag.save", { id: farm1, name: "Test A", is_active: false }, accountant);
    const tags = (await call<{ name: string; is_active: boolean; documents: number }[]>("tags.list", {})).filter((t) => t.name.startsWith("Test"));
    expect(tags).toEqual([
      expect.objectContaining({ name: "Test B", is_active: true, documents: 1 }),
      expect.objectContaining({ name: "Test A", is_active: false, documents: 1 }),
    ]);
    const unused = await write<string>("tag.save", { name: "Temporary" }, accountant);
    await write("tag.delete", { id: unused }, accountant);
  });
});

describe("the sales list, as in Jurnal", () => {
  type Row = { kind: string; number: string; ref: string | null; customer: string; status: string; balance_due: number; total: number; tags: string[]; due_date: string; date: string };
  type Sales = { total: number; stats: Record<string, number>; rows: Row[] };

  beforeAll(async () => {
    await db.query("update public.fin_products set unit_cost = 95000 where sku = 'OMC-90-001'");
    await putOrder(db, {
      channel: "shopee", id: "SP-2611256XPR5WTB", createdAt: `${day(-3)}T05:00:00Z`, stage: "completed",
      buyer: "asihsrihartini", lines: [{ sku: "OMC-90-001", qty: 1, unitPrice: 565_000 }],
    });
    await putOrder(db, {
      channel: "shopee", id: "SP-BATAL", createdAt: `${day(-2)}T05:00:00Z`, stage: "completed",
      buyer: "pembatal", lines: [{ sku: "OMC-90-001", qty: 1, unitPrice: 565_000 }],
    });
    await db.exec("update public.orders set updated_at = updated_at - interval '1 hour'");
    await rpc(db, "fin_sync_channel_sales", 500);
    // The second order falls through: the sync reverses its posting.
    await db.query("update public.orders set stage = 'cancelled', updated_at = clock_timestamp() - interval '1 hour' where id = 'SP-BATAL'");
    await rpc(db, "fin_sync_channel_sales", 500);
  });

  it("lists typed-in invoices and every channel order together, newest first", async () => {
    const sales = await call<Sales>("sales.invoices", {});
    expect(sales.total).toBe(3);
    const order = sales.rows.find((r) => r.number === "SP-2611256XPR5WTB")!;
    expect(order).toMatchObject({ kind: "order", customer: "asihsrihartini", status: "paid", balance_due: 0, total: 565_000, tags: ["Shopee"], ref: "SP-SP-2611256XPR5WTB" });
    // Due 14 days after the order, as Jurnal showed (25/11 -> 09/12).
    expect(order.due_date).toBe(day(11));
    expect(sales.rows.find((r) => r.number === "SP-BATAL")?.status).toBe("void");
    expect(sales.rows.find((r) => r.kind === "invoice")).toMatchObject({ customer: "Toko Hijau", status: "open", balance_due: 1_000_000 });
    expect(sales.rows.map((r) => r.date)).toEqual([...sales.rows.map((r) => r.date)].sort().reverse());
  });

  it("filters by status, channel, tag and search, and keeps the cards on everything", async () => {
    expect((await call<Sales>("sales.invoices", { status: "unpaid" })).rows.map((r) => r.kind)).toEqual(["invoice"]);
    expect((await call<Sales>("sales.invoices", { status: "paid" })).rows.map((r) => r.number)).toEqual(["SP-2611256XPR5WTB"]);
    expect((await call<Sales>("sales.invoices", { channel: "shopee" })).total).toBe(2);
    expect((await call<Sales>("sales.invoices", { q: "asih" })).rows.map((r) => r.number)).toEqual(["SP-2611256XPR5WTB"]);
    const tagged = await call<Sales>("sales.invoices", { tag_id: "00000000-0000-0000-0000-000000000000" });
    expect(tagged.total).toBe(0);
    expect(tagged.stats).toMatchObject({ unpaid_count: 1, unpaid_amount: 1_000_000, overdue_count: 0, received_count: 1, received_amount: 565_000 });
  });
});

describe("products, cash accounts and pending assets, as in Jurnal", () => {
  let accountant: string;
  beforeAll(async () => {
    accountant = await createMember(db, "akuntan2@example.test", "accountant");
  });

  it("a product keeps its category and minimum stock when only its cost changes", async () => {
    const product = (await one<{ id: string }>(db, "select id from public.fin_products where sku = 'OMC-90-001'")).id;
    const current = await call<Record<string, unknown>>("products.get", { id: product });
    await write("product.save", { ...current, id: product, category: "Kapsul", min_stock: 25, components: [] }, accountant);
    await write("product.set_cost", { id: product, unit_cost: 97_000 }, accountant);
    type Row = { product_id: string; category: string; min_stock: number; unit_cost: number; qty: number };
    const row = (await call<Row[]>("products.list", {})).find((r) => r.product_id === product)!;
    expect(row).toMatchObject({ category: "Kapsul", min_stock: 25, unit_cost: 97_000 });
  });

  it("lists cash and bank accounts with their balance", async () => {
    type Acc = { code: string; balance: number; statement_balance: number | null; category: string };
    const accounts = await call<Acc[]>("cash.accounts", {});
    expect(accounts.every((a) => a.category === "cash_bank" || a.category === "credit_card")).toBe(true);
    expect(accounts.find((a) => a.code === "11.02.04")).toMatchObject({ balance: 9_700_000, statement_balance: null });
  });

  it("a purchase booked to a fixed-asset account waits until an asset is registered for it", async () => {
    const machine = (await one<{ id: string }>(db, "select id from public.fin_accounts where category = 'fixed_asset' order by code limit 1")).id;
    await rpc(db, "fin_save_document", json({
      doc_type: "purchase_invoice", date: day(-6), due_date: day(10),
      contact_id: (await one<{ id: string }>(db, "select id from public.fin_contacts where name = 'Tani Makmur'")).id,
      lines: [{ account_id: machine, description: "Mesin pengering", qty: 1, unit_price: 12_000_000 }],
    }));
    type Pending = { name: string; cost: number; account_id: string; date: string };
    const pending = await call<Pending[]>("assets.pending", {});
    expect(pending).toEqual([expect.objectContaining({ name: "Mesin pengering", cost: 12_000_000, account_id: machine })]);
    const accum = (await one<{ id: string }>(db, "select id from public.fin_accounts where category = 'accumulated_depreciation' order by code limit 1")).id;
    const expense = (await one<{ id: string }>(db, "select id from public.fin_accounts where category = 'expense' order by code limit 1")).id;
    await rpc(db, "fin_save_fixed_asset", json({
      name: "Mesin pengering", asset_account_id: machine, accum_account_id: accum, expense_account_id: expense,
      acquired_date: day(-6), cost: 12_000_000, useful_life_months: 48,
    }));
    expect(await call<Pending[]>("assets.pending", {})).toEqual([]);
  });
});

describe("the books are set up as in Mekari Jurnal", () => {
  it("has Jurnal's chart of accounts and archives the old one", async () => {
    const counts = await one<{ active: string; archived_old: string }>(db, `
      select count(*) filter (where is_active and code like '__.__.__' or code = '8-80003') as active,
             count(*) filter (where not is_active and code ~ '^[1-7]-[0-9]{5}$') as archived_old
        from public.fin_accounts`);
    expect(Number(counts.active)).toBe(415);
    expect(Number(counts.archived_old)).toBeGreaterThan(60);
  });

  it("maps every automatic posting to the account Jurnal's account mapping names", async () => {
    type Link = { key: string; account_code: string };
    const links = await call<Link[]>("links.list", {});
    const code = (key: string) => links.find((l) => l.key === key)?.account_code;
    expect({
      sales: code("sales"), sales_shipping: code("sales_shipping"), vat_out: code("vat_out"), vat_in: code("vat_in"),
      cogs: code("cogs"), ar: code("ar"), ap: code("ap"), inventory: code("inventory"),
      inventory_adjustment: code("inventory_adjustment"), opening_equity: code("opening_equity"),
    }).toEqual({
      sales: "41.01.01", sales_shipping: "71.02.04", vat_out: "22.01.01", vat_in: "14.02.01",
      cogs: "51.01.01", ar: "12.01.00", ap: "21.01.00", inventory: "13.06.01",
      inventory_adjustment: "81.02.04", opening_equity: "31.02.05",
    });
  });

  it("posts each channel where the omnichannel integration posts it in Jurnal, under Jurnal's tag", async () => {
    const rows = await rows_(`
      select c.channel, r.code as receivable, f.code as fee, t.name as tag
        from public.fin_channels c
        join public.fin_accounts r on r.id = c.receivable_account_id
        join public.fin_accounts f on f.id = c.fee_account_id
        left join public.fin_tags t on t.id = c.tag_id
       where c.channel in ('shopee', 'tiktok_shop', 'shopify', 'manual:CS')
       order by c.channel`);
    expect(rows).toEqual([
      { channel: "manual:CS", receivable: "15.00.01", fee: "62.07.01", tag: "Consignment" },
      { channel: "shopee", receivable: "11.00.11", fee: "51.03.03", tag: "Shopee" },
      { channel: "shopify", receivable: "11.00.13", fee: "51.03.02", tag: "Website" },
      { channel: "tiktok_shop", receivable: "11.00.12", fee: "51.03.04", tag: "Tokopedia" },
    ]);
  });

  it("counts money in a pooling account as cash, not as a receivable", async () => {
    type Item = { source: string; label: string };
    const open = await call<Item[]>("reports.aging_detail", { kind: "receivable", as_of: day(0) });
    expect(open.some((i) => i.source === "channel" && i.label === "Shopee")).toBe(false);
  });
});

async function rows_(sql: string) {
  return (await db.query(sql)).rows;
}

describe("one clock, UTC+8, as the omnichannel invoices", () => {
  it("dates an order placed at 23:30 WIB on the next day, as its invoice is", async () => {
    // 16:30 UTC = 23:30 WIB = 00:30 the next day in UTC+8 (Bali, and the marketplaces' seller centres).
    const placed = new Date(Date.now() - 3 * 86_400_000).toISOString().slice(0, 10);
    await putOrder(db, {
      channel: "shopee", id: "SP-LATE-NIGHT", createdAt: `${placed}T16:30:00Z`, stage: "completed",
      buyer: "pembeli malam", lines: [{ sku: "OMC-90-001", qty: 1, unitPrice: 525_000 }],
    });
    await db.exec("update public.orders set updated_at = updated_at - interval '1 hour' where id = 'SP-LATE-NIGHT'");
    await rpc(db, "fin_sync_channel_sales", 500);
    const posting = await one<{ order_date: string }>(db,
      "select order_date::text from public.fin_order_postings where order_id = 'SP-LATE-NIGHT'");
    const next = new Date(Date.parse(`${placed}T00:00:00Z`) + 86_400_000).toISOString().slice(0, 10);
    expect(posting.order_date).toBe(next);
  });
});

describe("channel orders read as Jurnal's invoices", () => {
  it("writes the order code omnichannel sent as reference_no", async () => {
    const code = async (channel: string, id: string, payload: object) =>
      (await one<{ c: string }>(db, "select public.fin__order_code($1, $2, $3::jsonb) as c", [channel, id, JSON.stringify(payload)])).c;
    expect(await code("shopify", "#14429", { gateways: ["xendit_invoice"] })).toBe("WA-14429");
    expect(await code("shopify", "#14430", { gateways: ["Shopify Payments"] })).toBe("WX-14430");
    expect(await code("shopify", "#14431", { gateways: [] })).toBe("SHF-14431");
    expect(await code("shopee", "2611014S3022QD", {})).toBe("SP-2611014S3022QD");
    expect(await code("tokopedia", "5874", {})).toBe("TP-5874");
    expect(await code("tiktok_shop", "5874", {})).toBe("TT-5874");
    expect(await code("manual", "CS-031", {})).toBe("CS-031");
  });

  it("leaves a consignment order unpaid until its payout, and a marketplace order paid", async () => {
    const placed = `${new Date(Date.now() - 2 * 86_400_000).toISOString().slice(0, 10)}T05:00:00Z`;
    await putOrder(db, {
      channel: "manual", id: "CS-INV-1", createdAt: placed, stage: "completed", source: "CS", customer: "Toko Uji",
      lines: [{ sku: "OMC-90-001", qty: 2, unitPrice: 300_000 }],
    });
    await putOrder(db, {
      channel: "shopee", id: "SP-INV-1", createdAt: placed, stage: "completed", buyer: "pembeli",
      lines: [{ sku: "OMC-90-001", qty: 1, unitPrice: 525_000 }],
    });
    await db.exec("update public.orders set updated_at = updated_at - interval '1 hour' where id in ('CS-INV-1', 'SP-INV-1')");
    await rpc(db, "fin_sync_channel_sales", 500);
    const list = await rpc<{ rows: { id: string; status: string; balance_due: number; ref: string }[] }>(
      db, "fin_sales_invoices", JSON.stringify({ q: "INV-1" }));
    const cs = list.rows.find((r) => r.id === "manual:CS-INV-1")!;
    const sp = list.rows.find((r) => r.id === "shopee:SP-INV-1")!;
    expect([cs.status, Number(cs.balance_due), cs.ref]).toEqual(["open", 600_000, "CS-INV-1"]);
    expect([sp.status, Number(sp.balance_due), sp.ref]).toEqual(["paid", 0, "SP-SP-INV-1"]);
    const order = await rpc<{ open: boolean; code: string; tag: string | null }>(db, "fin_channel_order", "manual", "CS-INV-1");
    expect(order.open).toBe(true);
    expect(order.code).toBe("CS-INV-1");
    expect((order as unknown as { payments: unknown[] }).payments).toEqual([]);
    const sale = await rpc<{ memo: string; payments: { kind: string; deposit_code: string; amount: number }[] }>(
      db, "fin_channel_order", "shopee", "SP-INV-1");
    expect(sale.memo).toBe("Shopee SP-SP-INV-1");
    expect(sale.payments.map((pm) => [pm.kind, pm.deposit_code, Number(pm.amount)])).toEqual([["deposit", "11.00.11", 525_000]]);
  });
});

describe("journal entries as Jurnal's form", () => {
  it("takes its own transaction number and tags, and refuses a number already used", async () => {
    const accountant = await createMember(db, "jurnal-umum@example.test", "accountant");
    const tag = await write<string>("tag.save", { name: "Test JE" }, accountant);
    const bank = await accountId(db, "11.02.04");
    const fee = await accountId(db, "62.07.01");
    const lines = [{ account_id: fee, debit: 2_500 }, { account_id: bank, credit: 2_500 }];
    const id = await write<string>("journal.save", { entry_no: "BCA-TEST-001", date: "2026-11-30", memo: "Biaya admin", tag_ids: [tag], lines }, accountant);
    const entry = await call<{ entry_no: string; tags: { name: string }[] }>("journal.get", { id });
    expect(entry.entry_no).toBe("BCA-TEST-001");
    expect(entry.tags.map((t) => t.name)).toEqual(["Test JE"]);
    await expect(write("journal.save", { entry_no: "BCA-TEST-001", date: "2026-11-30", lines }, accountant)).rejects.toThrow(/already used/);
    const auto = await write<string>("journal.save", { entry_no: "", date: "2026-11-30", lines }, accountant);
    expect((await call<{ entry_no: string }>("journal.get", { id: auto })).entry_no).toMatch(/^JE-/);
    // Saving without tag_ids keeps the tags it has.
    await write("journal.save", { id, date: "2026-11-30", memo: "Biaya admin bank", lines }, accountant);
    expect((await call<{ tags: unknown[] }>("journal.get", { id })).tags).toHaveLength(1);
  });
});
