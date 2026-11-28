import type { AccountCategoryKey, AccountClass, DocStatus, DocType, Role } from "./types";

export const APP_NAME = "Treelogy Finance";

export const ACCOUNT_CATEGORIES: { key: AccountCategoryKey; name: string; class: AccountClass; normal: "debit" | "credit" }[] = [
  { key: "cash_bank", name: "Kas & Bank", class: "asset", normal: "debit" },
  { key: "accounts_receivable", name: "Akun Piutang", class: "asset", normal: "debit" },
  { key: "inventory", name: "Persediaan", class: "asset", normal: "debit" },
  { key: "other_current_asset", name: "Aktiva Lancar Lainnya", class: "asset", normal: "debit" },
  { key: "fixed_asset", name: "Aktiva Tetap", class: "asset", normal: "debit" },
  { key: "accumulated_depreciation", name: "Depresiasi & Amortisasi", class: "asset", normal: "credit" },
  { key: "other_asset", name: "Aktiva Lainnya", class: "asset", normal: "debit" },
  { key: "accounts_payable", name: "Akun Hutang", class: "liability", normal: "credit" },
  { key: "credit_card", name: "Kartu Kredit", class: "liability", normal: "credit" },
  { key: "other_current_liability", name: "Kewajiban Lancar Lainnya", class: "liability", normal: "credit" },
  { key: "long_term_liability", name: "Kewajiban Jangka Panjang", class: "liability", normal: "credit" },
  { key: "equity", name: "Ekuitas", class: "equity", normal: "credit" },
  { key: "revenue", name: "Pendapatan", class: "income", normal: "credit" },
  { key: "cogs", name: "Harga Pokok Penjualan", class: "expense", normal: "debit" },
  { key: "expense", name: "Beban", class: "expense", normal: "debit" },
  { key: "other_income", name: "Pendapatan Lainnya", class: "income", normal: "credit" },
  { key: "other_expense", name: "Beban Lainnya", class: "expense", normal: "debit" },
];

export const CATEGORY_NAME = Object.fromEntries(ACCOUNT_CATEGORIES.map((c) => [c.key, c.name])) as Record<
  AccountCategoryKey,
  string
>;

/** Categories money can be paid from or received into. */
export const CASH_CATEGORIES: AccountCategoryKey[] = ["cash_bank", "credit_card"];

export type DocMeta = {
  type: DocType;
  /** "Faktur Penjualan" */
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
    type: "sales_invoice", label: "Faktur Penjualan", listHref: "/penjualan", baseHref: "/penjualan/faktur",
    contactLabel: "Pelanggan", contactKind: "customer", lineMode: "product", hasDueDate: true,
    lineCategories: ["revenue", "other_income"],
  },
  purchase_invoice: {
    type: "purchase_invoice", label: "Faktur Pembelian", listHref: "/pembelian", baseHref: "/pembelian",
    contactLabel: "Supplier", contactKind: "supplier", lineMode: "product", hasDueDate: true,
    lineCategories: null,
  },
  expense: {
    type: "expense", label: "Biaya", listHref: "/biaya", baseHref: "/biaya",
    contactLabel: "Penerima", contactKind: "any", lineMode: "account", hasDueDate: true,
    lineCategories: ["expense", "cogs", "other_expense", "other_current_asset", "fixed_asset"],
  },
  receive_money: {
    type: "receive_money", label: "Terima Uang", listHref: "/kas-bank", baseHref: "/kas-bank/transaksi",
    contactLabel: "Diterima dari", contactKind: "any", lineMode: "account", hasDueDate: false,
    lineCategories: null,
  },
  spend_money: {
    type: "spend_money", label: "Kirim Uang", listHref: "/kas-bank", baseHref: "/kas-bank/transaksi",
    contactLabel: "Dibayarkan ke", contactKind: "any", lineMode: "account", hasDueDate: false,
    lineCategories: null,
  },
  transfer: {
    type: "transfer", label: "Transfer Uang", listHref: "/kas-bank", baseHref: "/kas-bank/transaksi",
    contactLabel: null, contactKind: "any", lineMode: "account", hasDueDate: false,
    lineCategories: null,
  },
};

export function docHref(type: DocType, id: string): string {
  return `${DOC_META[type].baseHref}/${id}`;
}

export const DOC_STATUS: Record<DocStatus, { label: string; tone: "warning" | "info" | "positive" | "muted" }> = {
  open: { label: "Belum dibayar", tone: "warning" },
  partial: { label: "Dibayar sebagian", tone: "info" },
  paid: { label: "Lunas", tone: "positive" },
  void: { label: "Dibatalkan", tone: "muted" },
};

export const ROLE_LABEL: Record<Role, string> = {
  owner: "Pemilik",
  admin: "Admin",
  accountant: "Akuntan",
  viewer: "Hanya lihat",
};

export const ROLE_HINT: Record<Role, string> = {
  owner: "Semua akses, termasuk mengelola admin",
  admin: "Pengaturan, pengguna, tutup buku, dan semua transaksi",
  accountant: "Mencatat dan mengubah transaksi",
  viewer: "Melihat data dan laporan tanpa mengubah apa pun",
};

export const JOURNAL_SOURCE: Record<string, string> = {
  manual: "Jurnal umum",
  opening: "Saldo awal",
  document: "Transaksi",
  payment: "Pembayaran",
  channel_order: "Penjualan kanal",
  settlement: "Pencairan",
  depreciation: "Penyusutan",
  inventory_adjustment: "Penyesuaian stok",
};

export const ORDER_STAGE: Record<string, string> = {
  unpaid: "Belum bayar",
  to_ship: "Siap kirim",
  shipping: "Dikirim",
  delivered: "Terkirim",
  completed: "Selesai",
  cancelled: "Batal",
  returned: "Retur",
};

export const PAGE_SIZE = 50;
