import { CheckCircle2Icon, CircleAlertIcon, PlusIcon, Trash2Icon } from "lucide-react";
import { useMemo, useState, type KeyboardEvent } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { round } from "@/lib/calc";
import { go, write } from "@/lib/client";
import { formatRupiah } from "@/lib/format";
import type { AccountOption, JournalEntry } from "@/lib/types";

import { AccountSelect } from "./combobox";
import { MoneyInput } from "./inputs";
import Attachments, { PendingFiles, uploadFiles, type Attachment } from "./Attachments";
import TagSelect, { type TagOption } from "./TagSelect";
import { FormError, Spinner, type SubmitLike } from "./ui";

type Line = { key: number; account_id: string | null; description: string; debit: number; credit: number };

let nextKey = 1;
const blank = (): Line => ({ key: nextKey++, account_id: null, description: "", debit: 0, credit: 0 });

/**
 * A journal entry, laid out as Jurnal's: number, date and tags on top, the
 * debit/credit lines, then the memo beside the running totals. It saves only
 * once debit equals credit, and says by how much it is off until then.
 */
export default function JournalForm({
  accounts, today, initial, tags = [], attachments = [],
}: { accounts: AccountOption[]; today: string; initial?: JournalEntry; tags?: TagOption[]; attachments?: Attachment[] }) {
  const [entryNo, setEntryNo] = useState(initial?.entry_no ?? "");
  const [date, setDate] = useState(initial?.date ?? today);
  const [memo, setMemo] = useState(initial?.memo ?? "");
  const [picked, setPicked] = useState<string[]>(() => (initial?.tags ?? []).map((t) => t.id));
  const [lines, setLines] = useState<Line[]>(() =>
    initial ? initial.lines.map((l) => ({ key: nextKey++, account_id: l.account_id, description: l.description, debit: l.debit, credit: l.credit })) : [blank(), blank()],
  );
  const [files, setFiles] = useState<File[]>([]);
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const totals = useMemo(() => {
    const debit = round(lines.reduce((sum, line) => sum + line.debit, 0), 2);
    const credit = round(lines.reduce((sum, line) => sum + line.credit, 0), 2);
    return { debit, credit, diff: round(debit - credit, 2) };
  }, [lines]);
  const balanced = totals.debit > 0 && totals.diff === 0;
  const patch = (key: number, changes: Partial<Line>) => setLines((current) => current.map((line) => (line.key === key ? { ...line, ...changes } : line)));
  const addLine = () => setLines((current) => [...current, blank()]);

  // Enter in the last row's amount starts a new row, as a spreadsheet would.
  const onAmountKey = (index: number) => (event: KeyboardEvent<HTMLInputElement>) => {
    if (event.key === "Enter" && index === lines.length - 1) {
      event.preventDefault();
      addLine();
    }
  };

  async function submit(event: SubmitLike) {
    event.preventDefault();
    setError(null);
    if (totals.debit === 0) return setError("Fill in at least two lines with an amount.");
    if (totals.diff !== 0) return setError(`Debit and credit are ${formatRupiah(Math.abs(totals.diff))} apart. Make them equal to save.`);
    if (lines.some((line) => (line.debit !== 0 || line.credit !== 0) && !line.account_id)) return setError("Every line with an amount needs an account.");
    setPending(true);
    const result = await write<string>("journal.save", {
      id: initial?.id, entry_no: entryNo.trim(), date, memo, tag_ids: picked,
      lines: lines.filter((line) => line.debit !== 0 || line.credit !== 0),
    });
    if (!result.ok) {
      setError(result.error);
      setPending(false);
      return;
    }
    if (files.length) await uploadFiles("journal", result.data, files);
    toast.success(initial ? "Journal entry updated." : "Journal entry created.");
    await go(`/jurnal/${result.data}`);
  }

  return (
    <form onSubmit={submit} className="space-y-6" noValidate>
      {/* Header: what identifies the entry. */}
      <section className="card grid gap-5 p-5 md:grid-cols-[minmax(0,1fr)_minmax(0,1fr)_minmax(0,1.4fr)]" aria-label="Transaction">
        <div className="space-y-1.5">
          <Label htmlFor="je-no">Transaction no.</Label>
          <Input id="je-no" value={entryNo} onChange={(e) => setEntryNo(e.target.value)} maxLength={60} placeholder="Auto" autoComplete="off" />
          <p className="text-xs text-muted-foreground">Leave empty to number it automatically.</p>
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="je-date">Transaction date</Label>
          <Input id="je-date" type="date" value={date} onChange={(e) => setDate(e.target.value)} required />
        </div>
        <div className="space-y-1.5">
          <Label htmlFor="je-tags">Tags</Label>
          <TagSelect id="je-tags" tags={tags} value={picked} onChange={setPicked} />
        </div>
      </section>

      {/* Lines. */}
      <section className="card" aria-label="Journal lines">
        <div className="overflow-x-auto">
          <table className="tbl min-w-[760px]">
            <thead>
              <tr>
                <th className="w-[34%]">Account</th>
                <th>Description</th>
                <th className="right w-44">Debit</th>
                <th className="right w-44">Credit</th>
                <th className="w-12"><span className="sr-only">Remove</span></th>
              </tr>
            </thead>
            <tbody>
              {lines.map((line, index) => (
                <tr key={line.key} className="[&>td]:py-2">
                  <td><AccountSelect aria-label={`Account, line ${index + 1}`} accounts={accounts} value={line.account_id} onChange={(id) => patch(line.key, { account_id: id })} /></td>
                  <td><Input aria-label={`Description, line ${index + 1}`} value={line.description} onChange={(e) => patch(line.key, { description: e.target.value })} maxLength={300} /></td>
                  {/* A line is a debit or a credit: typing one side clears the other. */}
                  <td><MoneyInput aria-label={`Debit, line ${index + 1}`} value={line.debit} onChange={(debit) => patch(line.key, debit ? { debit, credit: 0 } : { debit })} onKeyDown={onAmountKey(index)} /></td>
                  <td><MoneyInput aria-label={`Credit, line ${index + 1}`} value={line.credit} onChange={(credit) => patch(line.key, credit ? { credit, debit: 0 } : { credit })} onKeyDown={onAmountKey(index)} /></td>
                  <td className="text-right">
                    <Button type="button" variant="ghost" size="icon" aria-label={`Remove line ${index + 1}`} disabled={lines.length <= 2}
                      onClick={() => setLines((current) => current.filter((item) => item.key !== line.key))}>
                      <Trash2Icon />
                    </Button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className="border-t px-4 py-3">
          <Button type="button" variant="outline" onClick={addLine}><PlusIcon />Add line</Button>
        </div>
      </section>

      {/* Memo beside the totals. */}
      <section className="grid gap-6 md:grid-cols-[minmax(0,1fr)_22rem]">
        <div className="space-y-1.5">
          <Label htmlFor="je-memo">Memo</Label>
          <Textarea id="je-memo" value={memo} onChange={(e) => setMemo(e.target.value)} maxLength={300} rows={4} placeholder="What this entry is for, e.g. month-end accrual of salaries" />
          <p className="pt-3 text-sm font-medium">Attachments</p>
          {initial
            ? <Attachments ownerType="journal" ownerId={initial.id} initial={attachments} writable />
            : <PendingFiles files={files} onChange={setFiles} />}
        </div>
        <div className="card p-4" aria-live="polite">
          <dl className="space-y-2 text-sm">
            <div className="flex justify-between gap-4"><dt className="text-muted-foreground">Total debit</dt><dd className="num font-medium">{formatRupiah(totals.debit)}</dd></div>
            <div className="flex justify-between gap-4"><dt className="text-muted-foreground">Total credit</dt><dd className="num font-medium">{formatRupiah(totals.credit)}</dd></div>
          </dl>
          <div className={`mt-3 flex items-center gap-2 rounded-md px-3 py-2 text-sm font-medium ${balanced ? "bg-positive/12 text-positive" : totals.debit || totals.credit ? "bg-negative/10 text-negative" : "bg-muted text-muted-foreground"}`}>
            {balanced ? <CheckCircle2Icon className="size-4 shrink-0" aria-hidden="true" /> : <CircleAlertIcon className="size-4 shrink-0" aria-hidden="true" />}
            {balanced
              ? "Balanced"
              : totals.debit || totals.credit
                ? `Off by ${formatRupiah(Math.abs(totals.diff))} · ${totals.diff > 0 ? "debit" : "credit"} is larger`
                : "Enter the amounts"}
          </div>
        </div>
      </section>

      <FormError message={error} />
      <div className="flex flex-wrap justify-end gap-2 border-t pt-4">
        <a href={initial ? `/jurnal/${initial.id}` : "/jurnal"} className="btn btn-outline">Cancel</a>
        <Button type="submit" disabled={pending}>{pending ? <Spinner /> : null}{initial ? "Save changes" : "Create journal entry"}</Button>
      </div>
    </form>
  );
}
