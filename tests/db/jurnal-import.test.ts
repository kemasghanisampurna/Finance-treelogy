/**
 * Bringing Mekari Jurnal's history across (migration 22): every Jurnal
 * transaction lands as the Finance document it was, with Jurnal's exact lines,
 * and nothing Finance books itself from omnichannel is brought twice.
 */
import { beforeAll, describe, expect, it } from "vitest";
import { createDb, one, putOrder, rows, rpc, type Db } from "./harness";

let db: Db;
const json = (value: unknown) => JSON.stringify(value);

// [type, no, date, account, description, debit, credit]
type L = [string, string, string, string, string, number, number];
const LINES: L[] = [
  ["Opening Balance", "2", "2026-08-31", "11.02.04", "Opening Balance", 41_238_297.19, 0],
  ["Opening Balance", "2", "2026-08-31", "11.02.02", "Opening Balance", 127_545_256.5732, 0],
  ["Opening Balance", "2", "2026-08-31", "31.01.01", "Opening Balance", 0, 168_783_553.7632],
  // A September Shopee invoice and its deposit into the pooling account.
  ["Sales Invoice", "15001", "2026-09-02", "15.00.03", "Moringa Capsules - 90 caps; Memo: Shopee SP-OLD1", 545_000, 0],
  ["Sales Invoice", "15001", "2026-09-02", "41.01.01", "Moringa Capsules - 90 caps; Memo: Shopee SP-OLD1", 0, 525_000],
  ["Sales Invoice", "15001", "2026-09-02", "71.02.04", "Shipping fee. Moringa Capsules; Memo: Shopee SP-OLD1", 0, 20_000],
  ["Receive Payment", "14001", "2026-09-02", "11.00.11", "Sales Invoice #15001", 545_000, 0],
  ["Receive Payment", "14001", "2026-09-02", "15.00.03", "Sales Invoice #15001", 0, 545_000],
  // A WhatsApp sale with a discount, paid into BCA less an EDC fee.
  ["Sales Invoice", "15002", "2026-09-03", "15.00.02", "Moringa Powder; Memo: WhatsApp / direct sales DP-0901", 224_000, 0],
  ["Sales Invoice", "15002", "2026-09-03", "41.02.01", "Discount. Moringa Powder", 96_000, 0],
  ["Sales Invoice", "15002", "2026-09-03", "41.01.01", "Moringa Powder; Memo: WhatsApp / direct sales DP-0901", 0, 320_000],
  ["Receive Payment", "14002", "2026-09-05", "11.02.04", "Sales Invoice #15002", 220_000, 0],
  ["Receive Payment", "14002", "2026-09-05", "61.02.03", "Witholding. Sales Invoice #15002", 4_000, 0],
  ["Receive Payment", "14002", "2026-09-05", "15.00.02", "Sales Invoice #15002", 0, 224_000],
  // An expense paid from petty cash, and one with VAT and withholding.
  ["Expense", "PC-FARM-09-024", "2026-09-02", "61.03.05", "Panen Biji (Bunutan) - Farm 1", 90_000, 0],
  ["Expense", "PC-FARM-09-024", "2026-09-02", "11.01.04", "Panen Biji (Bunutan) - Farm 1", 0, 90_000],
  ["Expense", "LMATS-27", "2026-09-04", "62.05.01", "Konsultan", 2_500_000, 0],
  ["Expense", "LMATS-27", "2026-09-04", "14.02.01", "VAT", 275_000, 0],
  ["Expense", "LMATS-27", "2026-09-04", "22.01.04", "PPh 23", 0, 50_000],
  ["Expense", "LMATS-27", "2026-09-04", "11.02.04", "Konsultan", 0, 2_725_000],
  // A purchase invoice, part paid by the PO down payment, and its payment.
  ["Purchase Invoice", "10006", "2026-09-21", "13.04.09", "Bottle Card Sample Oil 3 mL", 8_100_000, 0],
  ["Purchase Invoice", "10006", "2026-09-21", "14.01.01", "Purchase Order Payment. Bottle Card", 0, 4_050_000],
  ["Purchase Invoice", "10006", "2026-09-21", "21.01.00", "Bottle Card Sample Oil 3 mL", 0, 4_050_000],
  ["Purchase Payment", "10002", "2026-09-22", "21.01.00", "Purchase Payment #10006", 4_050_000, 0],
  ["Purchase Payment", "10002", "2026-09-22", "11.02.04", "Purchase Invoice #10006. Memo: TRSF", 0, 4_050_000],
  // A bank journal entry.
  ["Journal Entry", "BCA-09-IN-00001", "2026-09-10", "11.02.04", "TRSF E-BANKING CR SHOPEE", 545_000, 0],
  ["Journal Entry", "BCA-09-IN-00001", "2026-09-10", "11.00.11", "TRSF E-BANKING CR SHOPEE", 0, 545_000],
  // From the books start: invoices omnichannel raised for orders Finance books itself.
  ["Sales Invoice", "17217", "2026-11-03", "15.00.03", "Moringa Capsules; Memo: Shopee SP-NEW1", 525_000, 0],
  ["Sales Invoice", "17217", "2026-11-03", "41.01.01", "Moringa Capsules; Memo: Shopee SP-NEW1", 0, 525_000],
  ["Receive Payment", "16466", "2026-11-03", "11.00.11", "Sales Invoice #17217", 525_000, 0],
  ["Receive Payment", "16466", "2026-11-03", "15.00.03", "Sales Invoice #17217", 0, 525_000],
  ["Sales Invoice", "17316", "2026-11-04", "15.00.01", "Moringa Capsules 180; Memo: Consignment CS-NEW1", 690_000, 0],
  ["Sales Invoice", "17316", "2026-11-04", "41.01.01", "Moringa Capsules 180; Memo: Consignment CS-NEW1", 0, 690_000],
  ["Receive Payment", "BCA-11-IN-00004", "2026-11-09", "61.02.03", "Witholding. Sales Invoice #17316", 4_830, 0],
  ["Receive Payment", "BCA-11-IN-00004", "2026-11-09", "11.02.04", "Sales Invoice #17316", 685_170, 0],
  ["Receive Payment", "BCA-11-IN-00004", "2026-11-09", "15.00.01", "Sales Invoice #17316", 0, 690_000],
  // A consignment order paid into the website pooling account.
  ["Sales Invoice", "17400", "2026-11-05", "15.00.01", "Moringa Oil; Memo: Consignment CS-NEW2", 9_090_000, 0],
  ["Sales Invoice", "17400", "2026-11-05", "41.01.01", "Moringa Oil; Memo: Consignment CS-NEW2", 0, 9_090_000],
  ["Receive Payment", "17000", "2026-11-12", "11.00.13", "Sales Invoice #17400", 9_090_000, 0],
  ["Receive Payment", "17000", "2026-11-12", "15.00.01", "Sales Invoice #17400", 0, 9_090_000],
  // A WhatsApp order Jurnal invoiced on the website receivable, paid into BCA.
  ["Sales Invoice", "17500", "2026-11-06", "15.00.05", "Capsules; Memo: WhatsApp / direct sales DP-NEW1", 795_000, 0],
  ["Sales Invoice", "17500", "2026-11-06", "41.01.01", "Capsules; Memo: WhatsApp / direct sales DP-NEW1", 0, 795_000],
  ["Receive Payment", "BCA-11-IN-00050", "2026-11-13", "11.02.04", "Sales Invoice #17500", 795_000, 0],
  ["Receive Payment", "BCA-11-IN-00050", "2026-11-13", "15.00.05", "Sales Invoice #17500", 0, 795_000],
  // A Shopee order whose money Jurnal put in the website pooling account.
  ["Sales Invoice", "17600", "2026-11-07", "15.00.03", "Capsules; Memo: Shopee SP-NEW2", 1_145_000, 0],
  ["Sales Invoice", "17600", "2026-11-07", "41.01.01", "Capsules; Memo: Shopee SP-NEW2", 0, 1_145_000],
  ["Receive Payment", "17100", "2026-11-07", "11.00.13", "Sales Invoice #17600", 1_145_000, 0],
  ["Receive Payment", "17100", "2026-11-07", "15.00.03", "Sales Invoice #17600", 0, 1_145_000],
];

