/**
 * Server-side access to the Rust API, used from Astro pages and middleware.
 *
 * Pages ask for everything they need in one `batch` call: the API runs the
 * reads concurrently, so a page costs one HTTP hop on localhost and, in
 * wall-clock terms, one database round trip.
 */
import type { APIContext } from "astro";

/** Where the API listens. On the server this is loopback; nginx is not in the path. */
export const BACKEND = process.env.BACKEND_URL ?? import.meta.env.BACKEND_URL ?? "http://127.0.0.1:8787";

/** An API failure carrying the status and the message meant for the user. */
export class ApiError extends Error {
  constructor(
    readonly status: number,
    message: string,
  ) {
    super(message);
  }
}

type Locals = Pick<APIContext["locals"], "cookie">;

export async function backend(cookie: string, path: string, init: RequestInit = {}): Promise<Response> {
  const headers = new Headers(init.headers);
  if (cookie) headers.set("cookie", cookie);
  // Marks the request as coming from our own front end (the API's CSRF check).
  headers.set("x-requested-with", "fin");
  if (init.body) headers.set("content-type", "application/json");
  try {
    return await fetch(`${BACKEND}${path}`, { ...init, headers });
  } catch {
    throw new ApiError(503, "The data service cannot be reached right now. Try again in a moment.");
  }
}

async function unwrap<T>(response: Response): Promise<T> {
  if (response.ok) return (await response.json()) as T;
  let message = "Something went wrong on the server.";
  try {
    const body = (await response.json()) as { error?: string };
    if (body.error) message = body.error;
  } catch {
    // Not JSON: keep the generic message.
  }
  throw new ApiError(response.status, message);
}

type Call = { op: string; args?: Record<string, unknown> };

/**
 * Runs several reads at once. `calls` maps the name you want each result
 * under to the operation and its arguments; the result has the same keys.
 */
export async function batch<T extends Record<string, unknown>>(
  locals: Locals,
  calls: { [K in keyof T]: Call },
): Promise<T> {
  const body: Record<string, { op: string; args: Record<string, unknown> }> = {};
  for (const [key, call] of Object.entries<Call>(calls)) {
    body[key] = { op: call.op, args: clean(call.args ?? {}) };
  }
  return unwrap<T>(await backend(locals.cookie, "/api/batch", { method: "POST", body: JSON.stringify(body) }));
}

/** Runs one read. */
export async function query<T>(locals: Locals, op: string, args: Record<string, unknown> = {}): Promise<T> {
  return unwrap<T>(
    await backend(locals.cookie, `/api/q/${op}`, { method: "POST", body: JSON.stringify(clean(args)) }),
  );
}

/** Drops undefined/null/empty-string arguments so SQL sees them as absent. */
function clean(args: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(args)) {
    if (value !== undefined && value !== null && value !== "") out[key] = value;
  }
  return out;
}

export const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
