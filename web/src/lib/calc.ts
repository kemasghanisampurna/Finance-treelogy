/**
 * Line and document totals, computed exactly as the database computes them
 * (fin_save_document), so the form shows what will be saved. The database
 * stays the authority: it recomputes everything on save.
 */

export type LineInput = {
  qty: number;
  unit_price: number;
  discount_pct: number;
  /** Tax rate in percent, or null for no tax. */
  rate: number | null;
};

export type LineTotals = { gross: number; amount: number; tax: number };

/** Rounds half away from zero, like PostgreSQL's round(numeric, n). */
export function round(value: number, digits = 0): number {
  const factor = 10 ** digits;
  const scaled = value * factor;
  // The epsilon absorbs binary noise such as 1.005 * 100 = 100.49999999999999.
  const rounded = Math.sign(scaled) * Math.round(Math.abs(scaled) + 1e-9);
  return rounded / factor || 0;
}

/**
 * gross = qty × price less discount (2 decimals)
 * tax is rounded to whole rupiah; with tax-inclusive prices it is carved out of gross.
 */
export function lineTotals(line: LineInput, includesTax: boolean): LineTotals {
  const qty = line.qty === 0 ? 1 : line.qty;
  const gross = round(qty * line.unit_price * (1 - line.discount_pct / 100), 2);
  if (line.rate === null) return { gross, amount: gross, tax: 0 };
  if (includesTax) {
    const tax = round((gross * line.rate) / (100 + line.rate), 0);
    return { gross, amount: round(gross - tax, 2), tax };
  }
  return { gross, amount: gross, tax: round((gross * line.rate) / 100, 0) };
}

export function documentTotals(lines: LineInput[], includesTax: boolean): { subtotal: number; tax: number; total: number } {
  let subtotal = 0;
  let tax = 0;
  for (const line of lines) {
    const totals = lineTotals(line, includesTax);
    subtotal += totals.amount;
    tax += totals.tax;
  }
  subtotal = round(subtotal, 2);
  return { subtotal, tax, total: round(subtotal + tax, 2) };
}
