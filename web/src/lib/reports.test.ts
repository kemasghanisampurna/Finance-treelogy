import { describe, expect, it } from "vitest";

import { balanceSheet, fiscalYearStart, incomeStatement } from "./reports";
import type { AccountBalance, AccountCategoryKey, AccountClass } from "./types";

let n = 0;
/** A balance row; amounts are debit-positive like the database's. */
function acct(category: AccountCategoryKey, cls: AccountClass, opening: number, debit: number, credit: number): AccountBalance {
  n += 1;
  return {
    account_id: `a${n}`, code: `${n}`, name: `${category} ${n}`, category, category_name: category, class: cls,
    normal_balance: cls === "asset" || cls === "expense" ? "debit" : "credit", cash_flow: "operating", sort: n,
    is_active: true, is_system: false, opening, debit, credit, closing: opening + debit - credit,
  };
}

// Last year: capital 100 in the bank, earned 30 (kept in the bank). This year:
// sold 200 on credit, cost of goods 80 out of stock bought for cash, rent 20 unpaid.
const books: AccountBalance[] = [
  acct("cash_bank", "asset", 130, 0, 80),
  acct("accounts_receivable", "asset", 0, 200, 0),
  acct("inventory", "asset", 0, 80, 80),
  acct("accounts_payable", "liability", 0, 0, 20),
  acct("equity", "equity", -100, 0, 0),
  acct("revenue", "income", -30, 0, 200),
  acct("cogs", "expense", 0, 80, 0),
  acct("expense", "expense", 0, 20, 0),
];

describe("income statement", () => {
  it("shows income and expenses as positive figures and nets them", () => {
    const pl = incomeStatement(books);
    expect(pl.revenue.total).toBe(200);
    expect(pl.cogs.total).toBe(80);
    expect(pl.grossProfit).toBe(120);
    expect(pl.expense.total).toBe(20);
    expect(pl.netProfit).toBe(100);
  });

  it("leaves out accounts that did not move", () => {
    expect(incomeStatement(books).otherIncome.lines).toEqual([]);
  });
});

describe("balance sheet", () => {
  it("balances, splitting earnings into prior years and this year", () => {
    const bs = balanceSheet(books);
    expect(bs.totalAssets).toBe(250);
    expect(bs.totalLiabilities).toBe(20);
    expect(bs.priorEarnings).toBe(30);
    expect(bs.currentEarnings).toBe(100);
    expect(bs.totalEquity).toBe(230);
    expect(bs.difference).toBe(0);
  });

  it("reports a difference instead of hiding it when the inputs do not balance", () => {
    const broken = [...books, acct("cash_bank", "asset", 0, 5, 0)];
    expect(balanceSheet(broken).difference).toBe(5);
  });
});

describe("fiscal year", () => {
  it("starts in the configured month", () => {
    expect(fiscalYearStart("2026-11-28", 1)).toBe("2026-01-01");
    expect(fiscalYearStart("2026-03-15", 4)).toBe("2025-04-01");
    expect(fiscalYearStart("2026-04-01", 4)).toBe("2026-04-01");
  });
});
