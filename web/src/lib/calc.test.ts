import { describe, expect, it } from "vitest";

import { documentTotals, lineTotals, round } from "./calc";

describe("round", () => {
  it("rounds half away from zero like PostgreSQL", () => {
    expect(round(2.5)).toBe(3);
    expect(round(-2.5)).toBe(-3);
    expect(round(1.005, 2)).toBe(1.01);
    expect(round(115945.945, 0)).toBe(115946);
    expect(round(-0.4)).toBe(0);
  });
});

describe("line totals", () => {
  it("adds tax on top of tax-exclusive prices", () => {
    // Same figures as the database test: 2 × 300,000 at PPN 11%.
    expect(lineTotals({ qty: 2, unit_price: 300_000, discount_pct: 0, rate: 11 }, false)).toEqual({
      gross: 600_000, amount: 600_000, tax: 66_000,
    });
  });

  it("carves tax out of tax-inclusive prices", () => {
    expect(lineTotals({ qty: 1, unit_price: 111_000, discount_pct: 0, rate: 11 }, true)).toEqual({
      gross: 111_000, amount: 100_000, tax: 11_000,
    });
    // 1,170,000 including 11%: the tax the database booked for the web-shop order.
    expect(lineTotals({ qty: 2, unit_price: 585_000, discount_pct: 0, rate: 11 }, true).tax).toBe(115_946);
  });

  it("applies the discount before tax and treats an empty quantity as one", () => {
    expect(lineTotals({ qty: 3, unit_price: 100_000, discount_pct: 10, rate: 12 }, false)).toEqual({
      gross: 270_000, amount: 270_000, tax: 32_400,
    });
    expect(lineTotals({ qty: 0, unit_price: 50_000, discount_pct: 0, rate: null }, false).amount).toBe(50_000);
  });
});

describe("document totals", () => {
  it("sums lines the way the invoice test in the database expects", () => {
    expect(
      documentTotals(
        [
          { qty: 2, unit_price: 300_000, discount_pct: 0, rate: 11 },
          { qty: 1, unit_price: 50_000, discount_pct: 0, rate: null },
        ],
        false,
      ),
    ).toEqual({ subtotal: 650_000, tax: 66_000, total: 716_000 });
  });
});
