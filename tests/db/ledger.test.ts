import { beforeAll, describe, expect, it } from "vitest";
import { accountId, balance, createDb, one, rows, rpc, type Db } from "./harness";

let db: Db;

/** ISO date n days from today in the business time zone (negative = past). */
function day(offset: number): string {
  const now = new Date(Date.now() + 8 * 3600_000 + offset * 86_400_000);
  return now.toISOString().slice(0, 10);
}

const json = (value: unknown) => JSON.stringify(value);

async function productId(sku: string): Promise<string> {
  return (await one<{ id: string }>(db, "select id from public.fin_products where sku = $1", [sku])).id;
}

async function setCost(sku: string, cost: number): Promise<void> {
  await db.query("update public.fin_products set unit_cost = $2 where sku = $1", [sku, cost]);
}

async function contact(name: string, kind: "is_customer" | "is_supplier"): Promise<string> {
  return rpc<string>(db, "fin_save_contact", json({ name, [kind]: true }));
}

async function doc(id: string) {
  return one<{
    doc_no: string; status: string; subtotal: string; tax_total: string; total: string;
    amount_paid: string; balance_due: string; journal_entry_id: string;
  }>(db, "select * from public.fin_documents where id = $1", [id]);
}

beforeAll(async () => {
  db = await createDb();
  await rpc(db, "fin_save_settings", json({ books_start_date: day(-60) }));
});

describe("journal entries", () => {
  it("posts a balanced entry and refuses an unbalanced one", async () => {
    const bank = await accountId(db, "11.02.04");
    const capital = await accountId(db, "31.01.02");
    const id = await rpc<string>(db, "fin_save_journal", json({
      date: day(-30), memo: "Setoran modal",
      lines: [{ account_id: bank, debit: 50_000_000 }, { account_id: capital, credit: 50_000_000 }],
    }));
    expect(await balance(db, "11.02.04")).toBe(50_000_000);
    expect(await balance(db, "31.01.02")).toBe(-50_000_000);
    const entry = await one<{ entry_no: string; total: string }>(
      db, "select entry_no, total from public.fin_journal_entries where id = $1", [id]);
    expect(entry.entry_no).toMatch(/^JE-\d{6}$/);
    expect(Number(entry.total)).toBe(50_000_000);

    await expect(rpc(db, "fin_save_journal", json({
      date: day(-30), lines: [{ account_id: bank, debit: 100 }, { account_id: capital, credit: 90 }],
    }))).rejects.toThrow(/not balanced/);
    await expect(rpc(db, "fin_save_journal", json({
      date: day(-30), lines: [{ account_id: bank, debit: 100 }],
    }))).rejects.toThrow(/at least two lines/);
  });

  it("cannot be unbalanced even by writing the table directly", async () => {
    const entry = await one<{ id: string }>(db, "select id from public.fin_journal_entries limit 1");
    const bank = await accountId(db, "11.02.04");
    await expect(db.query(
      `insert into public.fin_journal_lines (entry_id, line_no, date, account_id, debit)
       values ($1, 99, current_date, $2, 1)`, [entry.id, bank],
    )).rejects.toThrow(/not balanced/);
    expect(await balance(db, "11.02.04")).toBe(50_000_000);
  });

  it("edits in place, keeping the number, and voids cleanly", async () => {
    const cash = await accountId(db, "11.01.04");
    const bank = await accountId(db, "11.02.04");
    const id = await rpc<string>(db, "fin_save_journal", json({
      date: day(-20), memo: "Tarik tunai",
      lines: [{ account_id: cash, debit: 1_000_000 }, { account_id: bank, credit: 1_000_000 }],
    }));
    const before = await one<{ entry_no: string }>(db, "select entry_no from public.fin_journal_entries where id = $1", [id]);
    await rpc(db, "fin_save_journal", json({
      id, date: day(-19), memo: "Tarik tunai (koreksi)",
      lines: [{ account_id: cash, debit: 1_500_000 }, { account_id: bank, credit: 1_500_000 }],
    }));
    const after = await one<{ entry_no: string; date: string }>(
      db, "select entry_no, date::text from public.fin_journal_entries where id = $1", [id]);
    expect(after.entry_no).toBe(before.entry_no);
    expect(after.date).toBe(day(-19));
    expect(await balance(db, "11.01.04")).toBe(1_500_000);

    await rpc(db, "fin_void_journal", id, "salah catat");
    expect(await balance(db, "11.01.04")).toBe(0);
    expect(await balance(db, "11.02.04")).toBe(50_000_000);
    await expect(rpc(db, "fin_save_journal", json({ id, date: day(-19), lines: [] }))).rejects.toThrow(/void journal entry cannot be edited/);
  });
});

