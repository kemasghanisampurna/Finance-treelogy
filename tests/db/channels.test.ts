import { beforeAll, describe, expect, it } from "vitest";
import { accountId, asUser, balance, createDb, createMember, one, putOrder, rows, rpc, type Db } from "./harness";

let db: Db;

function day(offset: number): string {
  return new Date(Date.now() + 8 * 3600_000 + offset * 86_400_000).toISOString().slice(0, 10);
}
/** Early afternoon (13:00 UTC+8) on that day. */
const at = (offset: number) => `${day(offset)}T05:00:00Z`;
const json = (value: unknown) => JSON.stringify(value);

type Sync = { processed: number; posted: number; updated: number; reversed: number; unchanged: number; skipped: number; remaining: number; caught_up: boolean };
const sync = (limit = 250) => rpc<Sync>(db, "fin_sync_channel_sales", limit);

async function posting(channel: string, id: string) {
  const result = await rows<{
    state: string; gross: string; shipping: string; discount: string; cogs: string; entry_id: string | null; revision: number;
    posted_date: string; settlement_id: string | null; channel_key: string; uncosted_lines: number; contact_id: string;
  }>(db, "select *, posted_date::text as posted_date from public.fin_order_postings where channel = $1 and order_id = $2", [channel, id]);
  return result[0];
}

async function entry(id: string | null) {
  return one<{ entry_no: string; status: string; date: string; source_ref: string }>(
    db, "select entry_no, status, date::text, source_ref from public.fin_journal_entries where id = $1", [id]);
}

beforeAll(async () => {
  db = await createDb();
  await rpc(db, "fin_save_settings", json({ books_start_date: day(-40) }));

  await putOrder(db, {
    channel: "shopee", id: "S1", createdAt: at(-30), stage: "completed", total: 950_000,
    lines: [{ sku: "OMC-90-001", qty: 2, unitPrice: 565_000, unitDiscount: 65_000 }],
  });
  await putOrder(db, {
    channel: "shopify", id: "#W1", createdAt: at(-29), stage: "to_ship", shipping: 20_000,
    lines: [{ sku: "OMO-30-001", qty: 1, unitPrice: 585_000 }],
  });
  await putOrder(db, {
    channel: "tokopedia", id: "T1", createdAt: at(-28), stage: "cancelled",
    lines: [{ sku: "OMC-90-001", qty: 1, unitPrice: 565_000 }],
  });
  await putOrder(db, {
    channel: "shopee", id: "S-OLD", createdAt: at(-50), stage: "completed",
    lines: [{ sku: "OMC-90-001", qty: 1, unitPrice: 565_000 }],
  });
  await putOrder(db, {
    channel: "shopee", id: "S-UNPAID", createdAt: at(-2), stage: "unpaid",
    lines: [{ sku: "OMC-90-001", qty: 1, unitPrice: 565_000 }],
  });
  await putOrder(db, {
    channel: "manual", id: "CS-001", createdAt: at(-27), stage: "completed", source: "CS", customer: "Toko  Sehat Alami",
    lines: [{ sku: "OMC-180-001", qty: 10, unitPrice: 900_000, unitDiscount: 100_000 }],
  });
  await putOrder(db, {
    channel: "manual", id: "RS-001", createdAt: at(-26), stage: "to_ship", source: "RS", customer: "Bu Rina",
    lines: [{ sku: "OMC-90-001", qty: 1, unitPrice: 0 }],
  });
  await putOrder(db, {
    channel: "tiktok_shop", id: "TT1", createdAt: at(-25), stage: "delivered",
    lines: [
      { sku: "Inside-Out-Protocol", qty: 1, unitPrice: 1_150_000, unitDiscount: 150_000 },
      { sku: "Mystery-Gift", qty: 1, unitPrice: 1_000_000, unitDiscount: 1_000_000 },
      { sku: "SKU-BARU-XYZ", qty: 1, unitPrice: 50_000, name: "Produk Baru" },
    ],
  });
});

