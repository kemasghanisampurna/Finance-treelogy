import { describe, expect, it } from "vitest";

import {
  addMonths, describeRange, endOfMonth, formatAmount, formatDate, formatDateShort, formatMonth, formatRupiah, parseAmount,
  presetRange, rangeFromParams,
} from "./format";

describe("money", () => {
  it("formats rupiah without cents unless there are any", () => {
    expect(formatAmount(1250000)).toBe("1.250.000");
    expect(formatAmount("44093178.09")).toBe("44.093.178,09");
    expect(formatRupiah(-5000)).toBe("-Rp 5.000");
    expect(formatRupiah(-5000, { parens: true })).toBe("(Rp 5.000)");
    // Negating a zero total must not print a minus sign.
    expect(formatRupiah(-0)).toBe("Rp 0");
    expect(formatAmount(-0.001)).toBe("0");
  });

  it("parses what people actually type", () => {
    expect(parseAmount("1.250.000")).toBe(1250000);
    expect(parseAmount("Rp 1.250.000,50")).toBe(1250000.5);
    expect(parseAmount("1250000")).toBe(1250000);
    expect(parseAmount("1,250,000")).toBe(1250000);
    expect(parseAmount("12,5")).toBe(12.5);
    expect(parseAmount("12.5")).toBe(12.5);
    expect(parseAmount("1.250")).toBe(1250);
    expect(parseAmount("")).toBe(0);
    expect(parseAmount("abc")).toBe(0);
  });
});

describe("dates", () => {
  it("handles month ends", () => {
    expect(endOfMonth("2026-02-10")).toBe("2026-02-28");
    expect(addMonths("2026-01-31", 1)).toBe("2026-02-28");
    expect(formatDate("2026-11-27")).toBe("27 Nov 2026");
    expect(formatDate("2026-09-01")).toBe("1 Sep 2026");
    expect(formatDateShort("2026-11-27")).toBe("27/11/2026");
    expect(formatMonth("2026-11-27")).toBe("November 2026");
    expect(describeRange({ from: "2026-11-01", to: "2026-11-30" })).toBe("1 Nov 2026 – 30 Nov 2026");
  });

  it("resolves presets and explicit ranges", () => {
    expect(presetRange("bulan-lalu", "2026-11-27")).toEqual({ from: "2026-10-01", to: "2026-10-31" });
    expect(presetRange("kuartal-ini", "2026-11-27")).toEqual({ from: "2026-10-01", to: "2026-12-31" });
    expect(presetRange("tahun-lalu", "2026-11-27")).toEqual({ from: "2025-01-01", to: "2025-12-31" });
    expect(rangeFromParams({ dari: "2026-11-01", sampai: "2026-11-15" })).toEqual({
      from: "2026-11-01", to: "2026-11-15", preset: null,
    });
    // A reversed or malformed range falls back to the preset.
    expect(rangeFromParams({ dari: "2026-11-20", sampai: "2026-11-01" }).preset).toBe("bulan-ini");
    expect(rangeFromParams({ dari: "kemarin", sampai: "2026-11-01" }).preset).toBe("bulan-ini");
  });
});
