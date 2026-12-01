import { PlusIcon, Trash2Icon } from "lucide-react";
import { useMemo, useState } from "react";
import { toast } from "sonner";

import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { Textarea } from "@/components/ui/textarea";
import { lineTotals, round } from "@/lib/calc";
import { go, write } from "@/lib/client";
import { CASH_CATEGORIES, DOC_META, docHref } from "@/lib/constants";
import { addDays, formatMoney, formatRupiah } from "@/lib/format";
import type { AccountOption, ContactOption, DocType, DocumentDetail, ProductOption, Tax, Urgency } from "@/lib/types";

import Attachments, { PendingFiles, uploadFiles } from "./Attachments";
import { AccountSelect, ContactSelect, ProductSelect } from "./combobox";
import { MoneyInput, NumberInput } from "./inputs";
import TagSelect, { type TagOption } from "./TagSelect";
import { FormError, Spinner, type SubmitLike } from "./ui";

type Line = {
  key: number;
  product_id: string | null;
  account_id: string | null;
  description: string;
  qty: number;
  unit: string;
  unit_price: number;
  discount_pct: number;
  tax_id: string | null;
};
export type Term = { id: string; name: string; days: number; is_active: boolean };
export type PaymentMethod = { id: string; name: string; is_active: boolean };
export type Currency = { code: string; name: string; symbol: string; rate: number; rate_date: string; is_base: boolean; is_active: boolean };

type Props = {
  type: DocType;
  accounts: AccountOption[];
  contacts: ContactOption[];
  products: ProductOption[];
  taxes: Tax[];
  terms?: Term[];
  paymentMethods?: PaymentMethod[];
  tags?: TagOption[];
  currencies?: Currency[];
  /** Today on Bali time (UTC+8), from the server, so the default date never depends on the browser's clock. */
  today: string;
  /** The document being edited; absent when creating. */
  initial?: DocumentDetail;
  /** The document this new one is made from (an order from a quote): its vendor and lines fill the form. */
  source?: DocumentDetail;
  /** Pre-selected cash account when the form was opened from an account's page. */
  defaultCashAccountId?: string | null;
};

let nextKey = 1;
const blankLine = (): Line => ({
  key: nextKey++, product_id: null, account_id: null, description: "", qty: 1, unit: "", unit_price: 0, discount_pct: 0, tax_id: null,
});

/** A % / Rp switch beside an amount, as Jurnal's discount and withholding inputs. */
function KindToggle({ value, onChange, label }: { value: "pct" | "amount"; onChange: (v: "pct" | "amount") => void; label: string }) {
  return (
    <div role="radiogroup" aria-label={label} className="inline-flex shrink-0 rounded-lg border bg-muted p-0.5 text-xs font-medium">
      {(["pct", "amount"] as const).map((v) => (
        <button key={v} type="button" role="radio" aria-checked={value === v} onClick={() => onChange(v)}
          className={`h-7 cursor-pointer rounded-md px-2.5 transition-colors ${value === v ? "bg-card text-foreground shadow-sm" : "text-muted-foreground hover:text-foreground"}`}>
          {v === "pct" ? "%" : "Rp"}
        </button>
      ))}
    </div>
  );
}

/**
 * One form for every transaction: sales invoice, purchase invoice, expense,
 * receive money, pay money and transfer, with the inputs Jurnal's forms have
 * (claudedocs/jurnal-forms.md). Totals are previewed with the arithmetic the
 * database repeats on save.
 */