describe("omnichannel sales sync", () => {
  it("books paid orders at seller price and skips the rest", async () => {
    const result = await sync();
    expect(result).toMatchObject({ processed: 8, posted: 5, skipped: 3, remaining: 0, caught_up: true });

    // Shopee: 2 × (565,000 − 65,000) = 1,000,000 — not the 950,000 the buyer paid after a platform voucher.
    expect(await balance(db, "11.00.11")).toBe(1_000_000);
    // Website: goods 585,000 + shipping 20,000 kept by the seller.
    expect(await balance(db, "11.00.13")).toBe(605_000);
    expect(await balance(db, "71.02.04")).toBe(-20_000);
    // Tokopedia and TikTok Shop share one receivable.
    expect(await balance(db, "11.00.12")).toBe(1_050_000);
    // Consignment goes to its own receivable.
    expect(await balance(db, "15.00.01")).toBe(8_000_000);
    // Marketplace and typed-in discounts are not Treelogy's cost: those sales are booked net.
    expect(await balance(db, "41.01.01")).toBe(-(1_000_000 + 585_000 + 1_050_000 + 8_000_000));
    expect(await balance(db, "41.02.01")).toBe(0);
    expect(Number((await posting("shopee", "S1")).discount)).toBe(0);

    expect(await posting("tokopedia", "T1")).toBeUndefined();
    expect(await posting("shopee", "S-OLD")).toBeUndefined();
    expect(await posting("shopee", "S-UNPAID")).toBeUndefined();
  });

  it("is idempotent", async () => {
    const before = await one<{ n: string }>(db, "select count(*) as n from public.fin_journal_entries");
    expect(await sync()).toMatchObject({ posted: 0, updated: 0, reversed: 0 });
    const after = await one<{ n: string }>(db, "select count(*) as n from public.fin_journal_entries");
    expect(after.n).toBe(before.n);
  });

  it("puts a typed-in sale on its customer and creates the contact once", async () => {
    const p = await posting("manual", "CS-001");
    expect(p.channel_key).toBe("manual:CS");
    const c = await one<{ name: string; is_customer: boolean }>(
      db, "select name, is_customer from public.fin_contacts where id = $1", [p.contact_id]);
    expect(c).toEqual({ name: "Toko Sehat Alami", is_customer: true });
    await putOrder(db, {
      channel: "manual", id: "CS-002", createdAt: at(-20), stage: "completed", source: "CS", customer: "toko sehat alami",
      lines: [{ sku: "OMC-180-001", qty: 1, unitPrice: 900_000 }],
    });
    await sync();
    expect((await posting("manual", "CS-002")).contact_id).toBe(p.contact_id);
    expect(Number((await one<{ n: string }>(db,
      "select count(*) as n from public.fin_contacts where lower(name) = 'toko sehat alami'")).n)).toBe(1);
  });

  it("adds unknown SKUs to the product list and flags sales without a cost", async () => {
    const created = await one<{ name: string; kind: string }>(
      db, "select name, kind from public.fin_products where sku = 'SKU-BARU-XYZ'");
    expect(created).toEqual({ name: "Produk Baru", kind: "goods" });
    expect((await posting("tiktok_shop", "TT1")).uncosted_lines).toBe(3);
    expect(await balance(db, "51.01.01")).toBe(0);
  });

  it("books cost of goods once unit costs are known, per component and per purpose", async () => {
    await db.exec(`
      update public.fin_products set unit_cost = 100000 where sku = 'OMC-90-001';
      update public.fin_products set unit_cost = 180000 where sku = 'OMC-180-001';
      update public.fin_products set unit_cost = 80000 where sku = 'OMO-30-001';
      update public.fin_products set unit_cost = 15000 where sku = 'Mystery-Gift';
    `);
    const started = (await one<{ t: string }>(db, "select clock_timestamp()::text as t")).t;
    let result = await rpc<{ remaining: number }>(db, "fin_recost_channel_sales", day(-40), started, 3);
    expect(result.remaining).toBeGreaterThan(0);
    while (result.remaining > 0) {
      result = await rpc<{ remaining: number }>(db, "fin_recost_channel_sales", day(-40), started, 3);
    }

    // As in Jurnal, products carry no account of their own and channels no COGS account, so
    // everything that left the shelf is in COGS (51.01.01): S1 2×100k, W1 80k, CS-001 10×180k,
    // CS-002 180k, TT1 bundle 100k+80k, the free gift 15k and the resend 100k.
    expect(await balance(db, "51.01.01")).toBe(200_000 + 80_000 + 1_800_000 + 180_000 + 180_000 + 15_000 + 100_000);
    // The resend earns nothing.
    const resend = await posting("manual", "RS-001");
    expect(Number(resend.gross)).toBe(0);
    expect(Number(resend.cogs)).toBe(100_000);

    expect(await balance(db, "13.06.01")).toBe(-(200_000 + 80_000 + 1_800_000 + 180_000 + 180_000 + 15_000 + 100_000));
    const stock = await one<{ qty: string }>(db, "select qty from public.fin_inventory_summary(null) where sku = 'OMC-90-001'");
    expect(Number(stock.qty)).toBe(-(2 + 1 + 1));
    expect((await posting("tiktok_shop", "TT1")).uncosted_lines).toBe(1);
  });

  it("rewrites the same entry when an open-period order changes", async () => {
    const before = await posting("shopify", "#W1");
    const entryBefore = await entry(before.entry_id);
    await putOrder(db, {
      channel: "shopify", id: "#W1", createdAt: at(-29), stage: "shipping", shipping: 20_000,
      lines: [{ sku: "OMO-30-001", qty: 2, unitPrice: 585_000 }],
    });
    expect(await sync()).toMatchObject({ updated: 1 });
    const after = await posting("shopify", "#W1");
    expect(after.entry_id).toBe(before.entry_id);
    expect((await entry(after.entry_id)).entry_no).toBe(entryBefore.entry_no);
    expect(Number(after.gross)).toBe(1_190_000);
    expect(await balance(db, "11.00.13")).toBe(1_190_000);
  });

  it("takes a cancelled order back out, and brings it back if it is reinstated", async () => {
    const before = await posting("shopee", "S1");
    await putOrder(db, {
      channel: "shopee", id: "S1", createdAt: at(-30), stage: "cancelled",
      lines: [{ sku: "OMC-90-001", qty: 2, unitPrice: 565_000, unitDiscount: 65_000 }],
    });
    expect(await sync()).toMatchObject({ reversed: 1 });
    expect((await posting("shopee", "S1")).state).toBe("reversed");
    expect((await entry(before.entry_id)).status).toBe("void");
    expect(await balance(db, "11.00.11")).toBe(0);
    const stock = await one<{ qty: string }>(db, "select qty from public.fin_inventory_summary(null) where sku = 'OMC-90-001'");
    expect(Number(stock.qty)).toBe(-2);

    await putOrder(db, {
      channel: "shopee", id: "S1", createdAt: at(-30), stage: "completed",
      lines: [{ sku: "OMC-90-001", qty: 2, unitPrice: 565_000, unitDiscount: 65_000 }],
    });
    await sync();
    const again = await posting("shopee", "S1");
    expect(again.state).toBe("posted");
    expect(again.entry_id).toBe(before.entry_id);
    expect((await entry(again.entry_id)).status).toBe("posted");
    expect(await balance(db, "11.00.11")).toBe(1_000_000);
  });

  it("never rewrites a closed period: a late change is reversed and rebooked today", async () => {
    await rpc(db, "fin_set_lock_date", day(-10));
    const before = await posting("shopee", "S1");
    const revenueBefore = await balance(db, "41.01.01");
    await putOrder(db, {
      channel: "shopee", id: "S1", createdAt: at(-30), stage: "completed",
      lines: [{ sku: "OMC-90-001", qty: 1, unitPrice: 565_000, unitDiscount: 65_000 }],
    });
    await sync();
    const after = await posting("shopee", "S1");
    expect(after.entry_id).not.toBe(before.entry_id);
    expect(after.revision).toBe(before.revision + 1);
    // The original entry is untouched; its reversal and the new booking sit in the open period.
    const original = await entry(before.entry_id);
    expect(original).toMatchObject({ status: "posted", date: day(-30) });
    const reversal = await one<{ date: string }>(db,
      "select date::text from public.fin_journal_entries where source_ref = $1", [original.source_ref + "#rev"]);
    expect(reversal.date).toBe(day(0));
    expect((await entry(after.entry_id)).date).toBe(day(0));
    expect(await balance(db, "11.00.11")).toBe(500_000);
    expect((await balance(db, "41.01.01")) - revenueBefore).toBe(500_000);

    // A cancellation in a closed period is a reversal too, never a void.
    await putOrder(db, {
      channel: "manual", id: "CS-002", createdAt: at(-20), stage: "cancelled", source: "CS", customer: "toko sehat alami",
      lines: [{ sku: "OMC-180-001", qty: 1, unitPrice: 900_000 }],
    });
    const cs2 = await posting("manual", "CS-002");
    await sync();
    expect((await entry(cs2.entry_id)).status).toBe("posted");
    expect(await balance(db, "15.00.01")).toBe(8_000_000);

    // An order that arrives late for a closed period is booked on the first open day.
    await putOrder(db, {
      channel: "shopee", id: "S-LATE", createdAt: at(-15), stage: "completed",
      lines: [{ sku: "OMC-90-001", qty: 1, unitPrice: 500_000 }],
    });
    await sync();
    expect((await posting("shopee", "S-LATE")).posted_date).toBe(day(-9));
    await rpc(db, "fin_set_lock_date", null);
  });

  it("reverses an order that disappears upstream", async () => {
    await db.query("delete from public.orders where channel = 'shopee' and id = 'S-LATE'");
    expect(await sync()).toMatchObject({ reversed: 1 });
    expect((await posting("shopee", "S-LATE")).state).toBe("reversed");
    expect(await balance(db, "11.00.11")).toBe(500_000);
  });

  it("re-evaluates every order when the start of the books moves", async () => {
    await rpc(db, "fin_save_settings", json({ books_start_date: day(-60) }));
    await sync();
    expect((await posting("shopee", "S-OLD")).state).toBe("posted");
    await rpc(db, "fin_save_settings", json({ books_start_date: day(-40) }));
    await sync();
    expect((await posting("shopee", "S-OLD")).state).toBe("reversed");
  });

  it("catches up in batches without skipping or repeating an order", async () => {
    await rpc(db, "fin_save_settings", json({ books_start_date: day(-41) }));
    let total = 0;
    let result = await sync(2);
    total += result.processed;
    expect(result.caught_up).toBe(false);
    expect(result.remaining).toBeGreaterThan(0);
    for (let i = 0; i < 20 && !result.caught_up; i += 1) {
      result = await sync(2);
      total += result.processed;
    }
    expect(result.caught_up).toBe(true);
    const orders = await one<{ n: string }>(db, "select count(*) as n from public.orders");
    expect(total).toBe(Number(orders.n));
    await rpc(db, "fin_save_settings", json({ books_start_date: day(-40) }));
    await sync();
  });

  it("re-reads nothing once orders have settled, and still sees a later change", async () => {
    // Nothing has been touched for an hour: every order is past the late-commit window.
    await db.exec("update public.orders set updated_at = updated_at - interval '1 hour'");
    await sync();
    expect(await sync()).toMatchObject({ processed: 0, caught_up: true, remaining: 0 });

    await putOrder(db, {
      channel: "shopify", id: "#W2", createdAt: at(-3), stage: "to_ship",
      lines: [{ sku: "OMO-30-001", qty: 1, unitPrice: 585_000 }],
    });
    // Fresh rows are read now and once more next time, in case their transaction committed late.
    expect(await sync()).toMatchObject({ processed: 1, posted: 1 });
    expect(await sync()).toMatchObject({ processed: 1, unchanged: 1 });
    await db.query("delete from public.orders where id = '#W2'");
    await sync();
  });

  it("adds PPN keluaran out of the tax-inclusive price once the company is PKP", async () => {
    const tax = (await one<{ id: string }>(db, "select id from public.fin_taxes where name = 'PPN 11%'")).id;
    await rpc(db, "fin_save_settings", json({ is_pkp: true, channel_tax_id: tax }));
    await sync();
    const w1 = await one<{ tax: string; gross: string }>(db,
      "select tax, gross from public.fin_order_postings where channel = 'shopify' and order_id = '#W1'");
    // 1,170,000 goods include 11% PPN → 115,946; shipping carries none.
    expect(Number(w1.tax)).toBe(115_946);
    expect(Number(w1.gross)).toBe(1_190_000);
    expect(await balance(db, "22.01.01")).toBeLessThan(0);
    await rpc(db, "fin_save_settings", json({ is_pkp: false }));
    await sync();
    expect(await balance(db, "22.01.01")).toBe(0);
  });
});

