/**
 * Jurnal's other purchase documents: request → quote → order → invoice, and the
 * join invoice over several open invoices. None of them but the invoice books.
 */
import { beforeAll, describe, expect, it } from "vitest";

import { accountId, createDb, one, rows, rpc, type Db } from "./harness";

let db: Db;
let vendor: string;
let other: string;
let bank: string;
const json = (value: unknown) => JSON.stringify(value);
const day = (offset: number) => new Date(Date.now() + 8 * 3600_000 + offset * 86_400_000).toISOString().slice(0, 10);

type Doc = { id: string; doc_type: string; doc_no: string; status: string; total: string; amount_paid: string; source_id: string | null; join_id: string | null; journal_entry_id: string | null };
const doc = (id: string) => one<Doc>(db, "select * from public.fin_documents where id = $1", [id]);
const entries = async () => Number((await one<{ n: string }>(db, "select count(*) as n from public.fin_journal_entries")).n);

beforeAll(async () => {
  db = await createDb();
  await rpc(db, "fin_save_settings", json({ books_start_date: day(-60) }));
  vendor = await rpc<string>(db, "fin_save_contact", json({ name: "Tani Makmur", is_supplier: true }));
  other = await rpc<string>(db, "fin_save_contact", json({ name: "Kebun Lain", is_supplier: true }));
  bank = await accountId(db, "11.02.04");
});

describe("request, quote and order", () => {
  let request: string;
  let quote: string;
  let order: string;

  it("saves a request with requester, urgency and quantities, and books nothing", async () => {
    const before = await entries();
    await expect(rpc(db, "fin_save_purchase_doc", json({
      doc_type: "purchase_request", requester: "Ayu", email: "ayu@example.test", lines: [{ description: "Benih", qty: 5 }],
    }))).rejects.toThrow(/urgency/);
    request = await rpc<string>(db, "fin_save_purchase_doc", json({
      doc_type: "purchase_request", date: day(-5), due_date: day(5), requester: "Ayu", email: "ayu@example.test",
      urgency: "high", budget_year: 2027, lines: [{ description: "Benih kelor", qty: 50, unit: "kg" }, { description: "" }],
    }));
    const r = await one<{ doc_no: string; urgency: string; budget_year: number; requester: string; total: string; status: string }>(
      db, "select doc_no, urgency, budget_year, requester, total, status from public.fin_documents where id = $1", [request]);
    expect(r).toMatchObject({ doc_no: "PR-00001", urgency: "high", budget_year: 2027, requester: "Ayu", status: "open" });
    expect(Number(r.total)).toBe(0);
    const lines = await rows<{ qty: string; account_id: string | null }>(db, "select qty, account_id from public.fin_document_lines where document_id = $1", [request]);
    expect(lines).toHaveLength(1);
    expect(lines[0].account_id).toBeNull();
    expect(await entries()).toBe(before);
  });

  it("turns the request into a quote, which closes the request", async () => {
    await expect(rpc(db, "fin_save_purchase_doc", json({ doc_type: "purchase_quote", lines: [{ description: "x", qty: 1 }] })))
      .rejects.toThrow(/vendor/);
    quote = await rpc<string>(db, "fin_save_purchase_doc", json({
      doc_type: "purchase_quote", contact_id: vendor, date: day(-4), due_date: day(10), source_id: request,
      lines: [{ account_id: await accountId(db, "13.06.01"), description: "Benih kelor", qty: 50, unit_price: 40_000 }],
    }));
    expect(await doc(quote)).toMatchObject({ doc_no: "PQ-00001", status: "open", source_id: request, journal_entry_id: null });
    expect(Number((await doc(quote)).total)).toBe(2_000_000);
    expect((await doc(request)).status).toBe("closed");
    await expect(rpc(db, "fin_save_purchase_doc", json({
      id: request, doc_type: "purchase_request", requester: "Ayu", email: "ayu@example.test", urgency: "low", lines: [{ description: "y", qty: 1 }],
    }))).rejects.toThrow(/closed/);
  });

  it("keeps the vendor of the quote on the order made from it", async () => {
    const line = [{ account_id: await accountId(db, "13.06.01"), description: "Benih kelor", qty: 50, unit_price: 40_000 }];
    await expect(rpc(db, "fin_save_purchase_doc", json({ doc_type: "purchase_order", contact_id: other, source_id: quote, lines: line })))
      .rejects.toThrow(/same as on Purchase quote/);
    order = await rpc<string>(db, "fin_save_purchase_doc", json({
      doc_type: "purchase_order", contact_id: vendor, date: day(-3), due_date: day(27), term_name: "Net 30", source_id: quote, lines: line,
    }));
    expect(await doc(order)).toMatchObject({ doc_no: "PO-00001", status: "open", source_id: quote });
    expect((await doc(quote)).status).toBe("closed");
  });

  it("books only when the order becomes an invoice, and opens the order again if that invoice is voided", async () => {
    const before = await entries();
    const invoice = await rpc<string>(db, "fin_save_document", json({
      doc_type: "purchase_invoice", contact_id: vendor, date: day(-2), due_date: day(28),
      lines: [{ account_id: await accountId(db, "13.06.01"), description: "Benih kelor", qty: 50, unit_price: 40_000 }],
    }));
    await rpc(db, "fin_link_source", invoice, order);
    expect(await entries()).toBe(before + 1);
    expect((await doc(order)).status).toBe("closed");
    expect((await doc(invoice)).source_id).toBe(order);
    await expect(rpc(db, "fin_link_source", invoice, quote)).rejects.toThrow(/already made from another/);
    const fresh = await rpc<string>(db, "fin_save_purchase_doc", json({
      doc_type: "purchase_request", requester: "Budi", email: "budi@example.test", urgency: "low", lines: [{ description: "Karung", qty: 10 }],
    }));
    await expect(rpc(db, "fin_link_source", fresh, order)).rejects.toThrow(/cannot be made from/);

    await rpc(db, "fin_void_document", invoice, "salah");
    expect((await doc(order)).status).toBe("open");
  });
});

