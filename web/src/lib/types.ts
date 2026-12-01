/**
 * Shapes of what the API returns (see backend/src/ops.rs). Numeric columns
 * arrive as JSON numbers, dates as "YYYY-MM-DD", timestamps as ISO strings.
 */

export type Role = "owner" | "admin" | "accountant" | "viewer";

export type Me = {
  userId: string;
  email: string;
  fullName: string;
  role: Role;
  companyName: string;
  lockDate: string | null;
  booksStartDate: string;
  isPkp: boolean;
};

/** Raw `fin_me()` result. */
export type Profile = {
  user_id: string | null;
  member: { email: string; full_name: string; role: Role; is_active: boolean; must_change_password: boolean } | null;
  company: { company_name: string; lock_date: string | null; books_start_date: string; is_pkp: boolean } | null;
};

export type AccountCategoryKey =
  | "cash_bank" | "accounts_receivable" | "inventory" | "other_current_asset" | "fixed_asset"
  | "accumulated_depreciation" | "other_asset" | "accounts_payable" | "credit_card"
  | "other_current_liability" | "long_term_liability" | "equity" | "revenue" | "cogs"
  | "expense" | "other_income" | "other_expense";

export type AccountClass = "asset" | "liability" | "equity" | "income" | "expense";

export type AccountOption = { id: string; code: string; name: string; category: AccountCategoryKey; is_active: boolean };

export type Account = AccountOption & {
  description: string;
  is_system: boolean;
  bank_name: string;
  bank_account_no: string;
  bank_account_holder: string;
  currency?: string;
  has_entries: boolean;
  link_keys: string[];
};

export type AccountBalance = {
  account_id: string;
  code: string;
  name: string;
  category: AccountCategoryKey;
  category_name: string;
  class: AccountClass;
  normal_balance: "debit" | "credit";
  cash_flow: "cash" | "operating" | "investing" | "financing";
  sort: number;
  is_active: boolean;
  is_system: boolean;
  /** Debit-positive. Flip the sign for credit-normal accounts when presenting. */
  opening: number;
  debit: number;
  credit: number;
  closing: number;
};

export type Tax = {
  id: string;
  name: string;
  rate: number;
  is_active: boolean;
  sales_account_id: string;
  purchase_account_id: string;
  sales_account: string;
  purchase_account: string;
};

export type ContactOption = {
  id: string;
  name: string;
  company: string;
  is_customer: boolean;
  is_supplier: boolean;
  is_active: boolean;
  email?: string;
  address?: string;
  default_term?: string;
};

export type Contact = ContactOption & {
  is_employee: boolean;
  is_other: boolean;
  email: string;
  phone: string;
  address: string;
  npwp: string;
  notes: string;
  channel: string | null;
  created_at: string;
  receivable: number;
  payable: number;
};

export type ProductKind = "goods" | "service" | "bundle";

export type ProductOption = {
  id: string;
  sku: string;
  name: string;
  kind: ProductKind;
  unit: string;
  sell_price: number;
  buy_price: number;
  unit_cost: number;
  track_inventory: boolean;
  is_active: boolean;
};

export type DocType =
  | "sales_invoice" | "purchase_invoice" | "expense" | "receive_money" | "spend_money" | "transfer"
  | "purchase_order" | "purchase_quote" | "purchase_request" | "purchase_join";
/** Purchase documents that book nothing (Jurnal's order, quote and request). */
export type PurchaseDocType = "purchase_order" | "purchase_quote" | "purchase_request";
export type DocStatus = "open" | "partial" | "paid" | "void" | "closed";
export type Urgency = "" | "low" | "medium" | "high";

export type DocumentListRow = {
  id: string;
  doc_type: DocType;
  doc_no: string;
  date: string;
  due_date: string | null;
  status: DocStatus;
  total: number;
  amount_paid: number;
  balance_due: number;
  reference: string;
  memo: string;
  contact_id: string | null;
  contact_name: string | null;
  cash_account_id: string | null;
  cash_account_name: string | null;
  to_account_id: string | null;
  to_account_name: string | null;
  /** Account of the first line (an expense's category). */
  category?: string | null;
  category_id?: string | null;
  tags?: string[];
  urgency?: Urgency;
  requester?: string;
};

/** A row of a document list, or a journal entry on expense accounts (Jurnal's expense list shows those too). */
export type ListRow =
  | DocumentListRow
  | (Omit<DocumentListRow, "doc_type" | "status"> & { doc_type: "journal"; status: "closed"; source: string | null });

export type DocumentList = { total: number; sum: number; rows: DocumentListRow[] };

export type DocumentLine = {
  line_no: number;
  product_id: string | null;
  sku: string | null;
  product_name: string | null;
  account_id: string | null;
  account_code: string | null;
  account_name: string | null;
  description: string;
  qty: number;
  unit_price: number;
  discount_pct: number;
  tax_id: string | null;
  tax_name: string | null;
  amount: number;
  tax_amount: number;
  unit?: string | null;
};

export type JournalLine = {
  line_no?: number;
  account_id: string;
  code: string;
  name: string;
  debit: number;
  credit: number;
  description: string;
  contact_id?: string | null;
  contact_name: string | null;
  channel?: string | null;
};

