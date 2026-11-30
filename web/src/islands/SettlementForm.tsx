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
    if (!cashAccountId) return setError("Choose the account that received the funds.");
    if (gross <= 0) return setError("Enter the amount received or the fees.");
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
    toast.success("Payout saved.");
    await go(`/penjualan/pencairan/${result.data}`);
  }

  return (
    <form onSubmit={submit} className="space-y-6" noValidate>
      <section className="card grid gap-4 p-4 md:grid-cols-2 xl:grid-cols-4">
        <div className="space-y-1.5">
          <Label htmlFor="st-channel">Channel</Label>
          <select id="st-channel" className="field" value={channelKey} onChange={(e) => pickChannel(e.target.value)}>
            {channels.map((c) => <option key={c.channel} value={c.channel}>{c.name}</option>)}
          </select>
          {channel ? (
            <p className="text-xs text-muted-foreground">
              Not yet paid out: <span className="num font-medium text-foreground">{formatRupiah(open)}</span>
              {channel.oldest_open ? ` · oldest ${formatDate(channel.oldest_open)}` : ""}
            </p>
          ) : null}
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="st-date">Date received</Label>
          <Input id="st-date" type="date" value={date} onChange={(e) => setDate(e.target.value)} required />
        </div>
        <div className="space-y-1.5 xl:col-span-2">
          <Label htmlFor="st-cash">Deposit to<span className="text-negative"> *</span></Label>
          <AccountSelect id="st-cash" accounts={accounts} categories={["cash_bank"]} value={cashAccountId} onChange={setCashAccountId} placeholder="Choose cash/bank" />
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="st-net">Amount received in the account<span className="text-negative"> *</span></Label>
          <MoneyInput id="st-net" value={net} onChange={setNet} />
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="st-ref">Reference no.</Label>
          <Input id="st-ref" value={reference} onChange={(e) => setReference(e.target.value)} maxLength={100} placeholder="E.g. withdrawal ID" />
        </div>
        <div className="space-y-1.5 xl:col-span-2">
          <Label htmlFor="st-memo">Memo</Label>
          <Input id="st-memo" value={memo} onChange={(e) => setMemo(e.target.value)} maxLength={300} placeholder="Optional" />
        </div>
      </section>

      <section className="card">
        <header className="border-b px-4 py-3">
          <h2 className="text-base font-medium">Channel fees</h2>
          <p className="text-muted-foreground">Commission, admin fees, service fees, free-shipping programmes: the difference between the sales value and the funds that reached the account.</p>
        </header>
        <div className="overflow-x-auto">
          <table className="tbl min-w-[640px]">
            <thead><tr><th className="w-[38%]">Expense account</th><th>Description</th><th className="right w-44">Amount</th><th className="w-10"><span className="sr-only">Delete</span></th></tr></thead>
            <tbody>
              {fees.map((fee, index) => (
                <tr key={fee.key} className="[&>td]:py-2">
                  <td><AccountSelect aria-label={`Fee account ${index + 1}`} accounts={accounts} categories={["expense", "cogs", "other_expense"]} value={fee.account_id} onChange={(id) => patch(fee.key, { account_id: id })} /></td>
                  <td><Input aria-label={`Fee description ${index + 1}`} value={fee.description} onChange={(e) => patch(fee.key, { description: e.target.value })} maxLength={200} placeholder="E.g. Commission" /></td>
                  <td><MoneyInput aria-label={`Fee amount ${index + 1}`} value={fee.amount} onChange={(amount) => patch(fee.key, { amount })} /></td>
                  <td><Button type="button" variant="ghost" size="icon" aria-label={`Delete fee ${index + 1}`} disabled={fees.length === 1} onClick={() => setFees((current) => current.filter((item) => item.key !== fee.key))}><Trash2Icon /></Button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className="flex flex-wrap items-start justify-between gap-6 border-t p-4">
          <Button type="button" variant="outline" onClick={() => setFees((current) => [...current, { key: nextKey++, account_id: channel?.fee_account_id ?? null, description: "", amount: 0 }])}><PlusIcon />Add fee</Button>
          <dl className="w-full max-w-sm space-y-1.5 sm:ml-auto">
            <div className="flex justify-between gap-4"><dt className="text-muted-foreground">Amount received</dt><dd className="num">{formatRupiah(net)}</dd></div>
            <div className="flex justify-between gap-4"><dt className="text-muted-foreground">Total fees</dt><dd className="num">{formatRupiah(feeTotal)}</dd></div>
            <div className="flex justify-between gap-4 border-t pt-2 text-base font-semibold"><dt>Sales value settled</dt><dd className="num">{formatRupiah(gross)}</dd></div>
            {gross > open + 0.005 ? <p className="text-xs text-warning">Larger than the recorded channel receivable ({formatRupiah(open)}). Check the figures, or sync sales first.</p> : null}
          </dl>
        </div>
      </section>

      <section className="card space-y-3 p-4">
        <div className="flex items-center gap-2.5">
          <Switch id="st-mark" checked={markAll} onCheckedChange={setMarkAll} />
          <Label htmlFor="st-mark" className="font-normal">Mark this channel's orders as paid out</Label>
        </div>
        {markAll ? (
          <div className="flex flex-wrap items-center gap-2 text-muted-foreground">
            <Label htmlFor="st-through" className="font-normal">All orders posted up to</Label>
            <Input id="st-through" type="date" value={through} onChange={(e) => setThrough(e.target.value)} className="w-auto" />
          </div>
        ) : null}
        <p className="text-xs text-muted-foreground">This marker is used by the aged receivable report and the Channel orders tab. The receivable balance in the general ledger always goes down by the sales value settled above, whatever you choose here.</p>
      </section>

      <FormError message={error} />
      <div className="flex flex-wrap justify-end gap-2">
        <a href="/penjualan?tab=pencairan" className="btn btn-outline">Cancel</a>
        <Button type="submit" disabled={pending}>{pending ? <Spinner /> : null}Save payout</Button>
      </div>
    </form>
  );
}
