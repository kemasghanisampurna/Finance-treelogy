/**
 * The gate in front of every page.
 *
 * Asks the API who the visitor is (the API answers from memory in well under
 * a millisecond when it has seen them recently), relays any refreshed session
 * cookies back to the browser, and sends the visitor where they need to go:
 * sign in, set a password, or the no-access notice. The database repeats the
 * access check on every query; this only decides which page to show.
 */
import { defineMiddleware } from "astro:middleware";

import { backend } from "@/lib/api";
import type { Profile } from "@/lib/types";

const PUBLIC = new Set(["/masuk"]);

/** Pages anyone may open, signed in or not: an e-mailed link works whoever holds the browser. */
const OPEN = new Set(["/atur-sandi"]);

/** Applies the Set-Cookie headers the API sent to the cookie header we forward. */
function mergeCookies(header: string, setCookies: string[]): string {
  const jar = new Map<string, string>();
  for (const pair of header.split(";")) {
    const [name, ...rest] = pair.trim().split("=");
    if (name) jar.set(name, rest.join("="));
  }
  for (const line of setCookies) {
    const [pair] = line.split(";");
    const [name, ...rest] = pair.trim().split("=");
    const value = rest.join("=");
    if (!name) continue;
    if (value === "") jar.delete(name);
    else jar.set(name, value);
  }
  return [...jar].map(([name, value]) => `${name}=${value}`).join("; ");
}

export const onRequest = defineMiddleware(async (context, next) => {
  const { pathname, search } = context.url;
  // Assets and the API itself (proxied in dev) are not pages.
  if (pathname.startsWith("/_") || pathname.startsWith("/api/") || /\.[a-z0-9]+$/i.test(pathname)) {
    return next();
  }

  if (OPEN.has(pathname)) {
    const response = await next();
    response.headers.set("cache-control", "private, no-store");
    // The page URL carries a one-time token; never hand it to another site.
    response.headers.set("referrer-policy", "no-referrer");
    return response;
  }

  const incoming = context.request.headers.get("cookie") ?? "";
  let profile: Profile | null = null;
  let setCookies: string[] = [];
  let unavailable = false;

  if (incoming.includes("fin_at=") || incoming.includes("fin_rt=")) {
    try {
      const response = await backend(incoming, "/api/auth/session");
      setCookies = response.headers.getSetCookie();
      if (response.ok) profile = (await response.json()) as Profile;
      else if (response.status >= 500) unavailable = true;
    } catch {
      unavailable = true;
    }
  }

  context.locals.cookie = mergeCookies(incoming, setCookies);

  const finish = (response: Response) => {
    for (const cookie of setCookies) response.headers.append("set-cookie", cookie);
    // Per-user HTML: never stored by a shared cache.
    if (!response.headers.has("cache-control")) response.headers.set("cache-control", "private, no-store");
    return response;
  };
  const redirect = (to: string) => finish(context.redirect(to, 302));

  if (unavailable) {
    return finish(
      new Response("Layanan data sedang tidak dapat dihubungi. Muat ulang halaman sebentar lagi.", {
        status: 503,
        headers: { "content-type": "text/plain; charset=utf-8", "retry-after": "5" },
      }),
    );
  }

  const signedIn = Boolean(profile?.user_id);
  if (PUBLIC.has(pathname)) {
    return signedIn ? redirect("/") : finish(await next());
  }
  if (!signedIn) {
    const back = pathname === "/" ? "" : `?lanjut=${encodeURIComponent(pathname + search)}`;
    return redirect(`/masuk${back}`);
  }

  const member = profile!.member;
  const company = profile!.company;
  const active = Boolean(member?.is_active && company);
  if (!active) {
    return pathname === "/tanpa-akses" ? finish(await next()) : redirect("/tanpa-akses");
  }
  if (member!.must_change_password && pathname !== "/ubah-sandi") {
    return redirect("/ubah-sandi");
  }
  if (pathname === "/tanpa-akses") return redirect("/");

  context.locals.me = {
    userId: profile!.user_id!,
    email: member!.email,
    fullName: member!.full_name || member!.email,
    role: member!.role,
    companyName: company!.company_name,
    lockDate: company!.lock_date,
    booksStartDate: company!.books_start_date,
    isPkp: company!.is_pkp,
  };
  return finish(await next());
});