describe("sales invoice → payment", () => {
  let customer: string;
  let invoice: string;

  it("books revenue, tax, receivable and cost of goods", async () => {
    await setCost("OMC-90-001", 100_000);
    customer = await contact("PT Sehat Sentosa", "is_customer");
    const tax = (await one<{ id: string }>(db, "select id from public.fin_taxes where name = 'PPN 11%'")).id;
    invoice = await rpc<string>(db, "fin_save_document", json({
      doc_type: "sales_invoice", date: day(-15), due_date: day(-1), contact_id: customer,
      lines: [
        { product_id: await productId("OMC-90-001"), qty: 2, unit_price: 300_000, tax_id: tax },
        { account_id: await accountId(db, "71.02.03"), description: "Jasa kirim", qty: 1, unit_price: 50_000 },
      ],
    }));
    const d = await doc(invoice);
    expect(d.doc_no).toBe("INV-00001");
    expect(Number(d.subtotal)).toBe(650_000);
    expect(Number(d.tax_total)).toBe(66_000);
    expect(Number(d.total)).toBe(716_000);
    expect(d.status).toBe("open");

    expect(await balance(db, "12.01.00")).toBe(716_000);
    expect(await balance(db, "41.01.01")).toBe(-600_000);
    expect(await balance(db, "71.02.03")).toBe(-50_000);
    expect(await balance(db, "22.01.01")).toBe(-66_000);
    expect(await balance(db, "51.01.01")).toBe(200_000);
    expect(await balance(db, "13.06.01")).toBe(-200_000);
    const stock = await one<{ qty: string }>(
      db, "select sum(qty) as qty from public.fin_inventory_moves where product_id = $1", [await productId("OMC-90-001")]);
    expect(Number(stock.qty)).toBe(-2);
  });

  it("splits tax out of tax-inclusive prices", async () => {
    const tax = (await one<{ id: string }>(db, "select id from public.fin_taxes where name = 'PPN 11%'")).id;
    const id = await rpc<string>(db, "fin_save_document", json({
      doc_type: "sales_invoice", date: day(-15), contact_id: customer, price_includes_tax: true,
      lines: [{ account_id: await accountId(db, "41.01.01"), description: "Paket", qty: 1, unit_price: 111_000, tax_id: tax }],
    }));
    const d = await doc(id);
    expect(Number(d.subtotal)).toBe(100_000);
    expect(Number(d.tax_total)).toBe(11_000);
    expect(Number(d.total)).toBe(111_000);
    await rpc(db, "fin_void_document", id, "contoh");
  });

  it("takes a part payment, then the rest", async () => {
    const bank = await accountId(db, "11.02.04");
    const first = await rpc<string>(db, "fin_save_payment", json({
      direction: "in", date: day(-10), cash_account_id: bank, allocations: [{ document_id: invoice, amount: 300_000 }],
    }));
    let d = await doc(invoice);
    expect(d.status).toBe("partial");
    expect(Number(d.balance_due)).toBe(416_000);

    await expect(rpc(db, "fin_save_payment", json({
      direction: "in", date: day(-9), cash_account_id: bank, allocations: [{ document_id: invoice, amount: 500_000 }],
    }))).rejects.toThrow(/exceeds the balance due/);

    await rpc(db, "fin_save_payment", json({
      direction: "in", date: day(-9), cash_account_id: bank, allocations: [{ document_id: invoice, amount: 416_000 }],
    }));
    d = await doc(invoice);
    expect(d.status).toBe("paid");
    expect(await balance(db, "12.01.00")).toBe(0);
    expect(await balance(db, "11.02.04")).toBe(50_716_000);

    // A paid invoice cannot be voided or shrunk below what was received.
    await expect(rpc(db, "fin_void_document", invoice, "")).rejects.toThrow(/already has payments/);
    await expect(rpc(db, "fin_save_document", json({
      id: invoice, doc_type: "sales_invoice", date: day(-15), contact_id: customer,
      lines: [{ account_id: await accountId(db, "41.01.01"), qty: 1, unit_price: 100_000 }],
    }))).rejects.toThrow(/less than what is already paid/);

    await rpc(db, "fin_void_payment", first, "transfer dobel");
    d = await doc(invoice);
    expect(d.status).toBe("partial");
    expect(Number(d.amount_paid)).toBe(416_000);
    expect(await balance(db, "12.01.00")).toBe(300_000);
  });

  it("costs a bundle from its components", async () => {
    await setCost("OMO-30-001", 80_000);
    const before = await balance(db, "51.01.01");
    const id = await rpc<string>(db, "fin_save_document", json({
      doc_type: "sales_invoice", date: day(-14), contact_id: customer,
      lines: [{ product_id: await productId("Inside-Out-Protocol"), qty: 3, unit_price: 800_000 }],
    }));
    expect((await balance(db, "51.01.01")) - before).toBe(3 * (100_000 + 80_000));
    const moves = await rows<{ sku: string; qty: string }>(db,
      `select p.sku, m.qty from public.fin_inventory_moves m join public.fin_products p on p.id = m.product_id
        where m.entry_id = $1 order by p.sku`, [(await doc(id)).journal_entry_id]);
    expect(moves.map((m) => [m.sku, Number(m.qty)])).toEqual([["OMC-90-001", -3], ["OMO-30-001", -3]]);
  });
});