describe("Shopify discounts", () => {
  it("books a Shopify discount to Sales Discount, ex-VAT when PKP, and only Shopify's", async () => {
    await putOrder(db, {
      channel: "shopify", id: "#W-DISC", createdAt: at(-5), stage: "to_ship",
      lines: [{ sku: "OMC-180-001", qty: 2, unitPrice: 1_145_000, unitDiscount: 171_750 }],
    });
    const sales = await balance(db, "41.01.01");
    await sync();
    const p = await posting("shopify", "#W-DISC");
    // The receivable is what the buyer pays; Sales at list price; the code's 343,500 is a cost.
    expect(Number(p.gross)).toBe(2_290_000 - 343_500);
    expect(Number(p.discount)).toBe(343_500);
    expect(await balance(db, "41.02.01")).toBe(343_500);
    expect((await balance(db, "41.01.01")) - sales).toBe(-2_290_000);

    const tax = (await one<{ id: string }>(db, "select id from public.fin_taxes where name = 'PPN 11%'")).id;
    await rpc(db, "fin_save_settings", json({ is_pkp: true, channel_tax_id: tax }));
    await sync();
    // 343,500 includes 11% PPN → 309,459.46 ex-VAT.
    expect(Number((await posting("shopify", "#W-DISC")).discount)).toBe(309_459.46);
    await rpc(db, "fin_save_settings", json({ is_pkp: false }));

    await putOrder(db, {
      channel: "shopify", id: "#W-DISC", createdAt: at(-5), stage: "cancelled",
      lines: [{ sku: "OMC-180-001", qty: 2, unitPrice: 1_145_000, unitDiscount: 171_750 }],
    });
    await sync();
    expect(await balance(db, "41.02.01")).toBe(0);
  });
});