beforeAll(async () => {
  db = await createDb();
  await rpc(db, "fin_save_settings", json({ books_start_date: "2026-11-01" }));
  await putOrder(db, {
    channel: "shopee", id: "OLD1", createdAt: "2026-09-02T03:00:00Z", stage: "completed", buyer: "rina.shop",
    lines: [{ sku: "OMC-90-001", qty: 1, unitPrice: 525_000 }],
  });
  await putOrder(db, {
    channel: "shopee", id: "NEW1", createdAt: "2026-11-03T03:00:00Z", stage: "completed", buyer: "budi",
    lines: [{ sku: "OMC-90-001", qty: 1, unitPrice: 525_000 }],
  });
  await putOrder(db, {
    channel: "manual", id: "CS-NEW2", createdAt: "2026-11-05T03:00:00Z", stage: "completed", source: "CS", customer: "Toko Sehat",
    lines: [{ sku: "OMC-180-001", qty: 10, unitPrice: 909_000 }],
  });
  await putOrder(db, {
    channel: "manual", id: "DP-NEW1", createdAt: "2026-11-06T03:00:00Z", stage: "completed", source: "DP", customer: "Bu Ani",
    lines: [{ sku: "OMC-180-001", qty: 1, unitPrice: 795_000 }],
  });
  await putOrder(db, {
    channel: "shopee", id: "NEW2", createdAt: "2026-11-07T03:00:00Z", stage: "completed", buyer: "sari",
    lines: [{ sku: "OMC-270-001", qty: 1, unitPrice: 1_145_000 }],
  });
  await putOrder(db, {
    channel: "manual", id: "CS-NEW1", createdAt: "2026-11-04T03:00:00Z", stage: "completed", source: "CS", customer: "Toko Sehat",
    lines: [{ sku: "OMC-180-001", qty: 1, unitPrice: 690_000 }],
  });
  await db.exec("update public.orders set updated_at = updated_at - interval '1 hour'");
  await rpc(db, "fin_sync_channel_sales", 500);

  for (const [type, no, date, code, description, debit, credit] of LINES) {
    await db.query(
      `insert into fin_staging.jurnal_lines (txn_type, txn_no, txn_date, account_code, description, debit, credit)
       values ($1, $2, $3, $4, $5, $6, $7)`, [type, no, date, code, description, debit, credit]);
  }
  await db.query(`insert into fin_staging.jurnal_contacts (txn_type, txn_no, contact, status, due_date) values
    ('Expense', 'LMATS-27', 'PT Lmats Konsultan', 'Paid', null), ('Purchase Invoice', '10006', 'CV Botol Bali', '', '2026-10-05')`);
});

