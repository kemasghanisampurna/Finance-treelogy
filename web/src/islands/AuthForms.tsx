import { useRef, useState } from "react";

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

/**
 * New password, typed twice, with a "show" switch.
 *
 * After a refusal the caller calls `retry()`: the confirmation is emptied and the first
 * field is selected, so choosing another password is just typing it again twice.
 */
function useNewPassword() {
  const first = useRef<HTMLInputElement>(null);
  const second = useRef<HTMLInputElement>(null);
  const [visible, setVisible] = useState(false);

  function retry() {
    if (second.current) second.current.value = "";
    first.current?.focus();
    first.current?.select();
  }

  const fields = (
    <>
      <div className="space-y-1.5">
        <Label htmlFor="password">Kata sandi baru</Label>
        <Input
          ref={first}
          id="password"
          name="password"
          type={visible ? "text" : "password"}
          autoComplete="new-password"
          required
          minLength={10}
          autoFocus
          className="h-10"
        />
        <p className="text-xs text-muted-foreground">
          Minimal 10 karakter, ada huruf dan angka. Jangan pakai kata sandi yang juga Anda pakai di situs lain.
        </p>
      </div>
      <div className="space-y-1.5">
        <Label htmlFor="confirm">Ulangi kata sandi baru</Label>
        <Input
          ref={second}
          id="confirm"
          name="confirm"
          type={visible ? "text" : "password"}
          autoComplete="new-password"
          required
          minLength={10}
          className="h-10"
        />
      </div>
      <label className="flex cursor-pointer items-center gap-2 text-sm text-muted-foreground select-none">
        <input type="checkbox" checked={visible} onChange={(event) => setVisible(event.target.checked)} className="size-4 accent-primary" />
        Tampilkan kata sandi
      </label>
    </>
  );
  return { fields, retry };
}

export function PasswordForm({ email, forced }: { email: string; forced: boolean }) {
  const password = useNewPassword();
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
    password.retry();
  }

  async function signOut() {
    await auth("logout");
    window.location.assign("/masuk");
  }

  return (
    <form onSubmit={submit} className="space-y-4">
      {/* Lets password managers attach the new password to the right account. */}
      <input type="email" name="username" autoComplete="username" value={email} readOnly hidden />
      {password.fields}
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
  const password = useNewPassword();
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
    // A refused password does not end the attempt: the server keeps the session the link
    // opened, so the same form simply takes another password.
    const result = await auth("recover", { token, password: data.get("password"), confirm: data.get("confirm") });
    if (result.ok) {
      window.location.assign("/");
      return;
    }
    setError(result.error);
    setPending(false);
    password.retry();
  }

  if (!token) {
    return (
      <div className="space-y-4">
        <FormError
          title="Link sudah dibuka"
          message="Kalau Anda baru saja memakai link ini, klik Lanjutkan untuk menyelesaikan kata sandi. Kalau belum, buka lagi link dari email atau minta link baru ke pemilik atau admin."
        />
        <a href="/" className="btn btn-outline w-full">
          Lanjutkan
        </a>
      </div>
    );
  }

  return (
    <form onSubmit={submit} className="space-y-4">
      {password.fields}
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
