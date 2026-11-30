/**
 * Transaction forms with Jurnal's fields (migration 25): invoice discount,
 * shipping fee, withholding and deposit book where Jurnal books them, and only
 * what is left stays owed.
 */
import { beforeAll, describe, expect, it } from "vitest";
import { accountId, balance, createDb, one, rows, rpc, type Db } from "./harness";

let db: Db;
const json = (value: unknown) => JSON.stringify(value);
const day = (offset: number) => new Date(Date.now() + 8 * 3600_000 + offset * 86_400_000).toISOString().slice(0, 10);

let customer: string;
let vendor: string;

async function doc(id: string) {
  return one<Record<string, string>>(db, "select *, date::text as date from public.fin_documents where id = $1", [id]);
}
async function entryLines(id: string) {
  return rows<{ code: string; debit: string; credit: string }>(db,
    `select a.code, l.debit::text, l.credit::text from public.fin_documents d
       join public.fin_journal_lines l on l.entry_id = d.journal_entry_id
       join public.fin_accounts a on a.id = l.account_id where d.id = $1 order by l.line_no`, [id]);
}

beforeAll(async () => {
  db = await createDb();
  customer = (await one<{ id: string }>(db, "insert into public.fin_contacts (name, is_customer) values ('Toko Uji Form', true) returning id")).id;
  vendor = (await one<{ id: string }>(db, "insert into public.fin_contacts (name, is_supplier) values ('Vendor Uji Form', true) returning id")).id;
});