describe("channel payouts", () => {
  it("clears the receivable into the bank and books what the marketplace kept", async () => {
    const bank = await accountId(db, "11.02.04");
    const id = await rpc<string>(db, "fin_save_settlement", json({
      channel: "shopee", date: day(-1), cash_account_id: bank, net_amount: 440_000,
      fees: [
        { account_id: await accountId(db, "51.03.03"), description: "Komisi", amount: 45_000 },
        { account_id: await accountId(db, "61.01.04"), description: "Gratis ongkir XTRA", amount: 15_000 },
      ],
      mark_through: day(0), reference: "Saldo penjual 26 Nov",
    }));
    const s = await one<{ gross_amount: string; fee_total: string; net_amount: string; settle_no: string }>(
      db, "select * from public.fin_settlements where id = $1", [id]);
    expect(s).toMatchObject({ settle_no: "SET-00001" });
    expect(Number(s.gross_amount)).toBe(500_000);
    expect(Number(s.net_amount)).toBe(440_000);
    expect(await balance(db, "11.00.11")).toBe(0);
    expect(await balance(db, "11.02.04")).toBe(440_000);
    expect(await balance(db, "51.03.03")).toBe(45_000);
    expect(await balance(db, "61.01.04")).toBe(15_000);
    expect((await posting("shopee", "S1")).settlement_id).toBe(id);

    await rpc(db, "fin_void_settlement", id, "salah input");
    expect(await balance(db, "11.00.11")).toBe(500_000);
    expect(await balance(db, "11.02.04")).toBe(0);
    expect((await posting("shopee", "S1")).settlement_id).toBeNull();
  });

  it("credits the customer when a typed-in sale is paid", async () => {
    const bank = await accountId(db, "11.02.04");
    const p = await posting("manual", "CS-001");
    await rpc(db, "fin_save_settlement", json({
      channel: "manual:CS", date: day(-1), cash_account_id: bank, net_amount: 8_000_000,
      orders: [{ channel: "manual", order_id: "CS-001" }],
    }));
    const credit = await one<{ contact_id: string; credit: string }>(db,
      `select l.contact_id, l.credit from public.fin_journal_lines l
         join public.fin_journal_entries e on e.id = l.entry_id
        where e.source = 'settlement' and e.status = 'posted' and l.credit > 0`);
    expect(credit.contact_id).toBe(p.contact_id);
    expect(Number(credit.credit)).toBe(8_000_000);
    expect(await balance(db, "15.00.01")).toBe(0);

    const aging = await rows<{ contact_name: string }>(db, "select * from public.fin_aging_summary('receivable', $1)", [day(0)]);
    expect(aging.some((r) => r.contact_name === "Toko Sehat Alami")).toBe(false);
    // …but it was still owed the day before the money arrived.
    const earlier = await rows<{ contact_name: string; total: string }>(
      db, "select * from public.fin_aging_summary('receivable', $1)", [day(-2)]);
    expect(Number(earlier.find((r) => r.contact_name === "Toko Sehat Alami")!.total)).toBe(8_000_000);
  });

  it("rejects a payout with nothing in it or a fee without an account", async () => {
    const bank = await accountId(db, "11.02.04");
    await expect(rpc(db, "fin_save_settlement", json({
      channel: "shopee", date: day(-1), cash_account_id: bank, net_amount: 0,
    }))).rejects.toThrow(/Enter the funds received/);
    await expect(rpc(db, "fin_save_settlement", json({
      channel: "shopee", date: day(-1), cash_account_id: bank, net_amount: 10, fees: [{ amount: 5 }],
    }))).rejects.toThrow(/deduction needs an account/);
  });
});