describe("purchases, expenses and cash", () => {
  it("receives stock on a purchase invoice and pays the supplier", async () => {
    const supplier = await contact("CV Kemasan Jaya", "is_supplier");
    const stockBefore = await balance(db, "13.06.01");
    const bankBefore = await balance(db, "11.02.04");
    const bill = await rpc<string>(db, "fin_save_document", json({
      doc_type: "purchase_invoice", date: day(-12), contact_id: supplier,
      lines: [{ product_id: await productId("OMC-90-001"), qty: 10, unit_price: 100_000 }],
    }));
    expect((await balance(db, "13.06.01")) - stockBefore).toBe(1_000_000);
    expect(await balance(db, "21.01.00")).toBe(-1_000_000);
    await rpc(db, "fin_save_payment", json({
      direction: "out", date: day(-11), cash_account_id: await accountId(db, "11.02.04"),
      allocations: [{ document_id: bill, amount: 1_000_000 }],
    }));
    expect((await doc(bill)).status).toBe("paid");
    expect(await balance(db, "21.01.00")).toBe(0);
    expect(bankBefore - (await balance(db, "11.02.04"))).toBe(1_000_000);
  });

  it("books a paid expense, a pay-later expense, and money in, out and across", async () => {
    const bank = await accountId(db, "11.02.04");
    const cash = await accountId(db, "11.01.04");
    const rent = await accountId(db, "62.04.02");
    const bankBefore = await balance(db, "11.02.04");

    const paid = await rpc<string>(db, "fin_save_document", json({
      doc_type: "expense", date: day(-8), cash_account_id: bank,
      lines: [{ account_id: rent, description: "Sewa gudang", qty: 1, unit_price: 5_000_000 }],
    }));
    expect((await doc(paid)).status).toBe("paid");
    expect(await balance(db, "62.04.02")).toBe(5_000_000);

    await expect(rpc(db, "fin_save_document", json({
      doc_type: "expense", date: day(-8), lines: [{ account_id: rent, qty: 1, unit_price: 1 }],
    }))).rejects.toThrow(/needs a beneficiary/);
    const landlord = await contact("Pak Hadi", "is_supplier");
    const later = await rpc<string>(db, "fin_save_document", json({
      doc_type: "expense", date: day(-8), contact_id: landlord,
      lines: [{ account_id: rent, description: "Sewa bulan depan", qty: 1, unit_price: 2_000_000 }],
    }));
    expect((await doc(later)).status).toBe("open");
    expect(await balance(db, "21.01.00")).toBe(-2_000_000);
    await rpc(db, "fin_save_payment", json({
      direction: "out", date: day(-7), cash_account_id: bank, allocations: [{ document_id: later, amount: 2_000_000 }],
    }));
    expect(await balance(db, "21.01.00")).toBe(0);

    await rpc(db, "fin_save_document", json({
      doc_type: "receive_money", date: day(-7), cash_account_id: bank,
      lines: [{ account_id: await accountId(db, "71.01.01"), description: "Bunga", qty: 1, unit_price: 25_000 }],
    }));
    await rpc(db, "fin_save_document", json({
      doc_type: "spend_money", date: day(-7), cash_account_id: bank,
      lines: [{ account_id: await accountId(db, "62.07.01"), description: "Admin bank", qty: 1, unit_price: 15_000 }],
    }));
    await rpc(db, "fin_save_document", json({
      doc_type: "transfer", date: day(-7), cash_account_id: bank, to_account_id: cash, amount: 500_000,
    }));
    expect(await balance(db, "11.01.04")).toBe(500_000);
    expect(bankBefore - (await balance(db, "11.02.04"))).toBe(5_000_000 + 2_000_000 - 25_000 + 15_000 + 500_000);

    await expect(rpc(db, "fin_save_document", json({
      doc_type: "transfer", date: day(-7), cash_account_id: bank, to_account_id: bank, amount: 1,
    }))).rejects.toThrow(/different from the source account/);
    await expect(rpc(db, "fin_save_document", json({
      doc_type: "spend_money", date: day(-7), cash_account_id: rent,
      lines: [{ account_id: rent, qty: 1, unit_price: 1 }],
    }))).rejects.toThrow(/Cash & bank/);
  });
});