describe("Jurnal's transaction forms", () => {
  it("seeds Jurnal's terms and payment methods", async () => {
    const terms = await rows<{ name: string; days: number }>(db, "select name, days from public.fin_terms order by sort");
    expect(terms.map((t) => `${t.name}:${t.days}`)).toEqual(["Net 7:7", "Net 14:14", "Net 15:15", "Net 30:30", "Net 60:60", "Cash on Delivery:0", "Custom:0"]);
    const methods = await rows<{ name: string }>(db, "select name from public.fin_payment_methods order by sort");
    expect(methods.map((m) => m.name)).toEqual(["Cash", "Check", "Bank Transfer", "Credit Card", "QRIS"]);
  });

  it("books a sale's discount, shipping fee, withholding and deposit, and leaves the rest owed", async () => {
    const bank = await accountId(db, "11.02.04");
    const prepaid = await accountId(db, "14.02.01");
    const tag = (await one<{ id: string }>(db, "insert into public.fin_tags (name) values ('Form Tag') returning id")).id;
    const id = await rpc<string>(db, "fin_save_document", json({
      doc_type: "sales_invoice", doc_no: "SI-FORM-001", date: day(-3), due_date: day(11), contact_id: customer,
      email: "toko@example.test", billing_address: "Jl. Uji 1", term_name: "Net 14", message: "Thank you",
      shipping: true, shipping_address: "Jl. Kirim 2", shipping_date: day(-2), ship_via: "JNE", tracking_no: "JNE123", shipping_fee: 25_000,
      discount_type: "pct", discount_value: 10,
      withholding_type: "amount", withholding_value: 5_000, withholding_account_id: prepaid,
      deposit_amount: 100_000, deposit_account_id: bank, tag_ids: [tag],
      lines: [{ account_id: await accountId(db, "41.01.01"), description: "Kapsul", qty: 2, unit_price: 250_000, unit: "Pcs" }],
    }));
    const d = await doc(id);
    // 500,000 - 10% + 25,000 shipping = 475,000; 105,000 settled at once.
    expect([d.doc_no, Number(d.subtotal), Number(d.discount_amount), Number(d.shipping_fee), Number(d.total), Number(d.amount_paid), Number(d.balance_due), d.status])
      .toEqual(["SI-FORM-001", 500_000, 50_000, 25_000, 475_000, 105_000, 370_000, "partial"]);
    expect([d.contact_email, d.ship_via, d.tracking_no, d.term_name, d.message]).toEqual(["toko@example.test", "JNE", "JNE123", "Net 14", "Thank you"]);
    expect(await entryLines(id)).toEqual([
      { code: "41.01.01", debit: "0.00", credit: "500000.00" },
      { code: "41.02.01", debit: "50000.00", credit: "0.00" },
      { code: "71.02.04", debit: "0.00", credit: "25000.00" },
      { code: "12.01.00", debit: "370000.00", credit: "0.00" },
      { code: "14.02.01", debit: "5000.00", credit: "0.00" },
      { code: "11.02.04", debit: "100000.00", credit: "0.00" },
    ]);
    const line = await one<{ unit: string }>(db, "select unit from public.fin_document_lines where document_id = $1", [id]);
    expect(line.unit).toBe("Pcs");
    expect((await rows(db, "select 1 from public.fin_document_tags where document_id = $1", [id]))).toHaveLength(1);
    // Aging owes only the rest.
    const open = await one<{ balance: string }>(db, "select balance::text from public.fin__open_items('receivable', $1) where ref_id = $2", [day(0), id]);
    expect(Number(open.balance)).toBe(370_000);
    // Saving it again with the same number is fine; another document may not take it.
    await expect(rpc(db, "fin_save_document", json({
      doc_type: "sales_invoice", doc_no: "SI-FORM-001", date: day(-3), contact_id: customer,
      lines: [{ account_id: await accountId(db, "41.01.01"), qty: 1, unit_price: 1_000 }],
    }))).rejects.toThrow(/already used/);
  });

  it("withholds tax from a vendor and books it as owed to the tax office", async () => {
    const pph = await accountId(db, "22.01.04");
    const before = await balance(db, "22.01.04");
    const id = await rpc<string>(db, "fin_save_document", json({
      doc_type: "purchase_invoice", date: day(-2), due_date: day(12), contact_id: vendor,
      withholding_type: "pct", withholding_value: 2, withholding_account_id: pph,
      lines: [{ account_id: await accountId(db, "62.05.01"), description: "Konsultan", qty: 1, unit_price: 2_500_000 }],
    }));
    const d = await doc(id);
    expect([Number(d.total), Number(d.withholding_amount), Number(d.balance_due)]).toEqual([2_500_000, 50_000, 2_450_000]);
    expect(await balance(db, "22.01.04")).toBe(before - 50_000);
  });

  it("uses a contact's own receivable account (Jurnal's account mapping)", async () => {
    const consign = await accountId(db, "15.00.01");
    await db.query("update public.fin_contacts set receivable_account_id = $1 where id = $2", [consign, customer]);
    const id = await rpc<string>(db, "fin_save_document", json({
      doc_type: "sales_invoice", date: day(-1), contact_id: customer,
      lines: [{ account_id: await accountId(db, "41.01.01"), qty: 1, unit_price: 100_000 }],
    }));
    expect((await entryLines(id)).find((l) => l.debit !== "0.00")?.code).toBe("15.00.01");
  });

  it("records an expense's payment method and withholding paid from cash", async () => {
    const pph = await accountId(db, "22.01.04");
    const id = await rpc<string>(db, "fin_save_document", json({
      doc_type: "expense", date: day(-1), cash_account_id: await accountId(db, "11.02.04"), payment_method: "Bank Transfer",
      withholding_type: "amount", withholding_value: 50_000, withholding_account_id: pph,
      lines: [{ account_id: await accountId(db, "62.05.01"), description: "Audit", qty: 1, unit_price: 2_500_000 }],
    }));
    const d = await doc(id);
    expect([d.payment_method, d.status, Number(d.balance_due)]).toEqual(["Bank Transfer", "paid", 0]);
    expect(await entryLines(id)).toEqual([
      { code: "62.05.01", debit: "2500000.00", credit: "0.00" },
      { code: "11.02.04", debit: "0.00", credit: "2450000.00" },
      { code: "22.01.04", debit: "0.00", credit: "50000.00" },
    ]);
  });
});
