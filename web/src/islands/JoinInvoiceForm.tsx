import { useEffect, useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { go, read, write } from "@/lib/client";
import { DOC_META, docHref } from "@/lib/constants";
import { addDays, formatDate, formatRupiah } from "@/lib/format";
import type { ContactOption, DocumentDetail, JoinedInvoice } from "@/lib/types";

import { ContactSelect } from "./combobox";
import type { Term } from "./DocumentForm";
import TagSelect, { type TagOption } from "./TagSelect";
import { FormError, Spinner, type SubmitLike } from "./ui";

type Props = {
  contacts: ContactOption[];
  terms?: Term[];
  tags?: TagOption[];
  today: string;
  /** The join invoice being edited; absent when creating. */
  initial?: DocumentDetail;
};

/**
 * Jurnal's join invoice: several open purchase invoices of one vendor gathered
 * into one bill with its own due date. It books nothing; its total and what is
 * paid follow its invoices.
 */
export default function JoinInvoiceForm({ contacts, terms = [], tags = [], today, initial }: Props) {
  const meta = DOC_META.purchase_join;
  const activeTerms = terms.filter((t) => t.is_active);
  const [contactId, setContactId] = useState<string | null>(initial?.contact_id ?? null);
  const [email, setEmail] = useState(initial?.email ?? "");
  const [billingAddress, setBillingAddress] = useState(initial?.billing_address ?? "");
  const [date, setDate] = useState(initial?.date ?? today);
  const [termName, setTermName] = useState(initial?.term_name || "Net 30");
  const [dueDate, setDueDate] = useState(initial?.due_date ?? addDays(today, 30));
  const [docNo, setDocNo] = useState(initial?.doc_no ?? "");
  const [message, setMessage] = useState(initial?.message ?? "");
  const [memo, setMemo] = useState(initial?.memo ?? "");
  const [tagIds, setTagIds] = useState<string[]>(() => (initial?.tag_list ?? []).map((t) => t.id));
  const [invoices, setInvoices] = useState<JoinedInvoice[]>(initial?.joined ?? []);
  const [chosen, setChosen] = useState<Set<string>>(() => new Set((initial?.joined ?? []).map((i) => i.id)));
  const [loading, setLoading] = useState(false);
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  // The vendor's open invoices that are not in another join invoice.
  useEffect(() => {
    if (!contactId) {
      setInvoices([]);
      return;
    }
    let live = true;
    setLoading(true);
    read<JoinedInvoice[]>("documents.joinable", { contact_id: contactId, join_id: initial?.id ?? "" }).then((result) => {
      if (!live) return;
      setLoading(false);
      if (result.ok) {
        setInvoices(result.data);
        setChosen((current) => new Set([...current].filter((id) => result.data.some((i) => i.id === id))));
      } else setError(result.error);
    });
    return () => {
      live = false;
    };
  }, [contactId, initial?.id]);

  function pickContact(id: string | null) {
    setContactId(id);
    setChosen(new Set());
    const c = contacts.find((x) => x.id === id);
    if (!c) return;
    if (!email && c.email) setEmail(c.email);
    if (!billingAddress && c.address) setBillingAddress(c.address);
    if (c.default_term) applyTerm(c.default_term, date);
  }
  function applyTerm(name: string, from: string) {
    setTermName(name);
    const term = terms.find((x) => x.name === name);
    if (term && name !== "Custom") setDueDate(addDays(from, term.days));
  }
  function toggle(id: string, on: boolean) {
    setChosen((current) => {
      const next = new Set(current);
      if (on) next.add(id);
      else next.delete(id);
      return next;
    });
  }

  const picked = invoices.filter((i) => chosen.has(i.id));
  const remaining = picked.reduce((n, i) => n + i.balance_due, 0);
  const billed = picked.reduce((n, i) => n + i.total, 0);

  async function submit(event: SubmitLike) {
    event.preventDefault();
    setError(null);
    if (!contactId) return setError("Choose the vendor first.");
    if (!dueDate) return setError("Enter the due date.");
    if (picked.length < 2) return setError("Choose at least two purchase invoices to join.");
    setPending(true);
    const result = await write<string>("join_invoice.save", {
      id: initial?.id, doc_no: docNo.trim(), contact_id: contactId, email, billing_address: billingAddress,
      date, due_date: dueDate, term_name: termName, message, memo, tag_ids: tagIds, invoice_ids: picked.map((i) => i.id),
    });
    if (!result.ok) {
      setError(result.error);
      setPending(false);
      return;
    }
    toast.success(`Join invoice ${initial ? "updated" : "created"}.`);
    await go(docHref("purchase_join", result.data));
  }

  const field = "space-y-1.5";
  return (
    <form onSubmit={submit} className="space-y-6" noValidate>
      <section className="card">
        <div className="grid gap-5 p-5 lg:grid-cols-[minmax(0,1fr)_auto]">
          <div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-3">
            <div className={field}>
              <Label htmlFor="join-contact">Vendor<span className="text-negative"> *</span></Label>
              <ContactSelect id="join-contact" contacts={contacts} kind="supplier" value={contactId} onChange={pickContact} />
            </div>
            <div className={field}>
              <Label htmlFor="join-email">Email</Label>
              <Input id="join-email" type="email" value={email} onChange={(e) => setEmail(e.target.value)} placeholder="name@example.com" autoComplete="off" />
            </div>
          </div>
          <div className="text-left lg:text-right">
            <p className="text-sm text-muted-foreground">Total remaining billed</p>
            <p className="num text-3xl font-semibold tracking-tight">{formatRupiah(remaining)}</p>
          </div>
        </div>
        <div className="grid gap-4 border-t border-dashed p-5 sm:grid-cols-2 xl:grid-cols-4">
          <div className={`${field} xl:row-span-2`}>
            <Label htmlFor="join-billing">Billing address</Label>
            <Textarea id="join-billing" value={billingAddress} onChange={(e) => setBillingAddress(e.target.value)} rows={4} maxLength={500} />
          </div>
          <div className={field}>
            <Label htmlFor="join-date">Transaction date</Label>
            <Input id="join-date" type="date" value={date} onChange={(e) => { setDate(e.target.value); if (termName !== "Custom") applyTerm(termName, e.target.value); }} required />
          </div>
          <div className={field}>
            <Label htmlFor="join-due">Due date<span className="text-negative"> *</span></Label>
            <Input id="join-due" type="date" value={dueDate} min={date} onChange={(e) => { setDueDate(e.target.value); setTermName("Custom"); }} />
          </div>
          <div className={field}>
            <Label htmlFor="join-term">Terms of payment</Label>
            <select id="join-term" className="field" value={termName} onChange={(e) => applyTerm(e.target.value, date)}>
              {activeTerms.some((x) => x.name === termName) ? null : <option value={termName}>{termName}</option>}
              {activeTerms.map((x) => <option key={x.id} value={x.name}>{x.name}</option>)}
            </select>
          </div>
          <div className={field}>
            <Label htmlFor="join-no">Transaction no.</Label>
            <Input id="join-no" value={docNo} onChange={(e) => setDocNo(e.target.value)} maxLength={60} placeholder="Auto" autoComplete="off" />
          </div>
          <div className={field}>
            <Label htmlFor="join-tags">Tags</Label>
            <TagSelect id="join-tags" tags={tags} value={tagIds} onChange={setTagIds} />
          </div>
        </div>
      </section>

      <section className="card">
        <header className="border-b px-4 py-3">
          <h2 className="text-base font-medium">Purchase invoices</h2>
          <p className="text-sm text-muted-foreground">Open invoices of this vendor that are not in another join invoice.</p>
        </header>
        {!contactId ? (
          <p className="p-4 text-sm text-muted-foreground">Choose a vendor to see its open invoices.</p>
        ) : loading ? (
          <p className="flex items-center gap-2 p-4 text-sm text-muted-foreground"><Spinner />Loading invoices…</p>
        ) : invoices.length === 0 ? (
          <p className="p-4 text-sm text-muted-foreground">This vendor has no open purchase invoices to join.</p>
        ) : (
          <div className="overflow-x-auto">
            <table className="tbl min-w-[720px]">
              <thead>
                <tr>
                  <th className="w-10"><span className="sr-only">Join</span></th>
                  <th>Description</th><th>Due date</th><th>Status</th><th className="right">Amount billed</th><th className="right">Remaining billed</th>
                </tr>
              </thead>
              <tbody>
                {invoices.map((inv) => (
                  <tr key={inv.id} className="cursor-pointer" onClick={() => toggle(inv.id, !chosen.has(inv.id))}>
                    <td onClick={(e) => e.stopPropagation()}>
                      <Checkbox aria-label={`Join ${inv.doc_no}`} checked={chosen.has(inv.id)} onCheckedChange={(on) => toggle(inv.id, on === true)} />
                    </td>
                    <td>
                      <span className="font-mono text-xs">Purchase invoice {inv.doc_no}</span>
                      {inv.reference || inv.memo ? <span className="block max-w-72 truncate text-xs text-muted-foreground">{inv.reference || inv.memo}</span> : null}
                    </td>
                    <td className="whitespace-nowrap">{inv.due_date ? formatDate(inv.due_date) : "–"}</td>
                    <td>{inv.status === "partial" ? "Partially paid" : inv.status === "paid" ? "Paid" : "Unpaid"}</td>
                    <td className="right num">{formatRupiah(inv.total)}</td>
                    <td className="right num">{formatRupiah(inv.balance_due)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <section className="grid gap-6 md:grid-cols-[minmax(0,1fr)_24rem]">
        <div className="space-y-4">
          <div className={field}>
            <Label htmlFor="join-message">Message</Label>
            <Textarea id="join-message" value={message} onChange={(e) => setMessage(e.target.value)} rows={3} maxLength={1000} placeholder="Note for the vendor" />
          </div>
          <div className={field}>
            <Label htmlFor="join-memo">Memo</Label>
            <Textarea id="join-memo" value={memo} onChange={(e) => setMemo(e.target.value)} rows={3} maxLength={500} placeholder="Internal note" />
          </div>
        </div>
        <div className="card h-fit p-4">
          <dl className="space-y-2.5 text-sm">
            <div className="flex justify-between gap-4"><dt className="text-muted-foreground">Invoices</dt><dd className="num">{picked.length}</dd></div>
            <div className="flex justify-between gap-4"><dt className="text-muted-foreground">Amount billed</dt><dd className="num">{formatRupiah(billed)}</dd></div>
            <div className="flex justify-between gap-4 border-t border-dashed pt-2.5 text-base font-semibold"><dt>Total remaining billed</dt><dd className="num">{formatRupiah(remaining)}</dd></div>
          </dl>
        </div>
      </section>

      <FormError message={error} />
      <div className="flex flex-wrap justify-end gap-2 border-t pt-4">
        <a href={initial ? docHref("purchase_join", initial.id) : meta.listHref} className="btn btn-outline">Cancel</a>
        <Button type="submit" disabled={pending}>{pending ? <Spinner /> : null}{initial ? "Save changes" : "Create join invoice"}</Button>
      </div>
    </form>
  );
}