export default function DocumentForm({
  type, accounts, contacts, products, taxes, terms = [], paymentMethods = [], tags = [], currencies = [], today, initial, source, defaultCashAccountId,
}: Props) {
  const meta = DOC_META[type];
  const isSale = type === "sales_invoice";
  const isInvoice = isSale || type === "purchase_invoice";
  // Jurnal's purchase order, quote and request: saved, never booked.
  const isRequest = type === "purchase_request";
  const isQuote = type === "purchase_quote";
  const isOrder = type === "purchase_order";
  const isPurchaseDoc = isRequest || isQuote || isOrder;
  const isPurchase = type === "purchase_invoice" || isPurchaseDoc;
  const priced = !isRequest;
  // What fills the form: the document being edited, or the one this is made from.
  const seed = initial ?? source;
  const isTransfer = type === "transfer";
  const isExpense = type === "expense";
  const isCash = type === "receive_money" || type === "spend_money";
  const productMode = meta.lineMode === "product";
  const activeTaxes = useMemo(() => taxes.filter((tax) => tax.is_active), [taxes]);
  const activeTerms = terms.filter((t) => t.is_active);
  const canWithhold = isInvoice || isExpense || type === "spend_money";
  const canDeposit = isInvoice;

  // A foreign document's amounts are kept in rupiah; the form shows them in its currency.
  const initRate = seed?.exchange_rate && seed.currency !== "IDR" ? seed.exchange_rate : 1;
  const fx = (idr: number | undefined | null) => round((idr ?? 0) / initRate, 2);
  const [currency, setCurrency] = useState(seed?.currency ?? "IDR");
  const [rate, setRate] = useState(initRate);
  const [files, setFiles] = useState<File[]>([]);
  const [date, setDate] = useState(initial?.date ?? today);
  const defaultTerm = isSale ? "Net 14" : isInvoice || isOrder ? "Net 30" : "Custom";
  const [termName, setTermName] = useState(seed?.term_name || defaultTerm);
  const termDays = (name: string) => terms.find((x) => x.name === name)?.days ?? (isSale ? 14 : isInvoice || isOrder ? 30 : isQuote ? 14 : 7);
  // A new document made from another starts today: its due date counts from today, not from the source's.
  const [dueDate, setDueDate] = useState(initial?.due_date ?? addDays(today, termDays(seed?.term_name || defaultTerm)));
  const [requester, setRequester] = useState(seed?.requester ?? "");
  const [urgency, setUrgency] = useState<Urgency>(seed?.urgency ?? "medium");
  const [budgetYear, setBudgetYear] = useState<number>(seed?.budget_year ?? Number(today.slice(0, 4)));
  const [contactId, setContactId] = useState<string | null>(seed?.contact_id ?? null);
  // A request's e-mail is its staff member's, not the vendor's.
  const [email, setEmail] = useState(source?.doc_type === "purchase_request" ? "" : (seed?.email ?? ""));
  const [billingAddress, setBillingAddress] = useState(seed?.billing_address ?? "");
  const [shipping, setShipping] = useState(seed?.shipping ?? false);
  const [shippingAddress, setShippingAddress] = useState(seed?.shipping_address ?? "");
  const [shippingDate, setShippingDate] = useState(seed?.shipping_date ?? today);
  const [shipVia, setShipVia] = useState(seed?.ship_via ?? "");
  const [trackingNo, setTrackingNo] = useState(seed?.tracking_no ?? "");
  const [shippingFee, setShippingFee] = useState(fx(seed?.shipping_fee));
  const [docNo, setDocNo] = useState(initial?.doc_no ?? "");
  const [payLater, setPayLater] = useState(isExpense && Boolean(initial) && !initial?.cash_account_id);
  const [paymentMethod, setPaymentMethod] = useState(seed?.payment_method ?? "");
  const [cashAccountId, setCashAccountId] = useState<string | null>(seed?.cash_account_id ?? defaultCashAccountId ?? null);
  const [toAccountId, setToAccountId] = useState<string | null>(seed?.to_account_id ?? null);
  const [amount, setAmount] = useState(isTransfer ? fx(seed?.total) : 0);
  const [includesTax, setIncludesTax] = useState(seed?.price_includes_tax ?? false);
  const [reference, setReference] = useState(seed?.reference ?? "");
  const [message, setMessage] = useState(seed?.message ?? "");
  const [memo, setMemo] = useState(seed?.memo ?? "");
  const [tagIds, setTagIds] = useState<string[]>(() => (seed?.tag_list ?? []).map((t) => t.id));
  const [discountType, setDiscountType] = useState<"pct" | "amount">(seed?.discount_type ?? "pct");
  const [discountValue, setDiscountValue] = useState(seed?.discount_type === "amount" ? fx(seed?.discount_value) : (seed?.discount_value ?? 0));
  const [withholding, setWithholding] = useState((seed?.withholding_amount ?? 0) > 0);
  const [whType, setWhType] = useState<"pct" | "amount">(seed?.withholding_type ?? "amount");
  const [whValue, setWhValue] = useState(seed?.withholding_type === "pct" ? (seed?.withholding_value ?? 0) : fx(seed?.withholding_value));
  const [whAccountId, setWhAccountId] = useState<string | null>(seed?.withholding_account_id ?? null);
  const [deposit, setDeposit] = useState((seed?.deposit_amount ?? 0) > 0);
  const [depositAmount, setDepositAmount] = useState(fx(seed?.deposit_amount));
  const [depositAccountId, setDepositAccountId] = useState<string | null>(seed?.deposit_account_id ?? null);
  const [lines, setLines] = useState<Line[]>(() =>
    seed && seed.lines.length > 0
      ? seed.lines.map((line, i) => ({
          key: nextKey++, product_id: line.product_id, account_id: line.account_id, description: line.description,
          qty: line.qty, unit: line.unit ?? "", discount_pct: line.discount_pct, tax_id: line.tax_id,
          unit_price: initRate === 1 ? line.unit_price : (seed.fx_prices?.[i] ?? fx(line.unit_price)),
        }))
      : [blankLine(), blankLine()],
  );
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const rateOf = (taxId: string | null) => (taxId ? (taxes.find((tax) => tax.id === taxId)?.rate ?? null) : null);

  // The footer, added up as the database will.
  const t = useMemo(() => {
    let subtotal = 0, tax = 0, lineDiscount = 0;
    for (const line of lines) {
      if (line.unit_price === 0) continue;
      const lt = lineTotals({ qty: line.qty, unit_price: line.unit_price, discount_pct: line.discount_pct, rate: rateOf(line.tax_id) }, includesTax);
      subtotal += lt.amount;
      tax += lt.tax;
      lineDiscount += round((line.qty || 1) * line.unit_price * (line.discount_pct / 100), 2);
    }
    subtotal = round(subtotal, 2);
    const discount = isSale && discountValue > 0 ? round(discountType === "pct" ? (subtotal * Math.min(discountValue, 100)) / 100 : discountValue, 2) : 0;
    const fee = isSale && shipping ? shippingFee : 0;
    const total = isTransfer ? amount : round(subtotal - discount + tax + fee, 2);
    const wh = canWithhold && withholding && whValue > 0 ? round(whType === "pct" ? (total * Math.min(whValue, 100)) / 100 : whValue, 2) : 0;
    const dep = canDeposit && deposit ? depositAmount : 0;
    const paidBefore = initial ? initial.amount_paid - (initial.withholding_amount ?? 0) - (initial.deposit_amount ?? 0) : 0;
    const items = lines.reduce((n, line) => n + (line.product_id || line.description.trim() ? line.qty || 1 : 0), 0);
    return { subtotal, tax, lineDiscount: round(lineDiscount, 2), discount, fee, total, wh, dep, items, due: round(total - wh - dep - (isInvoice ? paidBefore : 0), 2) };
    // eslint-disable-next-line react-hooks/exhaustive-deps -- rateOf only reads `taxes`
  }, [lines, includesTax, taxes, discountType, discountValue, shipping, shippingFee, withholding, whType, whValue, deposit, depositAmount, amount]);

  const needsCash = isCash || isTransfer || (isExpense && !payLater);
  const showDue = isInvoice || (isExpense && payLater) || isPurchaseDoc;
  const hasTerm = isInvoice || (isExpense && payLater) || isOrder;
  const needsVendor = isInvoice || isOrder || isQuote;
  const cashLabel = { receive_money: "Deposit to", spend_money: "Pay from", transfer: "Transfer from", expense: "Pay from" }[type as string] ?? "Cash/bank account";
  const cur = currencies.find((c) => c.code === currency);
  const symbol = cur?.symbol ?? currency;
  const foreign = currency !== "IDR";
  const money = (v: number) => formatMoney(v, currency, symbol);
  function pickCurrency(code: string) {
    setCurrency(code);
    setRate(code === "IDR" ? 1 : (currencies.find((c) => c.code === code)?.rate ?? 1));
  }
  const contactWord = isCash ? (type === "receive_money" ? "Payer" : "Payee") : meta.contactLabel;

  function patch(key: number, changes: Partial<Line>) {
    setLines((current) => current.map((line) => (line.key === key ? { ...line, ...changes } : line)));
  }
  function pickProduct(key: number, productId: string | null) {
    const product = products.find((item) => item.id === productId);
    if (!product) return patch(key, { product_id: null });
    patch(key, {
      product_id: product.id, description: product.name, unit: product.unit,
      unit_price: isPurchase ? product.buy_price || product.unit_cost : product.sell_price,
      account_id: null, // the server takes the product's own account
    });
  }
  function pickContact(id: string | null) {
    setContactId(id);
    const c = contacts.find((x) => x.id === id);
    if (!c) return;
    if (!email && c.email) setEmail(c.email);
    if (!billingAddress && c.address) setBillingAddress(c.address);
    if ((isInvoice || isOrder) && c.default_term) applyTerm(c.default_term, date);
  }
  function applyTerm(name: string, from: string) {
    setTermName(name);
    const term = terms.find((x) => x.name === name);
    if (term && name !== "Custom") setDueDate(addDays(from, term.days));
  }
  function changeDate(value: string) {
    setDate(value);
    if (termName !== "Custom") applyTerm(termName, value);
  }

  async function submit(event: SubmitLike) {
    event.preventDefault();
    setError(null);
    if (meta.contactLabel && needsVendor && !contactId) return setError(`Choose a ${meta.contactLabel.toLowerCase()} first.`);
    if (isRequest && !requester.trim()) return setError("Enter the procurement staff who asks for it.");
    if (isRequest && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email.trim())) return setError("Enter a valid email for the procurement staff.");
    if (needsCash && !cashAccountId) return setError(`Choose the account to ${cashLabel.toLowerCase()}.`);
    if (isTransfer && amount <= 0) return setError("Enter the transfer amount.");
    if (t.wh > 0 && !whAccountId) return setError("Choose the account the withholding is recorded on.");
    if (t.dep > 0 && !depositAccountId) return setError(`Choose the account the deposit ${isSale ? "went into" : "was paid from"}.`);
    if (!isTransfer && t.due < 0) return setError("Withholding and deposit are more than the total.");

    setPending(true);
    const result = isPurchaseDoc ? await write<string>("purchase_doc.save", {
      id: initial?.id, doc_type: type, doc_no: docNo.trim(), date, due_date: dueDate || null, term_name: isOrder ? termName : "",
      contact_id: isRequest ? null : contactId, email: email.trim(), billing_address: billingAddress,
      requester: requester.trim(), urgency, budget_year: isRequest ? budgetYear : null,
      price_includes_tax: includesTax, reference, message, memo, tag_ids: tagIds, source_id: initial ? undefined : source?.id,
      lines: lines.map((line) => ({
        product_id: line.product_id, account_id: isRequest ? null : line.account_id, description: line.description, qty: line.qty,
        unit: line.unit, unit_price: priced ? line.unit_price : 0, tax_id: priced ? line.tax_id : null,
      })),
    }) : await write<string>("document.save", {
      id: initial?.id, doc_type: type, doc_no: docNo.trim(), date, currency, exchange_rate: foreign ? rate : 1,
      due_date: showDue ? dueDate : null, term_name: showDue ? termName : "",
      contact_id: contactId, email, billing_address: billingAddress,
      shipping: isSale && shipping, shipping_address: shippingAddress, shipping_date: shippingDate, ship_via: shipVia,
      tracking_no: trackingNo, shipping_fee: shippingFee,
      cash_account_id: needsCash ? cashAccountId : null, to_account_id: isTransfer ? toAccountId : null,
      payment_method: isExpense ? paymentMethod : "",
      price_includes_tax: includesTax, reference, message, memo, tag_ids: tagIds,
      discount_type: discountType, discount_value: isSale ? discountValue : 0,
      withholding_type: whType, withholding_value: canWithhold && withholding ? whValue : 0, withholding_account_id: whAccountId,
      deposit_amount: canDeposit && deposit ? depositAmount : 0, deposit_account_id: depositAccountId,
      amount: isTransfer ? amount : undefined, source_id: initial ? undefined : source?.id,
      lines: isTransfer ? [] : lines.map((line) => ({
        product_id: line.product_id, account_id: line.account_id, description: line.description, qty: line.qty,
        unit: line.unit, unit_price: line.unit_price, discount_pct: isSale ? line.discount_pct : 0, tax_id: line.tax_id,
      })),
    });
    if (!result.ok) {
      setError(result.error);
      setPending(false);
      return;
    }
    if (files.length) await uploadFiles("document", result.data, files);
    toast.success(`${meta.label} ${initial ? "updated" : "created"}.`);
    await go(docHref(type, result.data));
  }

  const field = "space-y-1.5";
  return (
    <form onSubmit={submit} className="space-y-6" noValidate>
      {/* Who and how, with the total in sight */}
      <section className="card">
        <div className="grid gap-5 p-5 lg:grid-cols-[minmax(0,1fr)_auto]">
          <div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-3">
            {needsCash || isTransfer || isExpense ? (
              <div className={field}>
                <Label htmlFor="doc-cash">{cashLabel}{needsCash ? <span className="text-negative"> *</span> : null}</Label>
                {needsCash
                  ? <AccountSelect id="doc-cash" accounts={accounts} categories={CASH_CATEGORIES} value={cashAccountId} onChange={setCashAccountId} placeholder="Choose a cash/bank account" />
                  : <p className="flex h-9 items-center rounded-lg border border-dashed px-3 text-sm text-muted-foreground">Paid later, as a payable</p>}
                {isExpense ? (
                  <label className="flex cursor-pointer items-center gap-2 pt-1 text-sm">
                    <Checkbox checked={payLater} onCheckedChange={(on) => setPayLater(on === true)} />Pay later
                  </label>
                ) : null}
              </div>
            ) : null}
            {isTransfer ? (
              <>
                <div className={field}>
                  <Label htmlFor="doc-to">Deposit to<span className="text-negative"> *</span></Label>
                  <AccountSelect id="doc-to" accounts={accounts.filter((a) => a.id !== cashAccountId)} categories={CASH_CATEGORIES} value={toAccountId} onChange={setToAccountId} placeholder="Choose the destination" />
                </div>
                <div className={field}>
                  <Label htmlFor="doc-amount">Amount<span className="text-negative"> *</span></Label>
                  <MoneyInput id="doc-amount" value={amount} onChange={setAmount} />
                </div>
              </>
            ) : null}
            {contactWord ? (
              <div className={field}>
                <Label htmlFor="doc-contact">{contactWord}{needsVendor || (isExpense && payLater) ? <span className="text-negative"> *</span> : null}</Label>
                <ContactSelect id="doc-contact" contacts={contacts} kind={meta.contactKind} value={contactId} onChange={pickContact} clearable={!needsVendor} />
              </div>
            ) : null}
            {isRequest ? (
              <div className={field}>
                <Label htmlFor="doc-requester">Procurement staff<span className="text-negative"> *</span></Label>
                <Input id="doc-requester" value={requester} onChange={(e) => setRequester(e.target.value)} maxLength={120} placeholder="Who asks for the goods" autoComplete="off" />
              </div>
            ) : null}
            {isInvoice || isPurchaseDoc ? (
              <div className={field}>
                <Label htmlFor="doc-email">Email{isRequest ? <span className="text-negative"> *</span> : null}</Label>
                <Input id="doc-email" type="email" value={email} onChange={(e) => setEmail(e.target.value)} placeholder="name@example.com" autoComplete="off" />
              </div>
            ) : null}
            {isRequest ? (
              <div className={field}>
                <Label htmlFor="doc-urgency">Urgency level<span className="text-negative"> *</span></Label>
                <select id="doc-urgency" className="field" value={urgency} onChange={(e) => setUrgency(e.target.value as Urgency)}>
                  <option value="low">Low</option>
                  <option value="medium">Medium</option>
                  <option value="high">High</option>
                </select>
              </div>
            ) : null}
            {isSale ? (
              <label className="flex cursor-pointer items-center gap-2.5 self-end pb-2 text-sm">
                <Switch checked={shipping} onCheckedChange={setShipping} />Shipping info
              </label>
            ) : null}
          </div>
          <div className="text-left lg:text-right">
            <p className="text-sm text-muted-foreground">{priced ? "Total" : "Total items"}</p>
            <p className="num text-3xl font-semibold tracking-tight">{priced ? money(t.total) : t.items.toLocaleString("id-ID")}</p>
            {foreign ? <p className="num text-xs text-muted-foreground">≈ {formatRupiah(t.total * rate)}</p> : null}
          </div>
        </div>

        {/* Dates, numbers, tags */}
        <div className="grid gap-4 border-t border-dashed p-5 sm:grid-cols-2 xl:grid-cols-4">
          {isInvoice || isExpense || isOrder || isQuote ? (
            <div className={`${field} xl:row-span-2`}>
              <Label htmlFor="doc-billing">Billing address</Label>
              <Textarea id="doc-billing" value={billingAddress} onChange={(e) => setBillingAddress(e.target.value)} rows={4} maxLength={500} placeholder="e.g. Jl. Raya Ubud No. 12, Gianyar" />
            </div>
          ) : null}
          <div className={field}>
            <Label htmlFor="doc-date">Transaction date</Label>
            <Input id="doc-date" type="date" value={date} onChange={(e) => changeDate(e.target.value)} required />
          </div>
          {showDue ? (
            <>
              <div className={field}>
                <Label htmlFor="doc-due">{isQuote ? "Expiry date" : "Due date"}</Label>
                <Input id="doc-due" type="date" value={dueDate ?? ""} min={date} onChange={(e) => { setDueDate(e.target.value); setTermName("Custom"); }} />
              </div>
              {hasTerm ? (
                <div className={field}>
                  <Label htmlFor="doc-term">Term</Label>
                  <select id="doc-term" className="field" value={termName} onChange={(e) => applyTerm(e.target.value, date)}>
                    {activeTerms.some((x) => x.name === termName) ? null : <option value={termName}>{termName}</option>}
                    {activeTerms.map((x) => <option key={x.id} value={x.name}>{x.name}</option>)}
                  </select>
                </div>
              ) : null}
            </>
          ) : null}
          <div className={field}>
            <Label htmlFor="doc-no">{isExpense ? "Expense no." : "Transaction no."}</Label>
            <Input id="doc-no" value={docNo} onChange={(e) => setDocNo(e.target.value)} maxLength={60} placeholder="Auto" autoComplete="off" />
          </div>
          {isRequest ? (
            <div className={field}>
              <Label htmlFor="doc-budget">Related budget year</Label>
              <NumberInput id="doc-budget" value={budgetYear} onChange={(v) => setBudgetYear(Math.round(v))} />
            </div>
          ) : null}
          {isInvoice || isCash || isExpense || isOrder || isQuote ? (
            <div className={field}>
              <Label htmlFor="doc-ref">{isSale ? "Customer reference no." : isPurchase ? "Vendor reference no." : "Reference no."}</Label>
              <Input id="doc-ref" value={reference} onChange={(e) => setReference(e.target.value)} maxLength={100} placeholder="Optional" />
            </div>
          ) : null}
          {isExpense ? (
            <div className={field}>
              <Label htmlFor="doc-method">Payment method</Label>
              <select id="doc-method" className="field" value={paymentMethod} onChange={(e) => setPaymentMethod(e.target.value)}>
                <option value="">Choose a method</option>
                {paymentMethods.filter((m) => m.is_active || m.name === paymentMethod).map((m) => <option key={m.id} value={m.name}>{m.name}</option>)}
              </select>
            </div>
          ) : null}
          <div className={field}>
            <Label htmlFor="doc-tags">Tags</Label>
            <TagSelect id="doc-tags" tags={tags} value={tagIds} onChange={setTagIds} />
          </div>
        </div>

        {isSale && shipping ? (
          <div className="grid gap-4 border-t border-dashed bg-muted/30 p-5 sm:grid-cols-2 xl:grid-cols-4">
            <div className={`${field} xl:row-span-2`}>
              <Label htmlFor="doc-shipaddr">Shipping address</Label>
              <Textarea id="doc-shipaddr" value={shippingAddress} onChange={(e) => setShippingAddress(e.target.value)} rows={4} maxLength={500} />
              <button type="button" className="cursor-pointer text-xs font-medium text-primary hover:underline" onClick={() => setShippingAddress(billingAddress)}>Same as billing address</button>
            </div>
            <div className={field}>
              <Label htmlFor="doc-shipdate">Shipping date</Label>
              <Input id="doc-shipdate" type="date" value={shippingDate ?? ""} onChange={(e) => setShippingDate(e.target.value)} />
            </div>
            <div className={field}>
              <Label htmlFor="doc-shipvia">Ship via</Label>
              <Input id="doc-shipvia" value={shipVia} onChange={(e) => setShipVia(e.target.value)} maxLength={100} placeholder="e.g. JNE, J&T Express" />
            </div>
            <div className={field}>
              <Label htmlFor="doc-tracking">Tracking no.</Label>
              <Input id="doc-tracking" value={trackingNo} onChange={(e) => setTrackingNo(e.target.value)} maxLength={100} />
            </div>
          </div>
        ) : null}
      </section>

      {/* Lines */}
      {isTransfer ? null : (
        <section className="card">
          <header className="flex flex-wrap items-center justify-between gap-3 border-b px-4 py-3">
            <div className="flex flex-wrap items-center gap-x-4 gap-y-2">
              <h2 className="text-base font-medium">{productMode ? "Products" : isExpense ? "Expenses" : type === "receive_money" ? "Received for" : "Payment for"}</h2>
              {currencies.length > 1 ? (
                <div className="flex flex-wrap items-center gap-2 text-sm">
                  <Label htmlFor="doc-currency" className="sr-only">Currency</Label>
                  <select id="doc-currency" className="field w-24" value={currency} onChange={(e) => pickCurrency(e.target.value)}>
                    {currencies.filter((c) => c.is_active || c.code === currency).map((c) => <option key={c.code} value={c.code}>{c.code}</option>)}
                  </select>
                  {foreign ? (
                    <label className="flex items-center gap-1.5 text-muted-foreground">
                      <span className="whitespace-nowrap">{symbol} 1 = Rp</span>
                      <MoneyInput aria-label={`Exchange rate, rupiah per ${currency}`} className="w-28" value={rate} onChange={(v) => setRate(v || 1)} />
                      <span className="text-xs whitespace-nowrap">rate of {cur?.rate_date ?? "today"}</span>
                    </label>
                  ) : null}
                </div>
              ) : null}
            </div>
            {activeTaxes.length > 0 && priced ? (
              <label className="flex cursor-pointer items-center gap-2.5 text-sm">
                <Switch checked={includesTax} onCheckedChange={setIncludesTax} />Price includes tax
              </label>
            ) : null}
          </header>
          <div className="overflow-x-auto">
            <table className="tbl min-w-[900px]">
              <thead>
                <tr>
                  <th className={productMode ? "w-[24%]" : "w-[30%]"}>{productMode ? "Product" : isExpense ? "Expense account" : type === "receive_money" ? "Receive from (account)" : "Payment for (account)"}</th>
                  <th>Description</th>
                  {productMode ? <><th className="right w-20">Qty</th><th className="w-20">Units</th>{priced ? <th className="right w-36">Unit price</th> : null}</> : null}
                  {isSale ? <th className="right w-20">Disc. %</th> : null}
                  {activeTaxes.length > 0 && priced ? <th className="w-32">Tax</th> : null}
                  {priced ? <th className="right w-36">Amount</th> : null}
                  <th className="w-10"><span className="sr-only">Remove line</span></th>
                </tr>
              </thead>
              <tbody>
                {lines.map((line, index) => {
                  const n = index + 1;
                  const lt = lineTotals({ qty: line.qty, unit_price: line.unit_price, discount_pct: isSale ? line.discount_pct : 0, rate: rateOf(line.tax_id) }, includesTax);
                  return (
                    <tr key={line.key} className="align-top [&>td]:py-2">
                      <td className="space-y-1.5">
                        {productMode ? (
                          <>
                            <ProductSelect aria-label={`Product, line ${n}`} products={products} value={line.product_id} onChange={(id) => pickProduct(line.key, id)} clearable placeholder="Choose a product" />
                            {line.product_id || isRequest ? null : (
                              <AccountSelect aria-label={`Account, line ${n}`} accounts={accounts} categories={meta.lineCategories ?? undefined} value={line.account_id} onChange={(id) => patch(line.key, { account_id: id })} clearable placeholder="…or an account" />
                            )}
                          </>
                        ) : (
                          <AccountSelect aria-label={`Account, line ${n}`} accounts={accounts} categories={meta.lineCategories ?? undefined} value={line.account_id} onChange={(id) => patch(line.key, { account_id: id })} placeholder="Choose an account" />
                        )}
                      </td>
                      <td><Input aria-label={`Description, line ${n}`} value={line.description} onChange={(e) => patch(line.key, { description: e.target.value })} maxLength={300} /></td>
                      {productMode ? (
                        <>
                          <td><NumberInput aria-label={`Quantity, line ${n}`} value={line.qty} onChange={(qty) => patch(line.key, { qty })} /></td>
                          <td><Input aria-label={`Unit, line ${n}`} value={line.unit} onChange={(e) => patch(line.key, { unit: e.target.value })} maxLength={20} placeholder="pcs" /></td>
                          {priced ? <td><MoneyInput aria-label={`Unit price, line ${n}`} value={line.unit_price} onChange={(unit_price) => patch(line.key, { unit_price })} /></td> : null}
                        </>
                      ) : null}
                      {isSale ? <td><NumberInput aria-label={`Discount, line ${n}`} value={line.discount_pct} max={100} onChange={(discount_pct) => patch(line.key, { discount_pct })} /></td> : null}
                      {activeTaxes.length > 0 && priced ? (
                        <td>
                          <select aria-label={`Tax, line ${n}`} className="field" value={line.tax_id ?? ""} onChange={(e) => patch(line.key, { tax_id: e.target.value || null })}>
                            <option value="">No tax</option>
                            {activeTaxes.map((tax) => <option key={tax.id} value={tax.id}>{tax.name}</option>)}
                          </select>
                        </td>
                      ) : null}
                      {priced ? (
                        <td>
                          {productMode
                            ? <p className="num pt-2 text-right font-medium">{money(includesTax ? lt.gross : lt.amount).replace(/^\S+ /, "")}</p>
                            : <MoneyInput aria-label={`Amount, line ${n}`} value={line.unit_price} onChange={(unit_price) => patch(line.key, { unit_price, qty: 1 })} />}
                        </td>
                      ) : null}
                      <td>
                        <Button type="button" variant="ghost" size="icon" aria-label={`Remove line ${n}`} disabled={lines.length === 1}
                          onClick={() => setLines((current) => current.filter((item) => item.key !== line.key))}>
                          <Trash2Icon />
                        </Button>
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
          <div className="border-t px-4 py-3">
            <Button type="button" variant="outline" onClick={() => setLines((current) => [...current, blankLine()])}><PlusIcon />Add line</Button>
          </div>
        </section>
      )}

      {/* Message and memo beside the totals */}
      <section className="grid gap-6 md:grid-cols-[minmax(0,1fr)_24rem]">
        <div className="space-y-4">
          {isInvoice || isPurchaseDoc ? (
            <div className={field}>
              <Label htmlFor="doc-message">Message</Label>
              <Textarea id="doc-message" value={message} onChange={(e) => setMessage(e.target.value)} rows={3} maxLength={1000} placeholder={isSale ? "Shown to the customer on the invoice" : isRequest ? "What the goods are for" : "Note for the vendor"} />
            </div>
          ) : null}
          <div className={field}>
            <Label htmlFor="doc-memo">Memo</Label>
            <Textarea id="doc-memo" value={memo} onChange={(e) => setMemo(e.target.value)} rows={3} maxLength={500} placeholder={isPurchaseDoc ? "Internal note" : "Internal note, also recorded in the journal"} />
          </div>
          <div className={field}>
            <p className="text-sm font-medium">Attachments</p>
            {initial
              ? <Attachments ownerType="document" ownerId={initial.id} initial={initial.attachments ?? []} writable />
              : <PendingFiles files={files} onChange={setFiles} />}
          </div>
        </div>

        {isRequest ? (
          <div className="card h-fit p-4">
            <dl className="text-sm">
              <div className="flex justify-between gap-4 text-base font-semibold"><dt>Total items</dt><dd className="num">{t.items.toLocaleString("id-ID")}</dd></div>
            </dl>
          </div>
        ) : isTransfer ? null : (
          <div className="card h-fit p-4">
            <dl className="space-y-2.5 text-sm">
              <div className="flex justify-between gap-4 font-medium"><dt>Subtotal</dt><dd className="num">{money(t.subtotal)}</dd></div>
              {isSale && t.lineDiscount > 0 ? <div className="flex justify-between gap-4"><dt className="text-muted-foreground">Discount per lines</dt><dd className="num">{money(t.lineDiscount)}</dd></div> : null}
              {isSale ? (
                <div className="flex items-center justify-between gap-3">
                  <dt className="text-muted-foreground">Discount</dt>
                  <dd className="flex items-center gap-2">
                    <KindToggle label="Discount kind" value={discountType} onChange={setDiscountType} />
                    {discountType === "pct"
                      ? <NumberInput aria-label="Discount percent" className="w-20" value={discountValue} max={100} onChange={setDiscountValue} />
                      : <MoneyInput aria-label="Discount amount" className="w-32" value={discountValue} onChange={setDiscountValue} />}
                  </dd>
                </div>
              ) : null}
              {isSale && t.discount > 0 ? <div className="flex justify-between gap-4 text-muted-foreground"><dt>Discount amount</dt><dd className="num">−{money(t.discount)}</dd></div> : null}
              {t.tax > 0 ? <div className="flex justify-between gap-4"><dt className="text-muted-foreground">Tax{includesTax ? " (included)" : ""}</dt><dd className="num">{money(t.tax)}</dd></div> : null}
              {isSale && shipping ? (
                <div className="flex items-center justify-between gap-3">
                  <dt className="text-muted-foreground">Shipping fee</dt>
                  <dd><MoneyInput aria-label="Shipping fee" className="w-32" value={shippingFee} onChange={setShippingFee} /></dd>
                </div>
              ) : null}
              <div className="flex justify-between gap-4 border-t border-dashed pt-2.5 text-base font-semibold"><dt>Total</dt><dd className="num">{money(t.total)}</dd></div>

              {canWithhold ? (
                <div className="space-y-2 pt-1">
                  <label className="flex cursor-pointer items-center gap-2"><Checkbox checked={withholding} onCheckedChange={(on) => setWithholding(on === true)} />Withholding</label>
                  {withholding ? (
                    <div className="space-y-2 rounded-lg bg-muted/50 p-2.5">
                      <div className="flex items-center gap-2">
                        <KindToggle label="Withholding kind" value={whType} onChange={setWhType} />
                        {whType === "pct"
                          ? <NumberInput aria-label="Withholding percent" className="w-20" value={whValue} max={100} onChange={setWhValue} />
                          : <MoneyInput aria-label="Withholding amount" className="flex-1" value={whValue} onChange={setWhValue} />}
                        <span className="num ml-auto">−{money(t.wh)}</span>
                      </div>
                      <AccountSelect aria-label="Withholding account" accounts={accounts} value={whAccountId} onChange={setWhAccountId} placeholder={isSale ? "Account, e.g. prepaid PPh 23" : "Account, e.g. PPh 23 payable"} />
                    </div>
                  ) : null}
                </div>
              ) : null}
              {canDeposit ? (
                <div className="space-y-2">
                  <label className="flex cursor-pointer items-center gap-2"><Checkbox checked={deposit} onCheckedChange={(on) => setDeposit(on === true)} />Deposit</label>
                  {deposit ? (
                    <div className="space-y-2 rounded-lg bg-muted/50 p-2.5">
                      <div className="flex items-center gap-2">
                        <MoneyInput aria-label="Deposit amount" className="flex-1" value={depositAmount} onChange={setDepositAmount} />
                        <span className="num">−{money(t.dep)}</span>
                      </div>
                      <AccountSelect aria-label="Deposit account" accounts={accounts} categories={CASH_CATEGORIES} value={depositAccountId} onChange={setDepositAccountId} placeholder={isSale ? "Deposited to" : "Paid from"} />
                    </div>
                  ) : null}
                </div>
              ) : null}
              {isInvoice || t.wh > 0 ? (
                <div className="flex items-baseline justify-between gap-4 border-t border-dashed pt-2.5 text-lg font-semibold">
                  <dt>{isInvoice ? "Balance due" : "Paid"}</dt><dd className="num">{money(isInvoice ? t.due : t.total - t.wh)}</dd>
                </div>
              ) : null}
            </dl>
          </div>
        )}
      </section>

      <FormError message={error} />
      <div className="flex flex-wrap justify-end gap-2 border-t pt-4">
        <a href={initial ? docHref(type, initial.id) : meta.listHref} className="btn btn-outline">Cancel</a>
        <Button type="submit" disabled={pending}>{pending ? <Spinner /> : null}{initial ? "Save changes" : `Create ${meta.label.toLowerCase()}`}</Button>
      </div>
    </form>
  );
}
