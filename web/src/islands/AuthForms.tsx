import { useState } from "react";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { auth } from "@/lib/client";

import { FormError, Spinner, type SubmitLike } from "./ui";

/** Only ever continue to a path inside this app. */
function safeNext(next: string): string {
  return next.startsWith("/") && !next.startsWith("//") && !next.startsWith("/\\") ? next : "/";
}

export function LoginForm({ next }: { next: string }) {
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function submit(event: SubmitLike) {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    setPending(true);
    setError(null);
    const result = await auth("login", { email: data.get("email"), password: data.get("password") });
    if (result.ok) {
      // A full load: the new session cookie must reach the server-rendered shell.
      window.location.assign(safeNext(next));
      return;
    }
    setError(result.error);
    setPending(false);
  }

  return (
    <form onSubmit={submit} className="space-y-4">
      <div className="space-y-1.5">
        <Label htmlFor="email">Email</Label>
        <Input id="email" name="email" type="email" autoComplete="username" required autoFocus className="h-10" />
      </div>
      <div className="space-y-1.5">
        <Label htmlFor="password">Kata sandi</Label>
        <Input id="password" name="password" type="password" autoComplete="current-password" required className="h-10" />
      </div>
      <FormError message={error} title="Tidak bisa masuk" />
      <Button type="submit" size="lg" className="h-10 w-full" disabled={pending}>
        {pending ? <Spinner /> : null}
        Masuk
      </Button>
    </form>
  );
}

export function PasswordForm({ email, forced }: { email: string; forced: boolean }) {
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function submit(event: SubmitLike) {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    setPending(true);
    setError(null);
    const result = await auth("password", { password: data.get("password"), confirm: data.get("confirm") });
    if (result.ok) {
      window.location.assign("/");
      return;
    }
    setError(result.error);
    setPending(false);
  }

  async function signOut() {
    await auth("logout");
    window.location.assign("/masuk");
  }

  return (
    <form onSubmit={submit} className="space-y-4">
      {/* Lets password managers attach the new password to the right account. */}
      <input type="email" name="username" autoComplete="username" value={email} readOnly hidden />
      <div className="space-y-1.5">
        <Label htmlFor="password">Kata sandi baru</Label>
        <Input id="password" name="password" type="password" autoComplete="new-password" required minLength={10} autoFocus className="h-10" />
        <p className="text-xs text-muted-foreground">Minimal 10 karakter, mengandung huruf dan angka.</p>
      </div>
      <div className="space-y-1.5">
        <Label htmlFor="confirm">Ulangi kata sandi baru</Label>
        <Input id="confirm" name="confirm" type="password" autoComplete="new-password" required minLength={10} className="h-10" />
      </div>
      <FormError message={error} />
      <Button type="submit" size="lg" className="h-10 w-full" disabled={pending}>
        {pending ? <Spinner /> : null}
        Simpan kata sandi
      </Button>
      {forced ? (
        <Button type="button" variant="ghost" className="w-full" onClick={signOut}>
          Keluar
        </Button>
      ) : (
        <a href="/" className="btn btn-ghost w-full">
          Batal
        </a>
      )}
    </form>
  );
}

/**
 * Sets a password from an e-mailed one-time link (`/atur-sandi?token=…`).
 *
 * The token is read in the browser and taken out of the address bar at once, so it
 * does not linger in history or reach anything that copies the URL.
 */
export function RecoverForm() {
  const [token] = useState(() => {
    if (typeof window === "undefined") return "";
    const value = new URLSearchParams(window.location.search).get("token") ?? "";
    if (value) window.history.replaceState(null, "", window.location.pathname);
    return value;
  });
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function submit(event: SubmitLike) {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    setPending(true);
    setError(null);
    const result = await auth("recover", { token, password: data.get("password"), confirm: data.get("confirm") });
    // Signed in either way once the link was valid; the app routes on from "/".
    if (result.ok) {
      window.location.assign("/");
      return;
    }
    setError(result.error);
    setPending(false);
  }

  if (!token) {
    return (
      <div className="space-y-4">
        <FormError message="Link tidak lengkap. Buka lagi link dari email, atau minta link baru ke pemilik atau admin." />
        <a href="/masuk" className="btn btn-outline w-full">
          Ke halaman masuk
        </a>
      </div>
    );
  }

  return (
    <form onSubmit={submit} className="space-y-4">
      <div className="space-y-1.5">
        <Label htmlFor="password">Kata sandi baru</Label>
        <Input id="password" name="password" type="password" autoComplete="new-password" required minLength={10} autoFocus className="h-10" />
        <p className="text-xs text-muted-foreground">Minimal 10 karakter, mengandung huruf dan angka.</p>
      </div>
      <div className="space-y-1.5">
        <Label htmlFor="confirm">Ulangi kata sandi baru</Label>
        <Input id="confirm" name="confirm" type="password" autoComplete="new-password" required minLength={10} className="h-10" />
      </div>
      <FormError message={error} />
      <Button type="submit" size="lg" className="h-10 w-full" disabled={pending}>
        {pending ? <Spinner /> : null}
        Simpan dan masuk
      </Button>
    </form>
  );
}

export function SignOutButton() {
  return (
    <Button
      variant="outline"
      className="w-full"
      onClick={async () => {
        await auth("logout");
        window.location.assign("/masuk");
      }}
    >
      Keluar dan masuk dengan akun lain
    </Button>
  );
}
