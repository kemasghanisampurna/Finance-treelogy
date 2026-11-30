import { PencilIcon, PlusIcon } from "lucide-react";
import { useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { reload, write } from "@/lib/client";
import { formatDate } from "@/lib/format";

import type { Currency } from "./DocumentForm";
import { MoneyInput } from "./inputs";
import { FormError, Spinner } from "./ui";

type Draft = { code: string; name: string; symbol: string; rate: number; rate_date: string; isNew: boolean };

/**
 * Jurnal's Currency list: rupiah is the base, every other currency has a rate
 * ("Rate to base": how many rupiah one unit is worth) that new transactions start from.
 */
export default function CurrencyManager({ currencies, writable, today }: { currencies: Currency[]; writable: boolean; today: string }) {
  const [draft, setDraft] = useState<Draft | null>(null);
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function save() {
    if (!draft) return;
    setError(null);
    setPending(true);
    const result = await write("currency.save", { code: draft.code, name: draft.name, symbol: draft.symbol, rate: draft.rate, rate_date: draft.rate_date });
    setPending(false);
    if (!result.ok) return setError(result.error);
    toast.success(`${draft.code.toUpperCase()} saved.`);
    setDraft(null);
    await reload();
  }

  return (
    <div className="space-y-4">
      <div className="card overflow-hidden">
        <div className="flex flex-wrap items-center justify-between gap-3 border-b px-4 py-3">
          <p className="text-sm"><span className="text-muted-foreground">Base currency:</span> <span className="font-medium">IDR · Indonesian Rupiah</span></p>
          {writable ? <Button type="button" size="sm" onClick={() => setDraft({ code: "", name: "", symbol: "", rate: 0, rate_date: today, isNew: true })}><PlusIcon />Add currency</Button> : null}
        </div>
        <table className="tbl">
          <thead><tr><th>Currency</th><th>Symbol</th><th className="right">Base to rate</th><th className="right">Rate to base</th><th>Rate date</th><th><span className="sr-only">Edit</span></th></tr></thead>
          <tbody>
            {currencies.filter((c) => !c.is_base).map((c) => (
              <tr key={c.code}>
                <td><span className="font-medium">{c.code}</span><span className="block text-xs text-muted-foreground">{c.name}</span></td>
                <td>{c.symbol}</td>
                <td className="right num">{(1 / c.rate).toPrecision(2)}</td>
                <td className="right num font-medium">Rp {Number(c.rate).toLocaleString("id-ID", { maximumFractionDigits: 2 })}</td>
                <td className="text-muted-foreground">{formatDate(c.rate_date)}</td>
                <td className="right">
                  {writable ? (
                    <Button type="button" variant="ghost" size="sm" aria-label={`Edit ${c.code}`}
                      onClick={() => setDraft({ code: c.code, name: c.name, symbol: c.symbol, rate: Number(c.rate), rate_date: today, isNew: false })}>
                      <PencilIcon />Edit rate
                    </Button>
                  ) : null}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {draft ? (
        <form className="card grid gap-4 p-4 sm:grid-cols-2 lg:grid-cols-5" onSubmit={(e) => { e.preventDefault(); void save(); }}>
          <div className="space-y-1.5">
            <Label htmlFor="cur-code">Code</Label>
            <Input id="cur-code" value={draft.code} maxLength={3} disabled={!draft.isNew} placeholder="SGD" onChange={(e) => setDraft({ ...draft, code: e.target.value.toUpperCase() })} />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="cur-name">Name</Label>
            <Input id="cur-name" value={draft.name} maxLength={60} placeholder="Singapore Dollar" onChange={(e) => setDraft({ ...draft, name: e.target.value })} />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="cur-symbol">Symbol</Label>
            <Input id="cur-symbol" value={draft.symbol} maxLength={8} placeholder="S$" onChange={(e) => setDraft({ ...draft, symbol: e.target.value })} />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="cur-rate">Rate to base (Rp per 1)</Label>
            <MoneyInput id="cur-rate" value={draft.rate} onChange={(rate) => setDraft({ ...draft, rate })} />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="cur-date">Rate date</Label>
            <Input id="cur-date" type="date" value={draft.rate_date} onChange={(e) => setDraft({ ...draft, rate_date: e.target.value })} />
          </div>
          <div className="flex flex-wrap items-center justify-end gap-2 sm:col-span-2 lg:col-span-5">
            <FormError message={error} />
            <Button type="button" variant="outline" onClick={() => setDraft(null)}>Cancel</Button>
            <Button type="submit" disabled={pending}>{pending ? <Spinner /> : null}Save</Button>
          </div>
        </form>
      ) : null}
    </div>
  );
}
