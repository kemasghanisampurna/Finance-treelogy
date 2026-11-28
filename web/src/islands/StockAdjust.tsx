import { useMemo, useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { go, write } from "@/lib/client";
import { formatQty, formatRupiah } from "@/lib/format";

import { NumberInput } from "./inputs";
import type { ProductRow } from "./ProductCosts";
import { FormError, Spinner, type SubmitLike } from "./ui";

/**
 * Stok opname: type the counted quantity; the difference from the books is
 * what gets posted. In "stok awal" mode only quantities are recorded, because
 * their value arrives with the opening balance of the inventory account.
 */
export default function StockAdjust({ rows, today }: { rows: ProductRow[]; today: string }) {
  const [mode, setMode] = useState<"adjustment" | "opening">("adjustment");
  const [date, setDate] = useState(today);
  const [memo, setMemo] = useState("");
  const [counted, setCounted] = useState<Record<string, number>>({});
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const changes = useMemo(
    () => rows.map((row) => ({ row, diff: counted[row.product_id] === undefined ? 0 : counted[row.product_id] - row.qty })).filter((item) => item.diff !== 0),
    [rows, counted],
  );
  const value = changes.reduce((sum, item) => sum + item.diff * item.row.unit_cost, 0);

  async function submit(event: SubmitLike) {
    event.preventDefault();
    setError(null);
    if (changes.length === 0) return setError("Belum ada stok yang berbeda dari catatan.");
    setPending(true);
    const result = await write("inventory.adjust", { date, memo, mode, lines: changes.map((item) => ({ product_id: item.row.product_id, qty: item.diff })) });
    if (!result.ok) {
      setError(result.error);
      setPending(false);
      return;
    }
    toast.success(mode === "opening" ? "Stok awal tercatat." : "Penyesuaian stok tersimpan.");
    await go("/produk");
  }

  return (
    <form onSubmit={submit} className="space-y-6" noValidate>
      <section className="card grid gap-4 p-4 md:grid-cols-4">
        <div className="space-y-1.5 md:col-span-2">
          <Label htmlFor="sa-mode">Jenis</Label>
          <select id="sa-mode" className="field" value={mode} onChange={(e) => setMode(e.target.value as typeof mode)}>
            <option value="adjustment">Stok opname (selisihnya dijurnal ke Penyesuaian Persediaan)</option>
            <option value="opening">Stok awal (hanya jumlah; nilainya diisi lewat Saldo Awal)</option>
          </select>
        </div>
        <div className="space-y-1.5"><Label htmlFor="sa-date">Tanggal</Label><Input id="sa-date" type="date" value={date} onChange={(e) => setDate(e.target.value)} /></div>
        <div className="space-y-1.5"><Label htmlFor="sa-memo">Catatan</Label><Input id="sa-memo" value={memo} onChange={(e) => setMemo(e.target.value)} maxLength={200} placeholder="Mis. Opname November" /></div>
      </section>

      <section className="card overflow-x-auto">
        <table className="tbl min-w-[720px]">
          <thead><tr><th>SKU</th><th>Nama</th><th className="right">Stok di buku</th><th className="right w-36">Stok fisik</th><th className="right">Selisih</th><th className="right">Nilai selisih</th></tr></thead>
          <tbody>
            {rows.map((row) => {
              const diff = counted[row.product_id] === undefined ? 0 : counted[row.product_id] - row.qty;
              return (
                <tr key={row.product_id} className="[&>td]:py-1.5">
                  <td className="font-mono text-xs">{row.sku}</td>
                  <td className="max-w-72 truncate">{row.name}</td>
                  <td className="right num">{formatQty(row.qty)}</td>
                  <td><NumberInput aria-label={`Stok fisik ${row.sku}`} value={counted[row.product_id] ?? row.qty} min={-1e9} onChange={(v) => setCounted((cur) => ({ ...cur, [row.product_id]: v }))} /></td>
                  <td className={`right num ${diff < 0 ? "text-negative" : diff > 0 ? "text-positive" : "text-muted-foreground"}`}>{diff === 0 ? "–" : `${diff > 0 ? "+" : ""}${formatQty(diff)}`}</td>
                  <td className="right num">{diff === 0 || mode === "opening" ? "–" : formatRupiah(diff * row.unit_cost, { parens: true })}</td>
                </tr>
              );
            })}
          </tbody>
          {mode === "adjustment" ? <tfoot><tr><td colSpan={5}>Total nilai penyesuaian ({changes.length} produk)</td><td className="right num">{formatRupiah(value, { parens: true })}</td></tr></tfoot> : null}
        </table>
      </section>

      <FormError message={error} />
      <div className="flex flex-wrap justify-end gap-2">
        <a href="/produk" className="btn btn-outline">Batal</a>
        <Button type="submit" disabled={pending}>{pending ? <Spinner /> : null}Simpan</Button>
      </div>
    </form>
  );
}