describe("Mekari Jurnal history", () => {
  it("imports each transaction once, as what it was", async () => {
    const first = await one<{ r: Record<string, number> }>(db, "select fin_staging.import_jurnal('2015-01-01', '2026-12-31') as r");
    expect(first.r).toEqual({ journal: 3, sales_invoice: 2, payment: 3, document: 3, skipped: 6, payout: 3 });
    const again = await one<{ r: Record<string, number> }>(db, "select fin_staging.import_jurnal('2015-01-01', '2026-12-31') as r");
    expect(again.r).toEqual({});
  });

  it("keeps every account balance Jurnal had, to the cent", async () => {
    const totals = await one<{ d: string; c: string }>(db,
      "select sum(debit)::text as d, sum(credit)::text as c from public.fin_journal_lines l join public.fin_journal_entries e on e.id = l.entry_id where e.source_ref like 'jurnal:%'");
    expect(totals.d).toBe(totals.c);
    const opening = await one<{ total: string; src: string }>(db,
      "select total::text, source as src from public.fin_journal_entries where source_ref = 'jurnal:Opening Balance:2'");
    // 41,238,297.19 + 127,545,256.57 (Jurnal's .5732 rounds) balanced against equity.
    expect(opening).toEqual({ total: "168783553.76", src: "opening" });
  });

  it("brings a pre-books sale as a paid, tagged invoice of its buyer", async () => {
    const inv = await one<{ doc_no: string; status: string; total: string; buyer: string; ref: string; tag: string; due: string }>(db,
      `select d.doc_no, d.status, d.total::text, c.name as buyer, d.reference as ref, t.name as tag, d.due_date::text as due
         from public.fin_documents d join public.fin_contacts c on c.id = d.contact_id
         join public.fin_document_tags dt on dt.document_id = d.id join public.fin_tags t on t.id = dt.tag_id
        where d.doc_type = 'sales_invoice' and d.doc_no = '15001'`);
    expect(inv).toEqual({ doc_no: "15001", status: "paid", total: "545000.00", buyer: "rina.shop", ref: "SP-OLD1", tag: "Shopee", due: "2026-09-16" });
    const disc = await one<{ total: string; line: string; pct: string; status: string }>(db,
      `select d.total::text, l.amount::text as line, l.discount_pct::text as pct, d.status
         from public.fin_documents d join public.fin_document_lines l on l.document_id = d.id
        where d.doc_type = 'sales_invoice' and d.doc_no = '15002'`);
    expect(disc).toEqual({ total: "224000.00", line: "224000.00", pct: "30.000", status: "paid" });
    const pay = await one<{ amount: string; cash: string }>(db,
      `select p.amount::text, a.code as cash from public.fin_payments p join public.fin_accounts a on a.id = p.cash_account_id where p.pay_no = 'RP-14002'`);
    expect(pay).toEqual({ amount: "224000.00", cash: "11.02.04" });
  });

  it("owes nothing on a purchase invoice settled by its purchase order's down payment and a payment", async () => {
    const open = await rows(db, "select * from public.fin__open_items('payable', '2026-12-31')");
    expect(open).toEqual([]);
  });

  it("brings expenses and purchases with their payee and how they were paid", async () => {
    const exp = await rows<{ doc_no: string; status: string; total: string; cash: string; payee: string | null }>(db,
      `select d.doc_no, d.status, d.total::text, a.code as cash, c.name as payee
         from public.fin_documents d join public.fin_accounts a on a.id = d.cash_account_id
         left join public.fin_contacts c on c.id = d.contact_id
        where d.doc_type = 'expense' order by d.doc_no`);
    expect(exp).toEqual([
      { doc_no: "LMATS-27", status: "paid", total: "2725000.00", cash: "11.02.04", payee: "PT Lmats Konsultan" },
      { doc_no: "PC-FARM-09-024", status: "paid", total: "90000.00", cash: "11.01.04", payee: null },
    ]);
    const pi = await one<{ status: string; total: string; paid: string; vendor: string; due: string }>(db,
      `select d.status, d.total::text, d.amount_paid::text as paid, c.name as vendor, d.due_date::text as due
         from public.fin_documents d join public.fin_contacts c on c.id = d.contact_id
        where d.doc_type = 'purchase_invoice' and d.doc_no = '10006'`);
    expect(pi).toEqual({ status: "paid", total: "8100000.00", paid: "8100000.00", vendor: "CV Botol Bali", due: "2026-10-05" });
  });

  it("keeps Jurnal's journal entry numbers", async () => {
    const je = await one<{ entry_no: string; source: string }>(db,
      "select entry_no, source from public.fin_journal_entries where source_ref = 'jurnal:Journal Entry:BCA-09-IN-00001'");
    expect(je).toEqual({ entry_no: "BCA-09-IN-00001", source: "manual" });
  });

  it("does not book twice what Finance books from omnichannel, and pays the consignment order", async () => {
    const map = await rows<{ txn_no: string; action: string }>(db,
      "select txn_no, action from fin_staging.jurnal_map where txn_date >= '2026-11-01' order by txn_no");
    expect(map).toEqual([
      { txn_no: "16466", action: "skipped" },
      { txn_no: "17000", action: "payout" },
      { txn_no: "17100", action: "journal" },
      { txn_no: "17217", action: "skipped" },
      { txn_no: "17316", action: "skipped" },
      { txn_no: "17400", action: "skipped" },
      { txn_no: "17500", action: "skipped" },
      { txn_no: "17600", action: "skipped" },
      { txn_no: "BCA-11-IN-00004", action: "payout" },
      { txn_no: "BCA-11-IN-00050", action: "payout" },
    ]);
    // Every booked order's receivable is cleared on the account Finance booked it on.
    const owed = await rows<{ code: string; bal: string }>(db,
      `select a.code, sum(l.debit - l.credit)::text as bal from public.fin_journal_lines l join public.fin_accounts a on a.id = l.account_id
        where a.code in ('15.00.01', '15.00.02', '15.00.05') group by a.code order by a.code`);
    expect(owed).toEqual([{ code: "15.00.01", bal: "0.00" }, { code: "15.00.02", bal: "0.00" }]);
    // The Shopee money in the website pooling account moves from Shopee's pooling, as Jurnal had it.
    const moved = await rows<{ code: string; debit: string; credit: string }>(db,
      `select a.code, l.debit::text, l.credit::text from public.fin_journal_lines l join public.fin_accounts a on a.id = l.account_id
         join public.fin_journal_entries e on e.id = l.entry_id where e.source_ref = 'jurnal:Receive Payment:17100' order by a.code`);
    expect(moved).toEqual([{ code: "11.00.11", debit: "0.00", credit: "1145000.00" }, { code: "11.00.13", debit: "1145000.00", credit: "0.00" }]);
    const cs = await one<{ settle_no: string; gross: string; fee: string; net: string }>(db,
      `select s.settle_no, s.gross_amount::text as gross, s.fee_total::text as fee, s.net_amount::text as net
         from public.fin_order_postings op join public.fin_settlements s on s.id = op.settlement_id
        where op.channel = 'manual' and op.order_id = 'CS-NEW1'`);
    expect(cs).toEqual({ settle_no: "RP-BCA-11-IN-00004", gross: "690000.00", fee: "4830.00", net: "685170.00" });
    const order = await rpc<{ open: boolean }>(db, "fin_channel_order", "manual", "CS-NEW1");
    expect(order.open).toBe(false);
    // Only Finance's own booking hits the Shopee receivable for the new order.
    const sp = await one<{ n: string }>(db,
      "select count(*)::text as n from public.fin_journal_entries where source_ref like 'jurnal:%' and date >= '2026-11-01' and source not in ('settlement', 'manual')");
    expect(sp.n).toBe("0");
  });
});
