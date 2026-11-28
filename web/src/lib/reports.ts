/**
 * Turns account balances (debit-positive, as the database returns them) into
 * the two statements people read. Pure functions, tested in reports.test.ts.
 */
import { round } from "./calc";
import type { AccountBalance, AccountCategoryKey } from "./types";

export type ReportLine = { id: string; code: string; name: string; amount: number };
export type ReportGroup = { key: string; name: string; lines: ReportLine[]; total: number };

function group(balances: AccountBalance[], category: AccountCategoryKey, amountOf: (b: AccountBalance) => number): ReportGroup {
  const lines = balances
    .filter((b) => b.category === category)
    .map((b) => ({ id: b.account_id, code: b.code, name: b.name, amount: round(amountOf(b), 2) }))
    .filter((line) => line.amount !== 0);
  return { key: category, name: balances.find((b) => b.category === category)?.category_name ?? category, lines, total: round(lines.reduce((s, l) => s + l.amount, 0), 2) };
}

/** Movement of the period, signed so that income and expenses both read as positive figures. */
const earned = (b: AccountBalance) => b.credit - b.debit;
const spent = (b: AccountBalance) => b.debit - b.credit;

export type IncomeStatement = {
  revenue: ReportGroup; cogs: ReportGroup; grossProfit: number;
  expense: ReportGroup; operatingProfit: number;
  otherIncome: ReportGroup; otherExpense: ReportGroup; netProfit: number;
};

/** Laba rugi from balances fetched with the period as from/to. */
export function incomeStatement(balances: AccountBalance[]): IncomeStatement {
  const revenue = group(balances, "revenue", earned);
  const cogs = group(balances, "cogs", spent);
  const expense = group(balances, "expense", spent);
  const otherIncome = group(balances, "other_income", earned);
  const otherExpense = group(balances, "other_expense", spent);
  const grossProfit = round(revenue.total - cogs.total, 2);
  const operatingProfit = round(grossProfit - expense.total, 2);
  return { revenue, cogs, grossProfit, expense, operatingProfit, otherIncome, otherExpense, netProfit: round(operatingProfit + otherIncome.total - otherExpense.total, 2) };
}

export type BalanceSheet = {
  assets: ReportGroup[]; totalAssets: number;
  liabilities: ReportGroup[]; totalLiabilities: number;
  equity: ReportGroup[]; priorEarnings: number; currentEarnings: number; totalEquity: number;
  /** Zero when the books balance; anything else is a bug worth seeing. */
  difference: number;
};

const ASSETS: AccountCategoryKey[] = ["cash_bank", "accounts_receivable", "inventory", "other_current_asset", "fixed_asset", "accumulated_depreciation", "other_asset"];
const LIABILITIES: AccountCategoryKey[] = ["accounts_payable", "credit_card", "other_current_liability", "long_term_liability"];

/**
 * Neraca from balances fetched with from = first day of the fiscal year and
 * to = the report date. Profit before that first day is prior-year earnings;
 * profit since then is this year's.
 */
export function balanceSheet(balances: AccountBalance[]): BalanceSheet {
  const assets = ASSETS.map((c) => group(balances, c, (b) => b.closing)).filter((g) => g.lines.length > 0);
  const liabilities = LIABILITIES.map((c) => group(balances, c, (b) => -b.closing)).filter((g) => g.lines.length > 0);
  const equity = [group(balances, "equity", (b) => -b.closing)].filter((g) => g.lines.length > 0);
  const pl = balances.filter((b) => b.class === "income" || b.class === "expense");
  const priorEarnings = round(-pl.reduce((s, b) => s + b.opening, 0), 2);
  const currentEarnings = round(-pl.reduce((s, b) => s + (b.closing - b.opening), 0), 2);
  const sum = (groups: ReportGroup[]) => round(groups.reduce((s, g) => s + g.total, 0), 2);
  const totalAssets = sum(assets);
  const totalLiabilities = sum(liabilities);
  const totalEquity = round(sum(equity) + priorEarnings + currentEarnings, 2);
  return { assets, totalAssets, liabilities, totalLiabilities, equity, priorEarnings, currentEarnings, totalEquity, difference: round(totalAssets - totalLiabilities - totalEquity, 2) };
}

/** First day of the fiscal year that contains `date`. */
export function fiscalYearStart(date: string, startMonth: number): string {
  const year = Number(date.slice(0, 4));
  const month = Number(date.slice(5, 7));
  const startYear = month >= startMonth ? year : year - 1;
  return `${startYear}-${String(startMonth).padStart(2, "0")}-01`;
}
