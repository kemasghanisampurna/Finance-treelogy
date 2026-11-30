import { useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle, DialogTrigger } from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { reload, write } from "@/lib/client";
import { CASH_CATEGORIES } from "@/lib/constants";
import { formatRupiah } from "@/lib/format";
import type { AccountOption } from "@/lib/types";

import { AccountSelect } from "./combobox";
import { MoneyInput } from "./inputs";
import { FormError, Spinner, type SubmitLike } from "./ui";

type Props = {
  /** "in": money received for a sales invoice. "out": a bill or pay-later expense being paid. */
  direction: "in" | "out";
  document: { id: string; doc_no: string; balance_due: number; contact_name: string | null };
  accounts: AccountOption[];
  today: string;
};

/** Records a full or partial payment against one open document. */
export default function PaymentDialog({ direction, document, accounts, today }: Props) {
  const [open, setOpen] = useState(false);
  const [date, setDate] = useState(today);
  const [accountId, setAccountId] = useState<string | null>(null);
  const [amount, setAmount] = useState(document.balance_due);
  const [reference, setReference] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const verb = direction === "in" ? "Receive payment" : "Pay bill";

  async function submit(event: SubmitLike) {
    event.preventDefault();
    setError(null);
    if (!accountId) return setError("Choose a cash/bank account.");
    if (amount <= 0) return setError("Enter the payment amount.");
    if (amount > document.balance_due) return setError(`The amount exceeds the balance due (${formatRupiah(document.balance_due)}).`);
    setPending(true);
    const result = await write("payment.save", {
      direction, date, cash_account_id: accountId, reference,
      allocations: [{ document_id: document.id, amount }],
    });
    setPending(false);
    if (!result.ok) return setError(result.error);
    toast.success(amount >= document.balance_due ? `${document.doc_no} is paid.` : `Payment of ${formatRupiah(amount)} recorded.`);
    setOpen(false);
    await reload();
  }

  return (
    <Dialog open={open} onOpenChange={(next) => !pending && setOpen(next)}>
      <DialogTrigger asChild>
        <button type="button" className="btn btn-primary">{verb}</button>
      </DialogTrigger>
      <DialogContent>
        <form onSubmit={submit} className="space-y-4">
          <DialogHeader>
            <DialogTitle>{verb}</DialogTitle>
            <DialogDescription>
              {document.doc_no}
              {document.contact_name ? ` · ${document.contact_name}` : ""} · balance due {formatRupiah(document.balance_due)}
            </DialogDescription>
          </DialogHeader>
          <div className="grid gap-4 sm:grid-cols-2">
            <div className="space-y-1.5">
              <Label htmlFor="pay-date">Date</Label>
              <Input id="pay-date" type="date" value={date} onChange={(e) => setDate(e.target.value)} required />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="pay-amount">Amount</Label>
              <MoneyInput id="pay-amount" value={amount} onChange={setAmount} />
            </div>
            <div className="space-y-1.5 sm:col-span-2">
              <Label htmlFor="pay-account">{direction === "in" ? "Deposit to" : "Pay from"}</Label>
              <AccountSelect id="pay-account" accounts={accounts} categories={CASH_CATEGORIES} value={accountId} onChange={setAccountId} placeholder="Choose a cash/bank account" />
            </div>
            <div className="space-y-1.5 sm:col-span-2">
              <Label htmlFor="pay-ref">Reference no.</Label>
              <Input id="pay-ref" value={reference} onChange={(e) => setReference(e.target.value)} maxLength={100} placeholder="Optional, e.g. transfer receipt number" />
            </div>
          </div>
          <FormError message={error} />
          <DialogFooter>
            <Button type="button" variant="outline" onClick={() => setOpen(false)} disabled={pending}>Cancel</Button>
            <Button type="submit" disabled={pending}>
              {pending ? <Spinner /> : null}
              Save payment
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