export type JournalEntry = {
  id: string;
  entry_no: string;
  date: string;
  memo: string;
  source: string;
  source_id: string | null;
  source_ref: string | null;
  status: "posted" | "void";
  total: number;
  lines: JournalLine[];
  created_at?: string;
  created_by_name?: string | null;
  void_reason?: string;
  voided_at?: string | null;
  document?: { id: string; doc_type: DocType; doc_no: string } | null;
  tags?: { id: string; name: string }[];
};

export type DocumentDetail = Omit<DocumentListRow, "cash_account_name" | "to_account_name"> & {
  price_includes_tax: boolean;
  subtotal: number;
  tax_total: number;
  created_at: string;
  updated_at: string;
  voided_at: string | null;
  void_reason: string;
  cash_account_name: string | null;
  to_account_name: string | null;
  created_by_name: string | null;
  message?: string;
  term_name?: string;
  order_no?: string;
  contact_email?: string | null;
  contact_address?: string | null;
  email?: string;
  billing_address?: string;
  shipping?: boolean;
  shipping_address?: string;
  shipping_date?: string | null;
  ship_via?: string;
  tracking_no?: string;
  shipping_fee?: number;
  discount_type?: "pct" | "amount";
  discount_value?: number;
  discount_amount?: number;
  withholding_type?: "pct" | "amount";
  withholding_value?: number;
  withholding_amount?: number;
  withholding_account_id?: string | null;
  withholding_account_name?: string | null;
  deposit_amount?: number;
  deposit_account_id?: string | null;
  deposit_account_name?: string | null;
  payment_method?: string;
  currency?: string;
  exchange_rate?: number;
  currency_symbol?: string | null;
  fx_prices?: (number | null)[];
  attachments?: { id: string; file_name: string; mime_type: string; size_bytes: number }[];
  lines: DocumentLine[];
  payments: {
    id: string; pay_no: string; date: string; status: "posted" | "void"; amount: number;
    reference: string; account_name: string; account_label?: string; method?: string; direction?: "in" | "out";
  }[];
  journal: JournalEntry | null;
  tag_list?: { id: string; name: string }[];
  requester?: string;
  urgency?: Urgency;
  budget_year?: number | null;
  /** The document this one was made from (an order from a quote). */
  source?: { id: string; doc_type: DocType; doc_no: string } | null;
  /** Documents made from this one. */
  derived?: { id: string; doc_type: DocType; doc_no: string; status: DocStatus; date: string }[];
  /** What this document may be turned into. */
  next_kinds?: DocType[];
  /** The join invoice a purchase invoice is gathered into. */
  join?: { id: string; doc_no: string } | null;
  /** A join invoice's purchase invoices. */
  joined?: JoinedInvoice[];
};

export type JoinedInvoice = {
  id: string; doc_no: string; date: string; due_date: string | null; status: DocStatus;
  total: number; balance_due: number; memo: string; reference: string; join_id?: string | null;
};

export type Tag = { id: string; name: string; is_active: boolean; documents: number };

export type DocumentStats = {
  open_count: number;
  open_amount: number;
  overdue_count: number;
  overdue_amount: number;
  month_count: number;
  month_total: number;
  paid_30d: number;
  recent_count?: number;
  recent_total?: number;
  journal_month?: number;
  journal_recent?: number;
};

export type Channel = {
  channel: string;
  name: string;
  sort: number;
  order_channel: string;
  manual_source: string | null;
  auto_post: boolean;
  earns_revenue: boolean;
  term_days: number;
  receivable_account_id: string;
  revenue_account_id: string;
  fee_account_id: string;
  cogs_account_id: string | null;
  open_orders: number;
  open_gross: number;
  oldest_open: string | null;
  posted_orders: number;
  last_settlement: string | null;
};

export type ChannelOrder = {
  channel: string;
  id: string;
  created_at: string;
  order_date: string;
  stage: string;
  status: string;
  total: number;
  items: number;
  buyer: string;
  channel_key: string;
  state: "posted" | "reversed" | null;
  entry_id: string | null;
  entry_no: string | null;
  posted_date: string | null;
  gross: number | null;
  shipping: number | null;
  cogs: number | null;
  uncosted_lines: number | null;
  settlement_id: string | null;
  settle_no: string | null;
};

export type ChannelOrders = {
  total: number;
  summary: { orders: number; posted: number; gross: number; cogs: number; unsettled: number; uncosted: number };
  rows: ChannelOrder[];
};

export type SyncResult = {
  busy?: boolean;
  processed: number;
  posted: number;
  updated: number;
  reversed: number;
  unchanged: number;
  skipped: number;
  remaining: number;
  caught_up: boolean;
};

export type Settings = {
  company_name: string;
  legal_name: string;
  npwp: string;
  address: string;
  phone: string;
  email: string;
  books_start_date: string;
  lock_date: string | null;
  fiscal_year_start_month: number;
  is_pkp: boolean;
  channel_tax_id: string | null;
  channel_auto_post: boolean;
};

export type Member = {
  user_id: string;
  email: string;
  full_name: string;
  role: Role;
  is_active: boolean;
  must_change_password: boolean;
  /** When the last invitation or password link was e-mailed. */
  invited_at: string | null;
  created_at: string;
};

/** What a write returns to the form that made it. */
export type Result<T = unknown> = { ok: true; data: T } | { ok: false; error: string };