describe("period lock", () => {
  it("freezes everything on or before the lock date", async () => {
    const bank = await accountId(db, "11.02.04");
    const capital = await accountId(db, "31.01.02");
    await rpc(db, "fin_set_lock_date", day(-25));
    const line = [{ account_id: bank, debit: 1 }, { account_id: capital, credit: 1 }];
    await expect(rpc(db, "fin_save_journal", json({ date: day(-25), lines: line }))).rejects.toThrow(/is locked/);
    await expect(rpc(db, "fin_save_journal", json({ date: day(-40), lines: line }))).rejects.toThrow(/is locked/);

    const locked = await one<{ id: string }>(db,
      "select id from public.fin_journal_entries where source = 'manual' and date <= $1 and status = 'posted' limit 1", [day(-25)]);
    await expect(rpc(db, "fin_save_journal", json({ id: locked.id, date: day(-1), lines: line }))).rejects.toThrow(/is locked/);
    await expect(rpc(db, "fin_void_journal", locked.id, "")).rejects.toThrow(/is locked/);

    const ok = await rpc<string>(db, "fin_save_journal", json({ date: day(-24), lines: line }));
    await rpc(db, "fin_void_journal", ok, "");
    await expect(rpc(db, "fin_set_lock_date", day(1))).rejects.toThrow(/before today/);
    await rpc(db, "fin_set_lock_date", null);
  });
});

