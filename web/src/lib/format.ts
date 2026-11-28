/**
 * Money, numbers and dates the way an Indonesian finance team reads them.
 * Everything is pure and safe to import from Server and Client Components.
 */

export const TIME_ZONE = "Asia/Jakarta";

const rupiahWhole = new Intl.NumberFormat("id-ID", { maximumFractionDigits: 0 });
const rupiahCents = new Intl.NumberFormat("id-ID", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const quantity = new Intl.NumberFormat("id-ID", { maximumFractionDigits: 4 });
const compact = new Intl.NumberFormat("id-ID", { notation: "compact", maximumFractionDigits: 1 });

export function toNumber(value: unknown): number {
  // `|| 0` also folds negative zero, which would otherwise print as "-0".
  if (typeof value === "number") return Number.isFinite(value) ? value || 0 : 0;
  if (typeof value === "string" && value.trim() !== "") {
    const parsed = Number(value);
    return Number.isFinite(parsed) ? parsed : 0;
  }
  return 0;
}

/** "1.250.000" — cents are shown only when there are any. */
export function formatAmount(value: unknown): string {
  const n = toNumber(value);
  const rounded = Math.round(n * 100) / 100 || 0;
  return Number.isInteger(rounded) ? rupiahWhole.format(rounded) : rupiahCents.format(rounded);
}

/** "Rp 1.250.000"; negatives as "(Rp 1.250.000)" when accounting style is asked for. */
export function formatRupiah(value: unknown, options: { parens?: boolean } = {}): string {
  const n = toNumber(value);
  if (n < 0) {
    return options.parens ? `(Rp ${formatAmount(-n)})` : `-Rp ${formatAmount(-n)}`;
  }
  return `Rp ${formatAmount(n)}`;
}

/** "Rp 1,2 jt" for chart axes and tight cards. */
export function formatRupiahCompact(value: unknown): string {
  const n = toNumber(value);
  return `${n < 0 ? "-" : ""}Rp ${compact.format(Math.abs(n))}`;
}

export function formatQty(value: unknown): string {
  return quantity.format(toNumber(value));
}

export function formatPercent(value: number, digits = 1): string {
  if (!Number.isFinite(value)) return "–";
  return `${value.toLocaleString("id-ID", { minimumFractionDigits: digits, maximumFractionDigits: digits })}%`;
}

/** Parses what a person types into a money field: "1.250.000", "1250000,50", "1,250,000". */
export function parseAmount(input: string): number {
  const cleaned = input.replace(/[^\d,.-]/g, "");
  if (cleaned === "" || cleaned === "-") return 0;
  const commas = cleaned.split(",").length - 1;
  const dots = cleaned.split(".").length - 1;
  let normalized = cleaned;
  if (commas > 0 && dots > 0) {
    // Whichever mark comes last is the decimal mark; the other groups thousands.
    normalized =
      cleaned.lastIndexOf(",") > cleaned.lastIndexOf(".")
        ? cleaned.replace(/\./g, "").replace(",", ".")
        : cleaned.replace(/,/g, "");
  } else if (commas > 1) {
    normalized = cleaned.replace(/,/g, "");
  } else if (commas === 1) {
    // Indonesian decimal comma: "12,5".
    normalized = cleaned.replace(",", ".");
  } else if (dots > 1) {
    normalized = cleaned.replace(/\./g, "");
  } else if (dots === 1) {
    // "1.250" is a thousand two hundred fifty; "12.5" is a decimal.
    const decimals = cleaned.length - cleaned.indexOf(".") - 1;
    if (decimals === 3) normalized = cleaned.replace(".", "");
  }
  const parsed = Number(normalized);
  return Number.isFinite(parsed) ? parsed : 0;
}

/* ------------------------------------------------------------------ dates */

/** Today in Jakarta as YYYY-MM-DD. */
export function todayISO(): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: TIME_ZONE }).format(new Date());
}

export function isISODate(value: unknown): value is string {
  return typeof value === "string" && /^\d{4}-\d{2}-\d{2}$/.test(value) && !Number.isNaN(Date.parse(`${value}T00:00:00Z`));
}

function utc(iso: string): Date {
  return new Date(`${iso.slice(0, 10)}T00:00:00Z`);
}

function iso(date: Date): string {
  return date.toISOString().slice(0, 10);
}

export function addDays(isoDate: string, days: number): string {
  const d = utc(isoDate);
  d.setUTCDate(d.getUTCDate() + days);
  return iso(d);
}

