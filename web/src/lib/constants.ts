import type { AccountCategoryKey, AccountClass, DocStatus, DocType, Role } from "./types";

export const APP_NAME = "Treelogy Finance";

export const ACCOUNT_CATEGORIES: { key: AccountCategoryKey; name: string; class: AccountClass; normal: "debit" | "credit" }[] = [
  { key: "cash_bank", name: "Cash & bank", class: "asset", normal: "debit" },
  { key: "accounts_receivable", name: "Accounts receivable (A/R)", class: "asset", normal: "debit" },
  { key: "inventory", name: "Inventory", class: "asset", normal: "debit" },
  { key: "other_current_asset", name: "Other current assets", class: "asset", normal: "debit" },
  { key: "fixed_asset", name: "Fixed assets", class: "asset", normal: "debit" },
  { key: "accumulated_depreciation", name: "Depreciation & amortization", class: "asset", normal: "credit" },
  { key: "other_asset", name: "Other assets", class: "asset", normal: "debit" },
  { key: "accounts_payable", name: "Accounts payable (A/P)", class: "liability", normal: "credit" },
  { key: "credit_card", name: "Credit card", class: "liability", normal: "credit" },
  { key: "other_current_liability", name: "Other current liabilities", class: "liability", normal: "credit" },
  { key: "long_term_liability", name: "Long-term liabilities", class: "liability", normal: "credit" },
  { key: "equity", name: "Equity", class: "equity", normal: "credit" },
  { key: "revenue", name: "Income", class: "income", normal: "credit" },
  { key: "cogs", name: "Cost of goods sold", class: "expense", normal: "debit" },
  { key: "expense", name: "Expenses", class: "expense", normal: "debit" },
  { key: "other_income", name: "Other income", class: "income", normal: "credit" },
  { key: "other_expense", name: "Other expenses", class: "expense", normal: "debit" },
];

export const CATEGORY_NAME = Object.fromEntries(ACCOUNT_CATEGORIES.map((c) => [c.key, c.name])) as Record<
  AccountCategoryKey,
  string
>;

/** Categories money can be paid from or received into. */
export const CASH_CATEGORIES: AccountCategoryKey[] = ["cash_bank", "credit_card"];

export type DocMeta = {
  type: DocType;
  /** "Sales invoice" */
  label: string;
  /** Base route of the list this document belongs to. */
  listHref: string;
  /** Route of one document, without the id. */
  baseHref: string;
  contactLabel: string | null;
  contactKind: "customer" | "supplier" | "any";
  /** Lines pick a product (with an account behind it) or just an account. */
  lineMode: "product" | "account";
  hasDueDate: boolean;
  /** Which account categories a line may post to, most likely first. */
  lineCategories: AccountCategoryKey[] | null;
};

export const DOC_META: Record<DocType, DocMeta> = {
  sales_invoice: {
    type: "sales_invoice", label: "Sales invoice", listHref: "/penjualan", baseHref: "/penjualan/faktur",
    contactLabel: "Customer", contactKind: "customer", lineMode: "product", hasDueDate: true,
    lineCategories: ["revenue", "other_income"],
  },
  purchase_invoice: {
    type: "purchase_invoice", label: "Purchase invoice", listHref: "/pembelian", baseHref: "/pembelian",
    contactLabel: "Vendor", contactKind: "supplier", lineMode: "product", hasDueDate: true,
    lineCategories: null,
  },
  expense: {
    type: "expense", label: "Expense", listHref: "/biaya", baseHref: "/biaya",
    contactLabel: "Beneficiary", contactKind: "any", lineMode: "account", hasDueDate: true,
    lineCategories: ["expense", "cogs", "other_expense", "other_current_asset", "fixed_asset"],
  },
  receive_money: {
    type: "receive_money", label: "Receive money", listHref: "/kas-bank", baseHref: "/kas-bank/transaksi",
    contactLabel: "Received from", contactKind: "any", lineMode: "account", hasDueDate: false,
    lineCategories: null,
  },
  spend_money: {
    type: "spend_money", label: "Pay money", listHref: "/kas-bank", baseHref: "/kas-bank/transaksi",
    contactLabel: "Paid to", contactKind: "any", lineMode: "account", hasDueDate: false,
    lineCategories: null,
  },
  transfer: {
    type: "transfer", label: "Transfer funds", listHref: "/kas-bank", baseHref: "/kas-bank/transaksi",
    contactLabel: null, contactKind: "any", lineMode: "account", hasDueDate: false,
    lineCategories: null,
  },
  purchase_order: {
    type: "purchase_order", label: "Purchase order", listHref: "/pembelian?tab=order", baseHref: "/pembelian/pesanan",
    contactLabel: "Vendor", contactKind: "supplier", lineMode: "product", hasDueDate: true,
    lineCategories: null,
  },
  purchase_quote: {
    type: "purchase_quote", label: "Purchase quote", listHref: "/pembelian?tab=quote", baseHref: "/pembelian/penawaran",
    contactLabel: "Vendor", contactKind: "supplier", lineMode: "product", hasDueDate: true,
    lineCategories: null,
  },
  purchase_request: {
    type: "purchase_request", label: "Purchase request", listHref: "/pembelian?tab=request", baseHref: "/pembelian/permintaan",
    contactLabel: null, contactKind: "supplier", lineMode: "product", hasDueDate: true,
    lineCategories: null,
  },
  purchase_join: {
    type: "purchase_join", label: "Join invoice", listHref: "/pembelian?tab=join", baseHref: "/pembelian/gabungan",
    contactLabel: "Vendor", contactKind: "supplier", lineMode: "product", hasDueDate: true,
    lineCategories: null,
  },
};