describe("reading channel sales", () => {
  it("lists orders with their ledger state for members, without exposing the raw payload", async () => {
    const viewer = await createMember(db, "lihat@example.test", "viewer");
    await asUser(db, viewer, async () => {
      const list = await rpc<{ total: number; rows: Record<string, unknown>[]; summary: Record<string, number> }>(
        db, "fin_channel_orders", json({ from: day(-45), to: day(0) }));
      expect(list.total).toBeGreaterThanOrEqual(8);
      expect(list.rows[0]).not.toHaveProperty("payload");
      const unsettled = await rpc<{ rows: { id: string }[] }>(
        db, "fin_channel_orders", json({ from: day(-45), to: day(0), state: "unsettled", channel_key: "shopee" }));
      expect(unsettled.rows.map((r) => r.id)).toEqual(["S1"]);
      const detail = await rpc<{ lines: unknown[]; posting: { state: string } }>(db, "fin_channel_order", "tiktok_shop", "TT1");
      expect(detail.lines).toHaveLength(3);
      expect(detail.posting.state).toBe("posted");
      // Reading the omnichannel table itself stays off limits.
      await expect(rows(db, "select * from public.orders")).rejects.toThrow(/permission denied/);
      // And a viewer cannot trigger a sync.
      await expect(sync()).rejects.toThrow(/not allowed/);
    });
  });

  it("reports sales by channel and by product", async () => {
    const byChannel = await rows<{ channel: string; gross: string; cogs: string; orders: string }>(
      db, "select * from public.fin_sales_by_channel($1, $2)", [day(-45), day(0)]);
    const web = byChannel.find((c) => c.channel === "shopify")!;
    expect(Number(web.gross)).toBe(1_190_000);
    expect(Number(web.cogs)).toBe(160_000);
    const byProduct = await rpc<{ sku: string; qty: number; revenue: number }[]>(db, "fin_sales_by_product", day(-45), day(0));
    const caps = byProduct.find((p) => p.sku === "OMC-180-001")!;
    expect(Number(caps.qty)).toBe(10);
    expect(Number(caps.revenue)).toBe(8_000_000);
    // The resend moved a unit but earned nothing.
    const balances = await rpc<{ channel: string; open_gross: number }[]>(db, "fin_channel_balances");
    expect(Number(balances.find((b) => b.channel === "shopee")!.open_gross)).toBe(500_000);
  });

  it("still balances after everything above", async () => {
    const tb = await one<{ net: string }>(db, "select sum(closing) as net from public.fin_account_balances(null, null)");
    expect(Number(tb.net)).toBe(0);
    const orphans = await rows(db,
      `select e.entry_no from public.fin_journal_entries e
        where (select coalesce(sum(debit), 0) from public.fin_journal_lines l where l.entry_id = e.id)
           <> (select coalesce(sum(credit), 0) from public.fin_journal_lines l where l.entry_id = e.id)`);
    expect(orphans).toEqual([]);
  });
});
