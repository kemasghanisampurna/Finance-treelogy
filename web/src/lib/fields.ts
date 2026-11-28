/** Field lists for the simple record forms (see islands/RecordForm). */
import type { Field } from "@/islands/RecordForm";

import { ACCOUNT_CATEGORIES, ROLE_HINT, ROLE_LABEL } from "./constants";
import type { Role } from "./types";

export const CONTACT_FIELDS: Field[] = [
  { name: "name", label: "Nama", required: true },
  { name: "company", label: "Perusahaan" },
  { name: "is_customer", label: "Pelanggan", type: "switch" },
  { name: "is_supplier", label: "Supplier", type: "switch" },
  { name: "is_employee", label: "Karyawan", type: "switch" },
  { name: "is_other", label: "Lainnya", type: "switch" },
  { name: "email", label: "Email", type: "email" },
  { name: "phone", label: "Telepon" },
  { name: "npwp", label: "NPWP" },
  { name: "address", label: "Alamat", type: "textarea", maxLength: 500 },
  { name: "notes", label: "Catatan", type: "textarea", maxLength: 500 },
  { name: "is_active", label: "Aktif", type: "switch" },
];

export const ACCOUNT_FIELDS: Field[] = [
  { name: "code", label: "Kode akun", required: true, placeholder: "Mis. 6-60210", maxLength: 20 },
  { name: "name", label: "Nama akun", required: true },
  {
    name: "category", label: "Kategori", type: "select", required: true, wide: true,
    options: ACCOUNT_CATEGORIES.map((c) => ({ value: c.key, label: c.name })),
    hint: "Kategori menentukan posisi akun di neraca atau laba rugi.",
  },
  { name: "description", label: "Deskripsi", type: "textarea", maxLength: 300 },
  { name: "bank_name", label: "Nama bank", showIf: { field: "category", equals: "cash_bank" } },
  { name: "bank_account_no", label: "Nomor rekening", showIf: { field: "category", equals: "cash_bank" } },
  { name: "bank_account_holder", label: "Atas nama", showIf: { field: "category", equals: "cash_bank" }, wide: true },
  { name: "is_active", label: "Aktif", type: "switch" },
];

export const ASSET_FIELDS: Field[] = [
  { name: "name", label: "Nama aset", required: true, wide: true },
  { name: "acquired_date", label: "Tanggal perolehan", type: "date", required: true },
  { name: "cost", label: "Harga perolehan", type: "money", required: true },
  { name: "useful_life_months", label: "Masa manfaat (bulan)", type: "number", required: true, hint: "Mis. 48 untuk 4 tahun." },
  { name: "residual_value", label: "Nilai residu", type: "money", hint: "Nilai yang tidak disusutkan. Biasanya 0." },
  { name: "depreciation_start", label: "Mulai disusutkan", type: "month", hint: "Kosongkan untuk mulai di bulan perolehan." },
  { name: "asset_account_id", label: "Akun aset", type: "account", categories: ["fixed_asset", "other_asset"], required: true, wide: true },
  { name: "accum_account_id", label: "Akun akumulasi penyusutan", type: "account", categories: ["accumulated_depreciation"], required: true, wide: true },
  { name: "expense_account_id", label: "Akun beban penyusutan", type: "account", categories: ["expense", "cogs"], required: true, wide: true },
  { name: "notes", label: "Catatan", type: "textarea", maxLength: 300 },
];

const ROLES: Role[] = ["owner", "admin", "accountant", "viewer"];
export const ROLE_OPTIONS = ROLES.map((role) => ({ value: role, label: `${ROLE_LABEL[role]}: ${ROLE_HINT[role]}` }));

export const TAX_FIELDS: Field[] = [
  { name: "name", label: "Nama pajak", required: true, placeholder: "Mis. PPN 11%" },
  { name: "rate", label: "Tarif (%)", type: "number", required: true },
  { name: "sales_account_id", label: "Akun pajak penjualan", type: "account", categories: ["other_current_liability"], wide: true, placeholder: "Bawaan: PPN Keluaran" },
  { name: "purchase_account_id", label: "Akun pajak pembelian", type: "account", categories: ["other_current_asset"], wide: true, placeholder: "Bawaan: PPN Masukan" },
  { name: "is_active", label: "Aktif", type: "switch" },
];