/** Where to create each kind of purchase, in the order of Jurnal's "Create new purchase" menu. */
export const PURCHASE_CREATE: { type: DocType; label: string; href: string }[] = [
  { type: "purchase_invoice", label: "Purchase invoice", href: "/pembelian/baru" },
  { type: "purchase_join", label: "Join invoice", href: "/pembelian/gabungan/baru" },
  { type: "purchase_order", label: "Purchase order", href: "/pembelian/pesanan/baru" },
  { type: "purchase_quote", label: "Purchase quote", href: "/pembelian/penawaran/baru" },
  { type: "purchase_request", label: "Purchase request", href: "/pembelian/permintaan/baru" },
];

/** The page that creates a document of this type, optionally from another one. */
export function createHref(type: DocType, fromId?: string): string {
  const base = PURCHASE_CREATE.find((c) => c.type === type)?.href ?? `${DOC_META[type].baseHref}/baru`;
  return fromId ? `${base}?dari=${fromId}` : base;
}

export const URGENCY: Record<"low" | "medium" | "high", { label: string; tone: "muted" | "warning" | "negative" }> = {
  low: { label: "Low", tone: "muted" },
  medium: { label: "Medium", tone: "warning" },
  high: { label: "High", tone: "negative" },
};

export function docHref(type: DocType, id: string): string {
  return `${DOC_META[type].baseHref}/${id}`;
}

export const DOC_STATUS: Record<DocStatus, { label: string; tone: "warning" | "info" | "positive" | "muted" }> = {
  open: { label: "Unpaid", tone: "warning" },
  partial: { label: "Partially paid", tone: "info" },
  paid: { label: "Paid", tone: "positive" },
  void: { label: "Void", tone: "muted" },
  closed: { label: "Closed", tone: "muted" },
};

/** Status words for documents that are not paid (order, quote, request): open or closed, never "Unpaid". */
export function statusLabel(type: DocType, status: DocStatus): string {
  if (type === "purchase_order" || type === "purchase_quote" || type === "purchase_request") {
    return status === "open" ? "Open" : DOC_STATUS[status].label;
  }
  return DOC_STATUS[status].label;
}

export const ROLE_LABEL: Record<Role, string> = {
  owner: "Owner",
  admin: "Admin",
  accountant: "Accountant",
  viewer: "Viewer",
};

export const ROLE_HINT: Record<Role, string> = {
  owner: "Full access, including managing admins",
  admin: "Settings, users, lock period and all transactions",
  accountant: "Record and edit transactions",
  viewer: "View data and reports without changing anything",
};

export const JOURNAL_SOURCE: Record<string, string> = {
  manual: "Journal entry",
  opening: "Opening balance",
  document: "Transaction",
  payment: "Payment",
  channel_order: "Channel sale",
  settlement: "Payout",
  depreciation: "Depreciation",
  inventory_adjustment: "Stock adjustment",
};

export const ORDER_STAGE: Record<string, string> = {
  unpaid: "Unpaid",
  to_ship: "To ship",
  shipping: "Shipping",
  delivered: "Delivered",
  completed: "Completed",
  cancelled: "Cancelled",
  returned: "Returned",
};

export const PAGE_SIZE = 50;
