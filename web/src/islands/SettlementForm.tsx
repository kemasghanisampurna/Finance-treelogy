import { PlusIcon, Trash2Icon } from "lucide-react";
import { useMemo, useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { round } from "@/lib/calc";
import { go, write } from "@/lib/client";
import { formatDate, formatRupiah } from "@/lib/format";
import type { AccountOption, Channel } from "@/lib/types";

import { AccountSelect } from "./combobox";
import { MoneyInput } from "./inputs";
import { FormError, Spinner, type SubmitLike } from "./ui";

type Fee = { key: number; account_id: string | null; description: string; amount: number };
let nextKey = 1;

/**
 * Pencairan dana: what reached the bank plus what the channel kept. Together
 * they are the sales value that leaves the channel's receivable.
 */
export default function SettlementForm({ channels, accounts, today, defaultChannel }: { channels: Channel[]; accounts: AccountOption[]; today: string; defaultChannel?: string }) {
  const [channelKey, setChannelKey] = useState(defaultChannel && channels.some((c) => c.channel === defaultChannel) ? defaultChannel : (channels[0]?.channel ?? ""));
  const channel = channels.find((c) => c.channel === channelKey);
  const [date, setDate] = useState(today);
  const [cashAccountId, setCashAccountId] = useState<string | null>(null);
  const [net, setNet] = useState(0);
  const [fees, setFees] = useState<Fee[]>([{ key: nextKey++, account_id: channel?.fee_account_id ?? null, description: "", amount: 0 }]);
  const [markAll, setMarkAll] = useState(true);
  const [through, setThrough] = useState(today);
  const [reference, setReference] = useState("");
  const [memo, setMemo] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const feeTotal = useMemo(() => round(fees.reduce((sum, fee) => sum + fee.amount, 0), 2), [fees]);
  const gross = round(net + feeTotal, 2);
  const open = channel?.open_gross ?? 0;
  const patch = (key: number, changes: Partial<Fee>) => setFees((current) => current.map((fee) => (fee.key === key ? { ...fee, ...changes } : fee)));

  function pickChannel(key: string) {
    setChannelKey(key);
    const next = channels.find((c) => c.channel === key);
    // Follow the channel's default fee account on rows the user has not filled in.
    setFees((current) => current.map((fee) => (fee.amount === 0 ? { ...fee, account_id: next?.fee_account_id ?? null } : fee)));
  }

  async function submit(event: SubmitLike) {
    event.preventDefault();
    setError(null);
    if (!cashAccountId) return setError("Pilih rekening yang menerima dana.");
    if (gross <= 0) return setError("Isi dana yang diterima atau potongannya.");
    setPending(true);
    const result = await write<string>("settlement.save", {
      channel: channelKey, date, cash_account_id: cashAccountId, net_amount: net,
      fees: fees.filter((fee) => fee.amount !== 0), mark_through: markAll ? through : null, reference, memo,
    });
    if (!result.ok) {
      setError(result.error);
      setPending(false);
      return;
    }
    toast.success("Pencairan tersimpan.");
    await go(`/penjualan/pencairan/${result.data}`);
  }

  return (
    <form onSubmit={submit} className="space-y-6" noValidate>
      <section className="card grid gap-4 p-4 md:grid-cols-2 xl:grid-cols-4">
        <div className="space-y-1.5">
          <Label htmlFor="st-channel">Kanal</Label>
          <select id="st-channel" className="field" value={channelKey} onChange={(e) => pickChannel(e.target.value)}>
            {channels.map((c) => <option key={c.channel} value={c.channel}>{c.name}</option>)}
          </select>
          {channel ? (
            <p className="text-xs text-muted-foreground">
              Belum dicairkan: <span className="num font-medium text-foreground">{formatRupiah(open)}</span>
              {channel.oldest_open ? ` · tertua ${formatDate(channel.oldest_open)}` : ""}
            </p>
          ) : null}
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="st-date">Tanggal dana masuk</Label>
          <Input id="st-date" type="date" value={date} onChange={(e) => setDate(e.target.value)} required />
        </div>
        <div className="space-y-1.5 xl:col-span-2">
          <Label htmlFor="st-cash">Masuk ke rekening<span className="text-negative"> *</span></Label>
          <AccountSelect id="st-cash" accounts={accounts} categories={["cash_bank"]} value={cashAccountId} onChange={setCashAccountId} placeholder="Pilih kas/bank" />
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="st-net">Dana diterima di rekening<span className="text-negative"> *</span></Label>
          <MoneyInput id="st-net" value={net} onChange={setNet} />
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="st-ref">No. referensi</Label>
          <Input id="st-ref" value={reference} onChange={(e) => setReference(e.target.value)} maxLength={100} placeholder="Mis. ID penarikan saldo" />
        </div>
        <div className="space-y-1.5 xl:col-span-2">
          <Label htmlFor="st-memo">Catatan</Label>
          <Input id="st-memo" value={memo} onChange={(e) => setMemo(e.target.value)} maxLength={300} placeholder="Opsional" />
        </div>
      </section>

      <section className="card">
        <header className="border-b px-4 py-3">
          <h2 className="text-base font-medium">Potongan kanal</h2>
          <p className="text-muted-foreground">Komisi, biaya admin, biaya layanan, program gratis ongkir: selisih antara nilai penjualan dan dana yang masuk rekening.</p>
        </header>
        <div className="overflow-x-auto">
          <table className="tbl min-w-[640px]">
            <thead><tr><th className="w-[38%]">Akun beban</th><th>Keterangan</th><th className="right w-44">Jumlah</th><th className="w-10"><span className="sr-only">Hapus</span></th></tr></thead>
            <tbody>
              {fees.map((fee, index) => (
                <tr key={fee.key} className="[&>td]:py-2">
                  <td><AccountSelect aria-label={`Akun potongan ${index + 1}`} accounts={accounts} categories={["expense", "cogs", "other_expense"]} value={fee.account_id} onChange={(id) => patch(fee.key, { account_id: id })} /></td>
                  <td><Input aria-label={`Keterangan potongan ${index + 1}`} value={fee.description} onChange={(e) => patch(fee.key, { description: e.target.value })} maxLength={200} placeholder="Mis. Komisi" /></td>
                  <td><MoneyInput aria-label={`Jumlah potongan ${index + 1}`} value={fee.amount} onChange={(amount) => patch(fee.key, { amount })} /></td>
                  <td><Button type="button" variant="ghost" size="icon" aria-label={`Hapus potongan ${index + 1}`} disabled={fees.length === 1} onClick={() => setFees((current) => current.filter((item) => item.key !== fee.key))}><Trash2Icon /></Button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className="flex flex-wrap items-start justify-between gap-6 border-t p-4">
          <Button type="button" variant="outline" onClick={() => setFees((current) => [...current, { key: nextKey++, account_id: channel?.fee_account_id ?? null, description: "", amount: 0 }])}><PlusIcon />Tambah potongan</Button>
          <dl className="w-full max-w-sm space-y-1.5 sm:ml-auto">
            <div className="flex justify-between gap-4"><dt className="text-muted-foreground">Dana diterima</dt><dd className="num">{formatRupiah(net)}</dd></div>
            <div className="flex justify-between gap-4"><dt className="text-muted-foreground">Total potongan</dt><dd className="num">{formatRupiah(feeTotal)}</dd></div>
            <div className="flex justify-between gap-4 border-t pt-2 text-base font-semibold"><dt>Nilai penjualan yang dilunasi</dt><dd className="num">{formatRupiah(gross)}</dd></div>
            {gross > open + 0.005 ? <p className="text-xs text-warning">Lebih besar dari piutang kanal yang tercatat ({formatRupiah(open)}). Periksa angkanya, atau sinkronkan penjualan terlebih dahulu.</p> : null}
          </dl>
        </div>
      </section>

      <section className="card space-y-3 p-4">
        <div className="flex items-center gap-2.5">
          <Switch id="st-mark" checked={markAll} onCheckedChange={setMarkAll} />
          <Label htmlFor="st-mark" className="font-normal">Tandai pesanan kanal ini sebagai sudah dicairkan</Label>
        </div>
        {markAll ? (
          <div className="flex flex-wrap items-center gap-2 text-muted-foreground">
            <Label htmlFor="st-through" className="font-normal">Semua pesanan yang dibukukan sampai</Label>
            <Input id="st-through" type="date" value={through} onChange={(e) => setThrough(e.target.value)} className="w-auto" />
          </div>
        ) : null}
        <p className="text-xs text-muted-foreground">Penanda ini dipakai laporan umur piutang dan tab Pesanan kanal. Saldo piutang di buku besar selalu berkurang sebesar nilai penjualan yang dilunasi di atas, apa pun pilihan ini.</p>
      </section>

      <FormError message={error} />
      <div className="flex flex-wrap justify-end gap-2">
        <a href="/penjualan?tab=pencairan" className="btn btn-outline">Batal</a>
        <Button type="submit" disabled={pending}>{pending ? <Spinner /> : null}Simpan pencairan</Button>
      </div>
    </form>
  );
}