describe("opening balances, stock and fixed assets", () => {
  it("carries whatever does not balance to opening equity", async () => {
    const before = await balance(db, "31.02.05");
    await rpc(db, "fin_save_opening_balances", json({
      date: day(-61),
      lines: [
        { account_id: await accountId(db, "11.01.02"), debit: 2_000_000 },
        { account_id: await accountId(db, "23.01.03"), credit: 500_000 },
      ],
    }));
    expect(await balance(db, "11.01.02")).toBe(2_000_000);
    expect((await balance(db, "31.02.05")) - before).toBe(-1_500_000);
    // Saving again replaces, never doubles.
    await rpc(db, "fin_save_opening_balances", json({
      date: day(-61), lines: [{ account_id: await accountId(db, "11.01.02"), debit: 3_000_000 }],
    }));
    expect(await balance(db, "11.01.02")).toBe(3_000_000);
    expect(await balance(db, "23.01.03")).toBe(0);
    expect(Number((await one<{ n: string }>(db,
      "select count(*) as n from public.fin_journal_entries where source = 'opening' and status = 'posted'")).n)).toBe(1);
  });

  it("adjusts stock with a journal, and records opening stock without one", async () => {
    const product = await productId("OMO-30-001");
    const stockBefore = await balance(db, "13.06.01");
    await rpc(db, "fin_adjust_inventory", json({ date: day(-5), mode: "adjustment", lines: [{ product_id: product, qty: -2 }] }));
    expect((await balance(db, "13.06.01")) - stockBefore).toBe(-160_000);
    expect(await balance(db, "81.02.04")).toBe(160_000);
    await rpc(db, "fin_adjust_inventory", json({ date: day(-5), mode: "opening", lines: [{ product_id: product, qty: 100 }] }));
    expect((await balance(db, "13.06.01")) - stockBefore).toBe(-160_000);
    const summary = await one<{ qty: string }>(db,
      "select qty from public.fin_inventory_summary(null) where sku = 'OMO-30-001'");
    expect(Number(summary.qty)).toBe(-3 - 2 + 100);
  });

  it("depreciates straight-line and never past the depreciable amount", async () => {
    const asset = await rpc<string>(db, "fin_save_fixed_asset", json({
      name: "Mesin kapsul", acquired_date: day(-45), cost: 12_000_000, residual_value: 0, useful_life_months: 2,
      asset_account_id: await accountId(db, "15.03.01"), accum_account_id: await accountId(db, "16.02.01"),
      expense_account_id: await accountId(db, "64.01.05"),
    }));
    const startMonth = day(-45).slice(0, 8) + "01";
    const first = await rpc<{ assets: number; amount: number }>(db, "fin_run_depreciation", startMonth);
    expect(first).toMatchObject({ assets: 1, amount: 6_000_000 });
    // Running the same month twice does nothing.
    expect(await rpc<{ assets: number }>(db, "fin_run_depreciation", startMonth)).toMatchObject({ assets: 0 });
    expect(await balance(db, "64.01.05")).toBe(6_000_000);
    expect(await balance(db, "16.02.01")).toBe(-6_000_000);
    const register = await one<{ book_value: string; months_done: string }>(db,
      "select book_value, months_done from public.fin_fixed_asset_register() where id = $1", [asset]);
    expect(Number(register.book_value)).toBe(6_000_000);
    await expect(rpc(db, "fin_delete_fixed_asset", asset)).rejects.toThrow(/already has depreciation/);
    await rpc(db, "fin_void_depreciation", startMonth);
    expect(await balance(db, "64.01.05")).toBe(0);
    expect(await rpc<{ assets: number }>(db, "fin_run_depreciation", startMonth)).toMatchObject({ assets: 1 });
  });

  it("catches up an asset registered after its month was already run", async () => {
    const startMonth = day(-45).slice(0, 8) + "01";
    const before = await balance(db, "64.01.05");
    await rpc(db, "fin_save_fixed_asset", json({
      name: "Timbangan digital", acquired_date: day(-45), cost: 2_400_000, residual_value: 0, useful_life_months: 24,
      asset_account_id: await accountId(db, "15.03.01"), accum_account_id: await accountId(db, "16.02.01"),
      expense_account_id: await accountId(db, "64.01.05"),
    }));
    // Only the new asset is due; the one depreciated earlier is not charged twice.
    expect(await rpc<{ assets: number; amount: number }>(db, "fin_run_depreciation", startMonth)).toMatchObject({ assets: 1, amount: 100_000 });
    expect((await balance(db, "64.01.05")) - before).toBe(100_000);
    expect(await rpc<{ assets: number }>(db, "fin_run_depreciation", startMonth)).toMatchObject({ assets: 0 });
    // Undoing the month undoes both runs.
    await rpc(db, "fin_void_depreciation", startMonth);
    expect(await balance(db, "64.01.05")).toBe(0);
    expect(await rpc<{ assets: number }>(db, "fin_run_depreciation", startMonth)).toMatchObject({ assets: 2 });
  });
});

describe("bank reconciliation", () => {
  it("only saves when the ticked lines reach the statement balance", async () => {
    const cash = await accountId(db, "11.01.04");
    const ws = await rpc<{ lines: { id: number; debit: number }[]; book_balance: number }>(
      db, "fin_reconciliation_workspace", cash, day(0));
    expect(Number(ws.book_balance)).toBe(500_000);
    const ids = ws.lines.map((l) => l.id);
    await expect(rpc(db, "fin_save_reconciliation", json({
      account_id: cash, statement_date: day(-1), statement_balance: 400_000, line_ids: ids,
    }))).rejects.toThrow(/Not matched yet/);
    const id = await rpc<string>(db, "fin_save_reconciliation", json({
      account_id: cash, statement_date: day(-1), statement_balance: 500_000, line_ids: ids,
    }));
    // A reconciled transaction is frozen until the reconciliation is undone.
    const transfer = await one<{ id: string }>(db, "select id from public.fin_documents where doc_type = 'transfer'");
    await expect(rpc(db, "fin_void_document", transfer.id, "")).rejects.toThrow(/has been reconciled/);
    await rpc(db, "fin_delete_reconciliation", id);
    await rpc(db, "fin_void_document", transfer.id, "uji");
    expect(await balance(db, "11.01.04")).toBe(0);
  });
});

