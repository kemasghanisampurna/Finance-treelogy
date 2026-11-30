/**
 * Browser-side access to the API, used by the React islands. Same origin, so
 * the session cookies go along by themselves; the header is the CSRF marker.
 */
import type { Result } from "./types";

async function send<T>(path: string, body: unknown): Promise<Result<T>> {
  let response: Response;
  try {
    response = await fetch(path, {
      method: "POST",
      credentials: "same-origin",
      headers: { "content-type": "application/json", "x-requested-with": "fin" },
      body: JSON.stringify(body ?? {}),
    });
  } catch {
    return { ok: false, error: "Could not reach the server. Check your connection and try again." };
  }
  if (response.status === 401) {
    // The session ended in another tab or expired: back to sign-in, then return here.
    const here = window.location.pathname + window.location.search;
    window.location.assign(`/masuk?lanjut=${encodeURIComponent(here)}`);
    return { ok: false, error: "Your session has ended. Please sign in again." };
  }
  let payload: unknown = null;
  try {
    payload = await response.json();
  } catch {
    // An empty or non-JSON body: handled below by status.
  }
  if (!response.ok) {
    const message = (payload as { error?: string } | null)?.error;
    return { ok: false, error: message ?? "Something went wrong on the server. Please try again." };
  }
  return { ok: true, data: payload as T };
}

/** Runs a write operation (`/api/x/<op>`). */
export function write<T = unknown>(op: string, args: unknown = {}): Promise<Result<T>> {
  return send<T>(`/api/x/${op}`, args);
}

/** Runs a read operation from the browser (`/api/q/<op>`). */
export function read<T = unknown>(op: string, args: unknown = {}): Promise<Result<T>> {
  return send<T>(`/api/q/${op}`, args);
}

/** Auth endpoints: login, logout, password. */
export function auth<T = unknown>(action: "login" | "logout" | "password" | "recover", body: unknown = {}): Promise<Result<T>> {
  return send<T>(`/api/auth/${action}`, body);
}

/** Goes to another page through Astro's client router when it is present. */
export async function go(href: string): Promise<void> {
  try {
    const { navigate } = await import("astro:transitions/client");
    await navigate(href);
  } catch {
    window.location.assign(href);
  }
}

/** Re-renders the current page with fresh server data. */
export function reload(): Promise<void> {
  return go(window.location.pathname + window.location.search);
}