describe("join invoice", () => {
  const bill = async (amount: number, contact = vendor) => rpc<string>(db, "fin_save_document", json({
    doc_type: "purchase_invoice", contact_id: contact, date: day(-10), due_date: day(10),
    lines: [{ account_id: await accountId(db, "62.01.01"), description: "Jasa", qty: 1, unit_price: amount }],
  }));

  it("joins open invoices of one vendor and follows their payments", async () => {
    const a = await bill(1_000_000);
    const b = await bill(500_000);
    const foreign = await bill(300_000, other);
    await expect(rpc(db, "fin_save_join_invoice", json({ contact_id: vendor, due_date: day(20), invoice_ids: [a] })))
      .rejects.toThrow(/at least two/);
    await expect(rpc(db, "fin_save_join_invoice", json({ contact_id: vendor, due_date: day(20), invoice_ids: [a, foreign] })))
      .rejects.toThrow(/Only open purchase invoices/);

    const before = await entries();
    const join = await rpc<string>(db, "fin_save_join_invoice", json({ contact_id: vendor, date: day(0), due_date: day(20), invoice_ids: [a, b] }));
    expect(await entries()).toBe(before);
    expect(await doc(join)).toMatchObject({ doc_no: "JI-00001", status: "open", journal_entry_id: null });
    expect(Number((await doc(join)).total)).toBe(1_500_000);
    expect((await doc(a)).join_id).toBe(join);

    // An invoice already joined cannot go into a second join invoice.
    const c = await bill(200_000);
    await expect(rpc(db, "fin_save_join_invoice", json({ contact_id: vendor, due_date: day(20), invoice_ids: [a, c] })))
      .rejects.toThrow(/Only open purchase invoices/);

    // Paying one invoice moves the join invoice along.
    await rpc(db, "fin_save_payment", json({
      direction: "out", date: day(0), cash_account_id: bank, contact_id: vendor, allocations: [{ document_id: a, amount: 1_000_000 }],
    }));
    let j = await doc(join);
    expect(j.status).toBe("partial");
    expect(Number(j.amount_paid)).toBe(1_000_000);
    await rpc(db, "fin_save_payment", json({
      direction: "out", date: day(0), cash_account_id: bank, contact_id: vendor, allocations: [{ document_id: b, amount: 500_000 }],
    }));
    j = await doc(join);
    expect(j.status).toBe("paid");

    // Voiding the join invoice lets its invoices go.
    await rpc(db, "fin_void_document", join, "dobel");
    expect((await doc(a)).join_id).toBeNull();
    expect((await doc(join)).status).toBe("void");
  });
});
