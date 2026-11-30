import { PlusIcon, Trash2Icon } from "lucide-react";
import { useMemo, useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { round } from "@/lib/calc";
import { go, write } from "@/lib/client";
import { formatRupiah } from "@/lib/format";
import type { AccountOption, JournalEntry } from "@/lib/types";

import { AccountSelect } from "./combobox";
import { MoneyInput } from "./inputs";
import { FormError, Spinner, type SubmitLike } from "./ui";

type Line = { key: number; account_id: string | null; description: string; debit: number; credit: number };

let nextKey = 1;
const blank = (): Line => ({ key: nextKey++, account_id: null, description: "", debit: 0, credit: 0 });

/** Jurnal umum: free debit/credit lines that must balance before they can be saved. */
export default function JournalForm({ accounts, today, initial }: { accounts: AccountOption[]; today: string; initial?: JournalEntry }) {
  const [date, setDate] = useState(initial?.date ?? today);
  const [memo, setMemo] = useState(initial?.memo ?? "");
  const [lines, setLines] = useState<Line[]>(() =>
    initial ? initial.lines.map((l) => ({ key: nextKey++, account_id: l.account_id, description: l.description, debit: l.debit, credit: l.credit })) : [blank(), blank()],
  );
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const totals = useMemo(() => {
    const debit = round(lines.reduce((sum, line) => sum + line.debit, 0), 2);
    const credit = round(lines.reduce((sum, line) => sum + line.credit, 0), 2);
    return { debit, credit, diff: round(debit - credit, 2) };
  }, [lines]);
  const patch = (key: number, changes: Partial<Line>) => setLines((current) => current.map((line) => (line.key === key ? { ...line, ...changes } : line)));

  async function submit(event: SubmitLike) {
    event.preventDefault();
    setError(null);
    if (totals.debit === 0) return setError("Fill in at least two lines with an amount.");
    if (totals.diff !== 0) return setError(`The journal does not balance yet: difference ${formatRupiah(Math.abs(totals.diff))}.`);
    setPending(true);
    const result = await write<string>("journal.save", {
      id: initial?.id, date, memo,
      lines: lines.filter((line) => line.debit !== 0 || line.credit !== 0),
    });
    if (!result.ok) {
      setError(result.error);
      setPending(false);
      return;
    }
    toast.success(initial ? "Journal entry updated." : "Journal entry saved.");
    await go(`/jurnal/${result.data}`);
  }

  return (
    <form onSubmit={submit} className="space-y-6" noValidate>
      <section className="card grid gap-4 p-4 md:grid-cols-4">
        <div className="space-y-1.5">
          <Label htmlFor="je-date">Date</Label>
          <Input id="je-date" type="date" value={date} onChange={(e) => setDate(e.target.value)} required />
        </div>
        <div className="space-y-1.5 md:col-span-3">
          <Label htmlFor="je-memo">Memo</Label>
          <Input id="je-memo" value={memo} onChange={(e) => setMemo(e.target.value)} maxLength={300} placeholder="E.g. Month-end adjustment" />
        </div>
      </section>

      <section className="card">
        <div className="overflow-x-auto">
          <table className="tbl min-w-[760px]">
            <thead>
              <tr><th className="w-[32%]">Account</th><th>Description</th><th className="right w-40">Debit</th><th className="right w-40">Credit</th><th className="w-10"><span className="sr-only">Delete</span></th></tr>
            </thead>
            <tbody>
              {lines.map((line, index) => (
                <tr key={line.key} className="[&>td]:py-2">
                  <td><AccountSelect aria-label={`Account, line ${index + 1}`} accounts={accounts} value={line.account_id} onChange={(id) => patch(line.key, { account_id: id })} /></td>
                  <td><Input aria-label={`Description, line ${index + 1}`} value={line.description} onChange={(e) => patch(line.key, { description: e.target.value })} maxLength={300} /></td>
                  {/* A line is a debit or a credit: typing one side clears the other. */}
                  <td><MoneyInput aria-label={`Debit, line ${index + 1}`} value={line.debit} onChange={(debit) => patch(line.key, debit ? { debit, credit: 0 } : { debit })} /></td>
                  <td><MoneyInput aria-label={`Credit, line ${index + 1}`} value={line.credit} onChange={(credit) => patch(line.key, credit ? { credit, debit: 0 } : { credit })} /></td>
                  <td>
                    <Button type="button" variant="ghost" size="icon" aria-label={`Delete line ${index + 1}`} disabled={lines.length <= 2} onClick={() => setLines((current) => current.filter((item) => item.key !== line.key))}>
                      <Trash2Icon />
                    </Button>
                  </td>
                </tr>
              ))}
            </tbody>
            <tfoot>
              <tr>
                <td colSpan={2}>
                  Total
                  {totals.diff !== 0 ? <span className="ml-3 font-normal text-negative">Difference {formatRupiah(Math.abs(totals.diff))} ({totals.diff > 0 ? "debit is larger" : "credit is larger"})</span> : totals.debit > 0 ? <span className="ml-3 font-normal text-positive">Balanced</span> : null}
                </td>
                <td className="right num">{formatRupiah(totals.debit)}</td>
                <td className="right num">{formatRupiah(totals.credit)}</td>
                <td />
              </tr>
            </tfoot>
          </table>
        </div>
        <div className="border-t p-4">
          <Button type="button" variant="outline" onClick={() => setLines((current) => [...current, blank()])}><PlusIcon />Add line</Button>
        </div>
      </section>

      <FormError message={error} />
      <div className="flex flex-wrap justify-end gap-2">
        <a href={initial ? `/jurnal/${initial.id}` : "/jurnal"} className="btn btn-outline">Cancel</a>
        <Button type="submit" disabled={pending}>{pending ? <Spinner /> : null}{initial ? "Save changes" : "Save journal entry"}</Button>
      </div>
    </form>
  );
}
