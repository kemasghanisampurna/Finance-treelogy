import { PlusIcon, Trash2Icon } from "lucide-react";
import { useMemo, useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { Textarea } from "@/components/ui/textarea";
import { documentTotals, lineTotals } from "@/lib/calc";
import { go, write } from "@/lib/client";
import { CASH_CATEGORIES, DOC_META, docHref } from "@/lib/constants";
import { addDays, formatRupiah } from "@/lib/format";
import type { AccountOption, ContactOption, DocType, DocumentDetail, ProductOption, Tax } from "@/lib/types";

import { AccountSelect, ContactSelect, ProductSelect } from "./combobox";
import { MoneyInput, NumberInput } from "./inputs";
import { FormError, Spinner, type SubmitLike } from "./ui";

type Line = {
  key: number;
  product_id: string | null;
  account_id: string | null;
  description: string;
  qty: number;
  unit_price: number;
  discount_pct: number;
  tax_id: string | null;
};

type Props = {
  type: DocType;
  accounts: AccountOption[];
  contacts: ContactOption[];
  products: ProductOption[];
  taxes: Tax[];
  /** Today on Bali time (UTC+8), from the server, so the default date never depends on the browser's clock. */
  today: string;
  /** The document being edited; absent when creating. */
  initial?: DocumentDetail;
  /** Pre-selected cash account when the form was opened from an account's page. */
  defaultCashAccountId?: string | null;
};

let nextKey = 1;
const blankLine = (): Line => ({
  key: nextKey++, product_id: null, account_id: null, description: "", qty: 1, unit_price: 0, discount_pct: 0, tax_id: null,
});

/**
 * One form for every document type: faktur penjualan, faktur pembelian, biaya,
 * terima uang, kirim uang, transfer. `DOC_META[type]` decides which fields show.
 * Totals are previewed with the same arithmetic the database uses on save.
 */
export default function DocumentForm({ type, accounts, contacts, products, taxes, today, initial, defaultCashAccountId }: Props) {
  const meta = DOC_META[type];
  const isTransfer = type === "transfer";
  const isInvoice = type === "sales_invoice" || type === "purchase_invoice";
  const productMode = meta.lineMode === "product";
  const activeTaxes = useMemo(() => taxes.filter((tax) => tax.is_active), [taxes]);

  const [date, setDate] = useState(initial?.date ?? today);
  const [dueDate, setDueDate] = useState(initial?.due_date ?? addDays(today, type === "sales_invoice" ? 14 : 30));
  const [contactId, setContactId] = useState<string | null>(initial?.contact_id ?? null);
  const [payLater, setPayLater] = useState(type === "expense" && Boolean(initial) && !initial?.cash_account_id);
  const [cashAccountId, setCashAccountId] = useState<string | null>(initial?.cash_account_id ?? defaultCashAccountId ?? null);
  const [toAccountId, setToAccountId] = useState<string | null>(initial?.to_account_id ?? null);
  const [amount, setAmount] = useState(isTransfer ? (initial?.total ?? 0) : 0);
  const [includesTax, setIncludesTax] = useState(initial?.price_includes_tax ?? false);
  const [reference, setReference] = useState(initial?.reference ?? "");
  const [memo, setMemo] = useState(initial?.memo ?? "");
  const [lines, setLines] = useState<Line[]>(() =>
    initial && initial.lines.length > 0
      ? initial.lines.map((line) => ({
          key: nextKey++, product_id: line.product_id, account_id: line.account_id, description: line.description,
          qty: line.qty, unit_price: line.unit_price, discount_pct: line.discount_pct, tax_id: line.tax_id,
        }))
      : [blankLine(), blankLine()],
  );
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const rateOf = (taxId: string | null) => (taxId ? (taxes.find((tax) => tax.id === taxId)?.rate ?? null) : null);
  const totals = useMemo(
    () =>
      documentTotals(
        lines
          .filter((line) => line.unit_price !== 0)
          .map((line) => ({ qty: line.qty, unit_price: line.unit_price, discount_pct: line.discount_pct, rate: rateOf(line.tax_id) })),
        includesTax,
      ),
    // eslint-disable-next-line react-hooks/exhaustive-deps -- rateOf only reads `taxes`
    [lines, includesTax, taxes],
  );
  const usesTax = lines.some((line) => line.tax_id);
  const needsCash = type === "receive_money" || type === "spend_money" || isTransfer || (type === "expense" && !payLater);
  const showDue = isInvoice || (type === "expense" && payLater);
  const cashLabel = { receive_money: "Deposit to", spend_money: "Pay from", transfer: "From account", expense: "Pay from" }[type as string] ?? "Cash/bank account";

  function patch(key: number, changes: Partial<Line>) {
    setLines((current) => current.map((line) => (line.key === key ? { ...line, ...changes } : line)));
  }

  function pickProduct(key: number, productId: string | null) {
    const product = products.find((item) => item.id === productId);
    if (!product) return patch(key, { product_id: null });
    patch(key, {
      product_id: product.id,
      description: product.name,
      unit_price: type === "purchase_invoice" ? product.buy_price || product.unit_cost : product.sell_price,
      // The server picks the product's own account (sales, or inventory for stocked goods).
      account_id: null,
    });
  }

  async function submit(event: SubmitLike) {
    event.preventDefault();
    setError(null);
    if (meta.contactLabel && isInvoice && !contactId) return setError(`Choose a ${meta.contactLabel.toLowerCase()} first.`);
    if (needsCash && !cashAccountId) return setError("Choose a cash/bank account.");
    if (isTransfer && amount <= 0) return setError("Enter the transfer amount.");

    setPending(true);
    const result = await write<string>("document.save", {
      id: initial?.id,
      doc_type: type,
      date,
      due_date: showDue ? dueDate : null,
      contact_id: contactId,
      cash_account_id: needsCash ? cashAccountId : null,
      to_account_id: isTransfer ? toAccountId : null,
      price_includes_tax: includesTax,
      reference,
      memo,
      amount: isTransfer ? amount : undefined,
      lines: isTransfer
        ? []
        : lines.map((line) => ({
            product_id: line.product_id, account_id: line.account_id, description: line.description,
            qty: line.qty, unit_price: line.unit_price, discount_pct: line.discount_pct, tax_id: line.tax_id,
          })),
    });
    if (!result.ok) {
      setError(result.error);
      setPending(false);
      return;
    }
    toast.success(`${meta.label} ${initial ? "updated" : "saved"}.`);
    await go(docHref(type, result.data));
  }

  const lineCategories = meta.lineCategories ?? undefined;
  const cashCategories = CASH_CATEGORIES;

  return (
    <form onSubmit={submit} className="space-y-6" noValidate>
      <section className="card grid gap-4 p-4 md:grid-cols-2 xl:grid-cols-4">
        {meta.contactLabel ? (
          <div className="space-y-1.5 xl:col-span-2">
            <Label htmlFor="doc-contact">
              {meta.contactLabel}
              {isInvoice || (type === "expense" && payLater) ? <span className="text-negative"> *</span> : null}
            </Label>
            <ContactSelect id="doc-contact" contacts={contacts} kind={meta.contactKind} value={contactId} onChange={setContactId} clearable={!isInvoice} />
          </div>
        ) : null}

        <div className="space-y-1.5">
          <Label htmlFor="doc-date">Transaction date</Label>
          <Input id="doc-date" type="date" value={date} onChange={(e) => setDate(e.target.value)} required />
        </div>

        {showDue ? (
          <div className="space-y-1.5">
            <Label htmlFor="doc-due">Due date</Label>
            <Input id="doc-due" type="date" value={dueDate ?? ""} min={date} onChange={(e) => setDueDate(e.target.value)} />
          </div>
        ) : null}

        {type === "expense" ? (
          <div className="flex items-center gap-2.5 self-end pb-1.5 md:col-span-2 xl:col-span-4">
            <Switch id="doc-later" checked={payLater} onCheckedChange={setPayLater} />
            <Label htmlFor="doc-later" className="font-normal">
              Pay later <span className="text-muted-foreground">(recorded as a payable to the beneficiary)</span>
            </Label>
          </div>
        ) : null}

        {needsCash ? (
          <div className="space-y-1.5 xl:col-span-2">
            <Label htmlFor="doc-cash">
              {cashLabel}
              <span className="text-negative"> *</span>
            </Label>
            <AccountSelect id="doc-cash" accounts={accounts} categories={cashCategories} value={cashAccountId} onChange={setCashAccountId} placeholder="Choose a cash/bank account" />
          </div>
        ) : null}

        {isTransfer ? (
          <>
            <div className="space-y-1.5 xl:col-span-2">
              <Label htmlFor="doc-to">
                To account<span className="text-negative"> *</span>
              </Label>
              <AccountSelect id="doc-to" accounts={accounts.filter((a) => a.id !== cashAccountId)} categories={cashCategories} value={toAccountId} onChange={setToAccountId} placeholder="Choose the destination account" />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="doc-amount">
                Amount<span className="text-negative"> *</span>
              </Label>
              <MoneyInput id="doc-amount" value={amount} onChange={setAmount} />
            </div>
          </>
        ) : null}

        <div className="space-y-1.5">
          <Label htmlFor="doc-ref">Reference no.</Label>
          <Input id="doc-ref" value={reference} onChange={(e) => setReference(e.target.value)} maxLength={100} placeholder="Optional" />
        </div>
      </section>

      {isTransfer ? null : (
        <section className="card">
          <header className="flex flex-wrap items-center justify-between gap-3 border-b px-4 py-3">
            <h2 className="text-base font-medium">Details</h2>
            {activeTaxes.length > 0 ? (
              <div className="flex items-center gap-2.5">
                <Switch id="doc-incl" checked={includesTax} onCheckedChange={setIncludesTax} />
                <Label htmlFor="doc-incl" className="font-normal">Prices include tax</Label>
              </div>
            ) : null}
          </header>
          <div className="overflow-x-auto">
            <table className="tbl min-w-[860px]">
              <thead>
                <tr>
                  {productMode ? <th className="w-[22%]">Product</th> : null}
                  <th className={productMode ? "w-[18%]" : "w-[28%]"}>Account{productMode ? "" : " *"}</th>
                  <th>Description</th>
                  {productMode ? <th className="right w-20">Qty</th> : null}
                  <th className="right w-36">{productMode ? "Unit price" : "Amount"}</th>
                  {productMode ? <th className="right w-20">Discount %</th> : null}
                  {activeTaxes.length > 0 ? <th className="w-32">Tax</th> : null}
                  {productMode ? <th className="right w-36">Amount</th> : null}
                  <th className="w-10"><span className="sr-only">Delete line</span></th>
                </tr>
              </thead>
              <tbody>
                {lines.map((line, index) => {
                  const n = index + 1;
                  const t = lineTotals({ qty: line.qty, unit_price: line.unit_price, discount_pct: line.discount_pct, rate: rateOf(line.tax_id) }, includesTax);
                  return (
                    <tr key={line.key} className="align-top [&>td]:py-2">
                      {productMode ? (
                        <td>
                          <ProductSelect aria-label={`Product, line ${n}`} products={products} value={line.product_id} onChange={(id) => pickProduct(line.key, id)} clearable placeholder="Choose a product" />
                        </td>
                      ) : null}
                      <td>
                        <AccountSelect
                          aria-label={`Account, line ${n}`}
                          accounts={accounts}
                          categories={lineCategories}
                          value={line.account_id}
                          onChange={(id) => patch(line.key, { account_id: id })}
                          clearable={productMode}
                          placeholder={productMode && line.product_id ? "Automatic from product" : "Choose an account"}
                        />
                      </td>
                      <td>
                        <Input aria-label={`Description, line ${n}`} value={line.description} onChange={(e) => patch(line.key, { description: e.target.value })} maxLength={300} />
                      </td>
                      {productMode ? (
                        <td><NumberInput aria-label={`Quantity, line ${n}`} value={line.qty} onChange={(qty) => patch(line.key, { qty })} /></td>
                      ) : null}
                      <td><MoneyInput aria-label={`${productMode ? "Unit price" : "Amount"}, line ${n}`} value={line.unit_price} onChange={(unit_price) => patch(line.key, { unit_price })} /></td>
                      {productMode ? (
                        <td><NumberInput aria-label={`Discount, line ${n}`} value={line.discount_pct} max={100} onChange={(discount_pct) => patch(line.key, { discount_pct })} /></td>
                      ) : null}
                      {activeTaxes.length > 0 ? (
                        <td>
                          <select aria-label={`Tax, line ${n}`} className="field" value={line.tax_id ?? ""} onChange={(e) => patch(line.key, { tax_id: e.target.value || null })}>
                            <option value="">No tax</option>
                            {activeTaxes.map((tax) => (
                              <option key={tax.id} value={tax.id}>{tax.name}</option>
                            ))}
                          </select>
                        </td>
                      ) : null}
                      {productMode ? <td className="right num pt-3.5!">{formatRupiah(t.amount).replace("Rp ", "")}</td> : null}
                      <td>
                        <Button
                          type="button" variant="ghost" size="icon" aria-label={`Delete line ${n}`} disabled={lines.length === 1}
                          onClick={() => setLines((current) => current.filter((item) => item.key !== line.key))}
                        >
                          <Trash2Icon />
                        </Button>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
          <div className="flex flex-wrap items-start justify-between gap-6 border-t p-4">
            <Button type="button" variant="outline" onClick={() => setLines((current) => [...current, blankLine()])}>
              <PlusIcon />
              Add line
            </Button>
            <dl className="w-full max-w-xs space-y-1.5 sm:ml-auto">
              <div className="flex justify-between gap-4"><dt className="text-muted-foreground">Subtotal</dt><dd className="num">{formatRupiah(totals.subtotal)}</dd></div>
              {usesTax ? <div className="flex justify-between gap-4"><dt className="text-muted-foreground">Tax</dt><dd className="num">{formatRupiah(totals.tax)}</dd></div> : null}
              <div className="flex justify-between gap-4 border-t pt-2 text-base font-semibold"><dt>Total</dt><dd className="num">{formatRupiah(totals.total)}</dd></div>
            </dl>
          </div>
        </section>
      )}

      <section className="card space-y-1.5 p-4">
        <Label htmlFor="doc-memo">Memo</Label>
        <Textarea id="doc-memo" value={memo} onChange={(e) => setMemo(e.target.value)} rows={2} maxLength={500} placeholder="Optional, also recorded in the journal" />
      </section>

      <FormError message={error} />

      <div className="flex flex-wrap justify-end gap-2">
        <a href={initial ? docHref(type, initial.id) : meta.listHref} className="btn btn-outline">Cancel</a>
        <Button type="submit" disabled={pending}>
          {pending ? <Spinner /> : null}
          {initial ? "Save changes" : `Save ${meta.label.toLowerCase()}`}
        </Button>
      </div>
    </form>
  );
}
