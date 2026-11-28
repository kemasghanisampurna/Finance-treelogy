import { useEffect, useMemo, useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { round } from "@/lib/calc";
import { go, read, write } from "@/lib/client";
import { formatDate, formatRupiah } from "@/lib/format";

import { MoneyInput } from "./inputs";
import { FormError, Spinner, type SubmitLike } from "./ui";

type Line = { id: number; date: string; entry_id: string; entry_no: string; memo: string; description: string; debit: number; credit: number };
type Workspace = { reconciled_balance: number; book_balance: number; lines: Line[] };

/**
 * Rekonsiliasi bank: tick the ledger lines that appear on the bank statement
 * until they add up to the statement's closing balance.
 */
export default function ReconcileForm({ accountId, accountName, today }: { accountId: string; accountName: string; today: string }) {
  const [date, setDate] = useState(today);
  const [balance, setBalance] = useState(0);
  const [note, setNote] = useState("");
  const [workspace, setWorkspace] = useState<Workspace | null>(null);
  const [picked, setPicked] = useState<Set<number>>(new Set());
  const [loading, setLoading] = useState(true);
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let stale = false;
    setLoading(true);
    void read<Workspace>("recon.workspace", { account_id: accountId, statement_date: date }).then((result) => {
      if (stale) return;
      setLoading(false);
      if (!result.ok) return setError(result.error);
      setError(null);
      setWorkspace(result.data);
      // Keep ticks for lines that are still in range.
      setPicked((current) => new Set(result.data.lines.filter((line) => current.has(line.id)).map((line) => line.id)));
    });
    return () => {
      stale = true;
    };
  }, [accountId, date]);

  const lines = workspace?.lines ?? [];
  const cleared = useMemo(
    () => round((workspace?.reconciled_balance ?? 0) + lines.filter((line) => picked.has(line.id)).reduce((sum, line) => sum + line.debit - line.credit, 0), 2),
    [workspace, lines, picked],
  );
  const diff = round(balance - cleared, 2);
  const allPicked = lines.length > 0 && picked.size === lines.length;

  function toggle(id: number, on: boolean) {
    setPicked((current) => {
      const next = new Set(current);
      if (on) next.add(id);
      else next.delete(id);
      return next;
    });
  }

  async function submit(event: SubmitLike) {
    event.preventDefault();
    setError(null);
    if (diff !== 0) return setError(`Belum cocok: selisih ${formatRupiah(Math.abs(diff))}.`);
    setPending(true);
    const result = await write("recon.save", { account_id: accountId, statement_date: date, statement_balance: balance, note, line_ids: [...picked] });
    if (!result.ok) {
      setError(result.error);
      setPending(false);
      return;
    }
    toast.success(`Rekonsiliasi ${accountName} per ${formatDate(date)} tersimpan.`);
    await go(`/kas-bank/${accountId}`);
  }

  return (
    <form onSubmit={submit} className="space-y-6" noValidate>
      <section className="card grid gap-4 p-4 md:grid-cols-4">
        <div className="space-y-1.5">
          <Label htmlFor="rc-date">Tanggal rekening koran</Label>
          <Input id="rc-date" type="date" value={date} max={today} onChange={(e) => e.target.value && setDate(e.target.value)} />
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="rc-balance">Saldo akhir di rekening koran</Label>
          <MoneyInput id="rc-balance" value={balance} onChange={setBalance} allowNegative />
        </div>
        <div className="space-y-1.5 md:col-span-2">
          <Label htmlFor="rc-note">Catatan</Label>
          <Input id="rc-note" value={note} onChange={(e) => setNote(e.target.value)} maxLength={200} placeholder="Opsional" />
        </div>
      </section>

      <section className="card grid gap-4 p-4 sm:grid-cols-4">
        <div><p className="text-xs text-muted-foreground">Saldo buku s/d tanggal ini</p><p className="num text-lg font-semibold">{formatRupiah(workspace?.book_balance ?? 0)}</p></div>
        <div><p className="text-xs text-muted-foreground">Sudah direkonsiliasi sebelumnya</p><p className="num text-lg font-semibold">{formatRupiah(workspace?.reconciled_balance ?? 0)}</p></div>
        <div><p className="text-xs text-muted-foreground">Dicentang + sebelumnya</p><p className="num text-lg font-semibold">{formatRupiah(cleared)}</p></div>
        <div><p className="text-xs text-muted-foreground">Selisih dengan rekening koran</p><p className={`num text-lg font-semibold ${diff === 0 ? "text-positive" : "text-negative"}`}>{formatRupiah(diff)}</p></div>
      </section>

      <section className="card overflow-x-auto" aria-busy={loading}>
        {lines.length > 0 ? (
          <table className="tbl min-w-[720px]">
            <thead>
              <tr>
                <th className="w-10"><Checkbox aria-label="Centang semua" checked={allPicked} onCheckedChange={(on) => setPicked(on ? new Set(lines.map((line) => line.id)) : new Set())} /></th>
                <th>Tanggal</th><th>Jurnal</th><th>Keterangan</th><th className="right">Masuk</th><th className="right">Keluar</th>
              </tr>
            </thead>
            <tbody>
              {lines.map((line) => (
                <tr key={line.id}>
                  <td><Checkbox aria-label={`Cocok dengan rekening koran: ${line.memo}`} checked={picked.has(line.id)} onCheckedChange={(on) => toggle(line.id, Boolean(on))} /></td>
                  <td className="whitespace-nowrap">{formatDate(line.date)}</td>
                  <td><a href={`/jurnal/${line.entry_id}`} className="rowlink font-mono text-xs">{line.entry_no}</a></td>
                  <td className="text-muted-foreground">{line.memo || line.description}</td>
                  <td className="right num">{line.debit ? formatRupiah(line.debit).replace("Rp ", "") : "–"}</td>
                  <td className="right num">{line.credit ? formatRupiah(line.credit).replace("Rp ", "") : "–"}</td>
                </tr>
              ))}
            </tbody>
          </table>
        ) : (
          <p className="p-6 text-center text-muted-foreground">{loading ? "Memuat transaksi…" : "Tidak ada transaksi yang belum direkonsiliasi sampai tanggal ini."}</p>
        )}
      </section>

      <FormError message={error} />
      <div className="flex flex-wrap justify-end gap-2">
        <a href={`/kas-bank/${accountId}`} className="btn btn-outline">Batal</a>
        <Button type="submit" disabled={pending || loading || diff !== 0}>{pending ? <Spinner /> : null}Simpan rekonsiliasi</Button>
      </div>
    </form>
  );
}