describe("reports", () => {
  it("has a trial balance that nets to zero and a balance sheet that balances", async () => {
    const tb = await rows<{ class: string; opening: string; debit: string; credit: string; closing: string }>(
      db, "select * from public.fin_account_balances($1, $2)", [day(-60), day(0)]);
    const sum = (key: "opening" | "debit" | "credit" | "closing", filter: (c: string) => boolean = () => true) =>
      tb.filter((r) => filter(r.class)).reduce((s, r) => s + Number(r[key]), 0);
    expect(sum("closing")).toBeCloseTo(0, 2);
    expect(sum("debit") - sum("credit") + sum("opening")).toBeCloseTo(0, 2);

    const assets = sum("closing", (c) => c === "asset");
    const liabilities = -sum("closing", (c) => c === "liability");
    const equity = -sum("closing", (c) => c === "equity");
    const profit = -sum("closing", (c) => c === "income" || c === "expense");
    expect(assets).toBeCloseTo(liabilities + equity + profit, 2);
    expect(assets).toBeGreaterThan(0);
  });

  it("explains every rupiah of cash movement on the cash flow statement", async () => {
    const flow = await rows<{ amount: string }>(db, "select * from public.fin_cash_flow($1, $2)", [day(-60), day(0)]);
    const explained = flow.reduce((s, r) => s + Number(r.amount), 0);
    const cash = await one<{ moved: string }>(db,
      `select coalesce(sum(debit - credit), 0) as moved from public.fin_account_balances($1, $2) where category = 'cash_bank'`,
      [day(-60), day(0)]);
    expect(explained).toBeCloseTo(Number(cash.moved), 2);
    expect(explained).not.toBe(0);
  });

  it("keeps a running balance in the general ledger that ends at the account balance", async () => {
    const gl = await rpc<{ closing: number; count: number; rows: { balance: number }[] }>(
      db, "fin_general_ledger", await accountId(db, "11.02.04"), day(-60), day(0), 500, 0);
    expect(Number(gl.closing)).toBe(await balance(db, "11.02.04"));
    expect(Number(gl.rows[gl.rows.length - 1].balance)).toBe(Number(gl.closing));
    expect(gl.count).toBe(gl.rows.length);
  });

  it("ages what is still owed and by how long", async () => {
    const summary = await rows<{ contact_name: string; total: string; d1_30: string; not_due: string }>(
      db, "select * from public.fin_aging_summary('receivable', $1)", [day(0)]);
    const sehat = summary.find((r) => r.contact_name === "PT Sehat Sentosa")!;
    // 300,000 left on the first invoice (due yesterday) + the unpaid bundle invoice (due day -14).
    expect(Number(sehat.total)).toBe(300_000 + 2_400_000);
    expect(Number(sehat.d1_30)).toBe(300_000 + 2_400_000);
    // Looking back to before any payment was made, the whole first invoice was still open.
    const earlier = await rows<{ contact_name: string; total: string }>(
      db, "select * from public.fin_aging_summary('receivable', $1)", [day(-11)]);
    expect(Number(earlier.find((r) => r.contact_name === "PT Sehat Sentosa")!.total)).toBe(716_000 + 2_400_000);
  });

  it("builds the dashboard in one call", async () => {
    const dash = await rpc<Record<string, unknown>>(db, "fin_dashboard", day(-30), day(0));
    expect(dash).toHaveProperty("pl");
    expect(dash).toHaveProperty("cash_accounts");
    expect((dash.monthly as unknown[]).length).toBe(12);
    expect(Number(dash.cash_total)).toBe((await balance(db, "11.01.04")) + (await balance(db, "11.02.04")) + (await balance(db, "11.01.02")));
  });

  it("writes an audit trail for what was done", async () => {
    const log = await rows<{ action: string; entity: string }>(db, "select action, entity from public.fin_audit_log");
    expect(log.length).toBeGreaterThan(20);
    expect(log.some((l) => l.entity === "sales_invoice" && l.action === "create")).toBe(true);
    expect(log.some((l) => l.entity === "lock_date")).toBe(true);
  });
});
