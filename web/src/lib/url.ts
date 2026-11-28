import { first, isISODate, presetRange, type DateRange } from "./format";

/** The current URL with some query params changed. Paging restarts unless `hal` is set explicitly. */
export function hrefWith(url: URL, changes: Record<string, string | number | null | undefined>): string {
  const params = new URLSearchParams(url.search);
  if (!("hal" in changes)) params.delete("hal");
  for (const [key, value] of Object.entries(changes)) {
    if (value === null || value === undefined || value === "") params.delete(key);
    else params.set(key, String(value));
  }
  const query = params.toString();
  return query ? `${url.pathname}?${query}` : url.pathname;
}

export function param(url: URL, key: string): string {
  return url.searchParams.get(key)?.trim() ?? "";
}

export function pageOf(url: URL): number {
  const page = Number(url.searchParams.get("hal"));
  return Number.isInteger(page) && page > 0 ? page : 1;
}

/** Period from ?dari=&sampai= or ?periode=, defaulting to the given preset. */
export function rangeOf(url: URL, fallback = "bulan-ini"): DateRange & { preset: string | null } {
  const from = first(url.searchParams.get("dari") ?? undefined);
  const to = first(url.searchParams.get("sampai") ?? undefined);
  if (isISODate(from) && isISODate(to) && from <= to) return { from, to, preset: null };
  const preset = url.searchParams.get("periode") ?? fallback;
  return { ...presetRange(preset), preset };
}

/** A single "as of" date from ?per=, defaulting to today. */
export function asOf(url: URL, today: string): string {
  const value = url.searchParams.get("per");
  return isISODate(value) ? value : today;
}