export function addMonths(isoDate: string, months: number): string {
  const d = utc(isoDate);
  const day = d.getUTCDate();
  d.setUTCDate(1);
  d.setUTCMonth(d.getUTCMonth() + months);
  const last = new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + 1, 0)).getUTCDate();
  d.setUTCDate(Math.min(day, last));
  return iso(d);
}

export function startOfMonth(isoDate: string): string {
  return `${isoDate.slice(0, 7)}-01`;
}

export function endOfMonth(isoDate: string): string {
  const d = utc(startOfMonth(isoDate));
  d.setUTCMonth(d.getUTCMonth() + 1);
  d.setUTCDate(0);
  return iso(d);
}

export function startOfYear(isoDate: string): string {
  return `${isoDate.slice(0, 4)}-01-01`;
}

export function daysBetween(fromISO: string, toISO: string): number {
  return Math.round((utc(toISO).getTime() - utc(fromISO).getTime()) / 86_400_000);
}

const dateLong = new Intl.DateTimeFormat("id-ID", { day: "numeric", month: "short", year: "numeric", timeZone: "UTC" });
const dateShort = new Intl.DateTimeFormat("id-ID", { day: "2-digit", month: "2-digit", year: "numeric", timeZone: "UTC" });
const monthYear = new Intl.DateTimeFormat("id-ID", { month: "long", year: "numeric", timeZone: "UTC" });
const monthShort = new Intl.DateTimeFormat("id-ID", { month: "short", year: "2-digit", timeZone: "UTC" });
const dateTime = new Intl.DateTimeFormat("id-ID", {
  day: "numeric", month: "short", year: "numeric", hour: "2-digit", minute: "2-digit", timeZone: TIME_ZONE,
});

/** "27 Nov 2026" from a YYYY-MM-DD date. */
export function formatDate(value: string | null | undefined): string {
  if (!value) return "–";
  return dateLong.format(utc(value));
}

/** "27/11/2026" */
export function formatDateShort(value: string | null | undefined): string {
  if (!value) return "–";
  return dateShort.format(utc(value));
}

export function formatMonth(value: string): string {
  return monthYear.format(utc(value));
}

export function formatMonthShort(value: string): string {
  return monthShort.format(utc(value));
}

/** "27 Nov 2026 15.02" from a timestamp, shown in Jakarta time. */
export function formatDateTime(value: string | null | undefined): string {
  if (!value) return "–";
  return dateTime.format(new Date(value));
}

/* ------------------------------------------------------------ date ranges */

export type DateRange = { from: string; to: string };

export const RANGE_PRESETS = [
  { key: "bulan-ini", label: "Bulan ini" },
  { key: "bulan-lalu", label: "Bulan lalu" },
  { key: "30-hari", label: "30 hari terakhir" },
  { key: "kuartal-ini", label: "Kuartal ini" },
  { key: "tahun-ini", label: "Tahun ini" },
  { key: "tahun-lalu", label: "Tahun lalu" },
] as const;

export type RangePresetKey = (typeof RANGE_PRESETS)[number]["key"];

export function presetRange(key: string, today = todayISO()): DateRange {
  switch (key) {
    case "bulan-lalu": {
      const first = addMonths(startOfMonth(today), -1);
      return { from: first, to: endOfMonth(first) };
    }
    case "30-hari":
      return { from: addDays(today, -29), to: today };
    case "kuartal-ini": {
      const month = Number(today.slice(5, 7));
      const first = `${today.slice(0, 4)}-${String(month - ((month - 1) % 3)).padStart(2, "0")}-01`;
      return { from: first, to: endOfMonth(addMonths(first, 2)) };
    }
    case "tahun-ini":
      return { from: startOfYear(today), to: `${today.slice(0, 4)}-12-31` };
    case "tahun-lalu": {
      const year = Number(today.slice(0, 4)) - 1;
      return { from: `${year}-01-01`, to: `${year}-12-31` };
    }
    default:
      return { from: startOfMonth(today), to: endOfMonth(today) };
  }
}

/** Reads ?dari=&sampai=&periode= from a page's search params, falling back to this month. */
export function rangeFromParams(
  params: Record<string, string | string[] | undefined>,
  fallback: RangePresetKey = "bulan-ini",
): DateRange & { preset: string | null } {
  const from = first(params.dari);
  const to = first(params.sampai);
  if (isISODate(from) && isISODate(to) && from <= to) return { from, to, preset: null };
  const preset = first(params.periode) ?? fallback;
  return { ...presetRange(preset), preset };
}

export function first(value: string | string[] | undefined): string | undefined {
  return Array.isArray(value) ? value[0] : value;
}

export function describeRange(range: DateRange): string {
  return range.from === range.to ? formatDate(range.from) : `${formatDate(range.from)} – ${formatDate(range.to)}`;
}
