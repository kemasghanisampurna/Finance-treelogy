import { useMemo, useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { round } from "@/lib/calc";
import { reload, write } from "@/lib/client";
import { ACCOUNT_CATEGORIES } from "@/lib/constants";
import { formatRupiah } from "@/lib/format";
import type { AccountOption } from "@/lib/types";

import { MoneyInput } from "./inputs";
import { FormError, Spinner, type SubmitLike } from "./ui";

type Row = { debit: number; credit: number };

/**
 * Saldo awal: the balance of every balance-sheet account on the day before the
 * books start here. Whatever does not balance is carried to Ekuitas Saldo Awal.
 */
export default function OpeningBalances({
  accounts, date: initialDate, lines, equityAccountId,
}: {
  accounts: AccountOption[];
  date: string;
  lines: { account_id: string; debit: number; credit: number }[];
  /** The balancing account; shown read-only. */
  equityAccountId: string | null;
}) {
  const [date, setDate] = useState(initialDate);
  const [rows, setRows] = useState<Record<string, Row>>(() =>
    Object.fromEntries(lines.filter((l) => l.account_id !== equityAccountId).map((l) => [l.account_id, { debit: l.debit, credit: l.credit }])),
  );
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const groups = useMemo(
    () =>
      ACCOUNT_CATEGORIES.filter((c) => c.class === "asset" || c.class === "liability" || c.class === "equity")
        .map((category) => ({ category, items: accounts.filter((a) => a.category === category.key && a.is_active && a.id !== equityAccountId) }))
        .filter((group) => group.items.length > 0),
    [accounts, equityAccountId],
  );
  const totals = useMemo(() => {
    const debit = round(Object.values(rows).reduce((sum, row) => sum + row.debit, 0), 2);
    const credit = round(Object.values(rows).reduce((sum, row) => sum + row.credit, 0), 2);
    return { debit, credit, diff: round(debit - credit, 2) };
  }, [rows]);
  const set = (id: string, side: "debit" | "credit", value: number) =>
    setRows((current) => ({ ...current, [id]: side === "debit" ? { debit: value, credit: value ? 0 : (current[id]?.credit ?? 0) } : { credit: value, debit: value ? 0 : (current[id]?.debit ?? 0) } }));

  async function submit(event: SubmitLike) {
    event.preventDefault();
    setError(null);
    setPending(true);
    const result = await write("opening.save", {
      date,
      lines: Object.entries(rows).filter(([, row]) => row.debit !== 0 || row.credit !== 0).map(([account_id, row]) => ({ account_id, ...row })),
    });
    setPending(false);
    if (!result.ok) return setError(result.error);
    toast.success("Opening balances saved.");
    await reload();
  }

  return (
    <form onSubmit={submit} className="space-y-6" noValidate>
      <section className="card flex flex-wrap items-end gap-4 p-4">
        <div className="space-y-1.5">
          <Label htmlFor="ob-date">Balances as of</Label>
          <Input id="ob-date" type="date" value={date} onChange={(e) => setDate(e.target.value)} className="w-auto" required />
        </div>
        <p className="max-w-xl text-muted-foreground">Usually the day before the books start. Enter the balances from your last balance sheet: assets as debit, liabilities and equity as credit.</p>
      </section>

      <section className="card overflow-x-auto">
        <table className="tbl min-w-[640px]">
          <thead><tr><th>Account</th><th className="right w-48">Debit</th><th className="right w-48">Credit</th></tr></thead>
          {groups.map(({ category, items }) => (
            <tbody key={category.key}>
              <tr><td colSpan={3} className="bg-muted/40 text-xs font-medium tracking-wide text-muted-foreground uppercase">{category.name}</td></tr>
              {items.map((account) => (
                <tr key={account.id} className="[&>td]:py-1.5">
                  <td><span className="font-mono text-xs text-muted-foreground">{account.code}</span> {account.name}</td>
                  <td><MoneyInput aria-label={`Debit ${account.name}`} value={rows[account.id]?.debit ?? 0} onChange={(v) => set(account.id, "debit", v)} placeholder="" /></td>
                  <td><MoneyInput aria-label={`Credit ${account.name}`} value={rows[account.id]?.credit ?? 0} onChange={(v) => set(account.id, "credit", v)} placeholder="" /></td>
                </tr>
              ))}
            </tbody>
          ))}
          <tfoot>
            <tr><td>Total</td><td className="right num">{formatRupiah(totals.debit)}</td><td className="right num">{formatRupiah(totals.credit)}</td></tr>
            {totals.diff !== 0 ? (
              <tr>
                <td className="font-normal text-muted-foreground">Difference, posted automatically to Opening balance equity</td>
                <td className="right num font-normal">{totals.diff < 0 ? formatRupiah(-totals.diff) : ""}</td>
                <td className="right num font-normal">{totals.diff > 0 ? formatRupiah(totals.diff) : ""}</td>
              </tr>
            ) : null}
          </tfoot>
        </table>
      </section>

      <FormError message={error} />
      <div className="flex flex-wrap justify-end gap-2">
        <a href="/akun" className="btn btn-outline">Back</a>
        <Button type="submit" disabled={pending}>{pending ? <Spinner /> : null}Save opening balances</Button>
      </div>
    </form>
  );
}
