import { useMemo, useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { reload, write } from "@/lib/client";
import { formatAmount, formatQty } from "@/lib/format";

import { MoneyInput } from "./inputs";
import { FormError, Spinner } from "./ui";

export type ProductRow = {
  product_id: string; sku: string; name: string; kind: string; unit: string; is_active: boolean; track_inventory: boolean;
  unit_cost: number; sell_price: number; qty: number; value: number;
};

/** A row of the product list (products.list): the inventory row plus what Jurnal shows beside it. */
export type ProductListRow = ProductRow & { category: string; min_stock: number; buy_price: number; last_buy_price: number | null };

const KIND: Record<string, string> = { goods: "Barang", bundle: "Bundel", service: "Jasa" };

/**
 * The product list with the unit cost (HPP) editable in place, because
 * filling in costs for the whole catalogue is the first job after go-live.
 * A bundle's cost is the sum of its components and cannot be typed.
 */
export default function ProductCosts({ rows, writable }: { rows: ProductListRow[]; writable: boolean }) {
  const [costs, setCosts] = useState<Record<string, number>>({});
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const changed = useMemo(() => rows.filter((row) => costs[row.product_id] !== undefined && costs[row.product_id] !== row.unit_cost), [rows, costs]);

  async function save() {
    setPending(true);
    setError(null);
    for (const row of changed) {
      const result = await write("product.set_cost", { id: row.product_id, unit_cost: costs[row.product_id] });
      if (!result.ok) {
        setError(`${row.sku}: ${result.error}`);
        setPending(false);
        return;
      }
    }
    toast.success(`HPP ${changed.length} produk tersimpan. Jalankan "Hitung ulang HPP" agar penjualan yang sudah dibukukan ikut diperbarui.`);
    setCosts({});
    setPending(false);
    await reload();
  }

  return (
    <div>
      <div className="overflow-x-auto">
        <table className="tbl">
          <thead>
            <tr>
              <th>Nama produk</th><th>Kode</th><th>Kategori</th><th className="right">Total stok</th><th className="right">Stok minimum</th>
              <th>Satuan</th><th className="right w-44">Harga rata-rata (HPP)</th><th className="right">Harga beli terakhir</th>
              <th className="right">Harga beli</th><th className="right">Harga jual</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((row) => (
              <tr key={row.product_id} className={row.is_active ? undefined : "text-muted-foreground"}>
                <td className="max-w-72">
                  <a href={`/produk/${row.product_id}`} className="rowlink block truncate">{row.name}</a>
                  <span className="text-xs text-muted-foreground">{KIND[row.kind] ?? row.kind}{row.is_active ? "" : " · nonaktif"}</span>
                </td>
                <td className="font-mono text-xs">{row.sku}</td>
                <td className="max-w-40 truncate">{row.category || "–"}</td>
                <td className={`right num ${row.track_inventory && row.qty <= 0 ? "text-negative" : row.track_inventory && row.min_stock > 0 && row.qty <= row.min_stock ? "text-warning" : ""}`}>
                  {row.track_inventory ? formatQty(row.qty) : "–"}
                </td>
                <td className="right num">{row.track_inventory && row.min_stock > 0 ? formatQty(row.min_stock) : "–"}</td>
                <td>{row.unit}</td>
                <td className="right">
                  {writable && row.kind === "goods" ? (
                    <MoneyInput aria-label={`HPP ${row.sku}`} value={costs[row.product_id] ?? row.unit_cost} onChange={(value) => setCosts((current) => ({ ...current, [row.product_id]: value }))} className={row.unit_cost === 0 && costs[row.product_id] === undefined ? "border-warning" : undefined} />
                  ) : (
                    <span className="num" title={row.kind === "bundle" ? "Jumlah HPP komponennya" : undefined}>{row.kind === "service" ? "–" : formatAmount(row.unit_cost)}</span>
                  )}
                </td>
                <td className="right num">{row.last_buy_price ? formatAmount(row.last_buy_price) : "–"}</td>
                <td className="right num">{row.buy_price ? formatAmount(row.buy_price) : "–"}</td>
                <td className="right num">{row.sell_price ? formatAmount(row.sell_price) : "–"}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {changed.length > 0 || error ? (
        <div className="sticky bottom-0 flex flex-wrap items-center justify-between gap-3 border-t bg-card p-3">
          <div className="min-w-0 flex-1">{error ? <FormError message={error} title="Gagal menyimpan" /> : <p className="text-muted-foreground">{changed.length} HPP diubah, belum disimpan.</p>}</div>
          <div className="flex gap-2">
            <Button type="button" variant="outline" onClick={() => setCosts({})} disabled={pending}>Batalkan perubahan</Button>
            <Button type="button" onClick={save} disabled={pending || changed.length === 0}>{pending ? <Spinner /> : null}Simpan HPP</Button>
          </div>
        </div>
      ) : null}
    </div>
  );
}

/** Re-costs booked channel sales with the current unit costs, a batch at a time. */
export function RecostButton({ from }: { from: string }) {
  const [running, setRunning] = useState(false);
  const [remaining, setRemaining] = useState<number | null>(null);

  async function run() {
    setRunning(true);
    const startedAt = new Date().toISOString();
    for (let round = 0; round < 400; round += 1) {
      const result = await write<{ processed: number; remaining: number }>("recost.run", { from, started_at: startedAt, limit: 250 });
      if (!result.ok) {
        toast.error(result.error);
        setRunning(false);
        return;
      }
      setRemaining(result.data.remaining);
      if (result.data.remaining === 0) break;
    }
    toast.success("HPP penjualan sudah dihitung ulang dengan harga pokok terbaru.");
    setRunning(false);
    setRemaining(null);
    await reload();
  }

  return (
    <button type="button" className="btn btn-outline" onClick={run} disabled={running} title="Terapkan HPP produk saat ini ke penjualan kanal yang sudah dibukukan (periode yang belum ditutup)">
      {running ? <Spinner /> : null}
      {running ? (remaining ? `Menghitung… sisa ${formatAmount(remaining)}` : "Menghitung…") : "Hitung ulang HPP"}
    </button>
  );
}
