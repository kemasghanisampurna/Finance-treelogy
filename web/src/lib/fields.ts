/** Field lists for the simple record forms (see islands/RecordForm). */
import type { Field } from "@/islands/RecordForm";

import { ACCOUNT_CATEGORIES, ROLE_HINT, ROLE_LABEL } from "./constants";
import type { Role } from "./types";

export const CONTACT_FIELDS: Field[] = [
  { name: "name", label: "Name", required: true },
  { name: "company", label: "Company" },
  { name: "is_customer", label: "Customer", type: "switch" },
  { name: "is_supplier", label: "Vendor", type: "switch" },
  { name: "is_employee", label: "Employee", type: "switch" },
  { name: "is_other", label: "Other", type: "switch" },
  { name: "email", label: "Email", type: "email" },
  { name: "phone", label: "Phone" },
  { name: "npwp", label: "Tax ID (NPWP)" },
  { name: "address", label: "Address", type: "textarea", maxLength: 500 },
  { name: "notes", label: "Notes", type: "textarea", maxLength: 500 },
  { name: "is_active", label: "Active", type: "switch" },
];

/** The account form, with the currency a cash/bank account holds (as in Jurnal). */
export function accountFields(currencies: { code: string; name: string; is_active?: boolean }[]): Field[] {
  const currency: Field = {
    name: "currency", label: "Currency", type: "select", showIf: { field: "category", equals: "cash_bank" },
    options: currencies.filter((c) => c.is_active !== false).map((c) => ({ value: c.code, label: `${c.code} · ${c.name}` })),
    hint: "Fixed once the account has transactions.",
  };
  const at = ACCOUNT_FIELDS.findIndex((f) => f.name === "description");
  return [...ACCOUNT_FIELDS.slice(0, at), currency, ...ACCOUNT_FIELDS.slice(at)];
}

export const ACCOUNT_FIELDS: Field[] = [
  { name: "code", label: "Account code", required: true, placeholder: "E.g. 6-60210", maxLength: 20 },
  { name: "name", label: "Account name", required: true },
  {
    name: "category", label: "Category", type: "select", required: true, wide: true,
    options: ACCOUNT_CATEGORIES.map((c) => ({ value: c.key, label: c.name })),
    hint: "The category decides where the account sits in the balance sheet or profit & loss.",
  },
  { name: "description", label: "Description", type: "textarea", maxLength: 300 },
  { name: "bank_name", label: "Bank name", showIf: { field: "category", equals: "cash_bank" } },
  { name: "bank_account_no", label: "Account number", showIf: { field: "category", equals: "cash_bank" } },
  { name: "bank_account_holder", label: "Account holder", showIf: { field: "category", equals: "cash_bank" }, wide: true },
  { name: "is_active", label: "Active", type: "switch" },
];

export const ASSET_FIELDS: Field[] = [
  { name: "name", label: "Asset name", required: true, wide: true },
  { name: "acquired_date", label: "Acquisition date", type: "date", required: true },
  { name: "cost", label: "Acquisition cost", type: "money", required: true },
  { name: "useful_life_months", label: "Useful life (months)", type: "number", required: true, hint: "E.g. 48 for 4 years." },
  { name: "residual_value", label: "Residual value", type: "money", hint: "The value that is not depreciated. Usually 0." },
  { name: "depreciation_start", label: "Depreciation starts", type: "month", hint: "Leave empty to start in the month of acquisition." },
  { name: "asset_account_id", label: "Asset account", type: "account", categories: ["fixed_asset", "other_asset"], required: true, wide: true },
  { name: "accum_account_id", label: "Accumulated depreciation account", type: "account", categories: ["accumulated_depreciation"], required: true, wide: true },
  { name: "expense_account_id", label: "Depreciation expense account", type: "account", categories: ["expense", "cogs"], required: true, wide: true },
  { name: "notes", label: "Notes", type: "textarea", maxLength: 300 },
];

const ROLES: Role[] = ["owner", "admin", "accountant", "viewer"];
export const ROLE_OPTIONS = ROLES.map((role) => ({ value: role, label: `${ROLE_LABEL[role]}: ${ROLE_HINT[role]}` }));

export const TAX_FIELDS: Field[] = [
  { name: "name", label: "Tax name", required: true, placeholder: "E.g. VAT 11%" },
  { name: "rate", label: "Rate (%)", type: "number", required: true },
  { name: "sales_account_id", label: "Sales tax account", type: "account", categories: ["other_current_liability"], wide: true, placeholder: "Default: Output VAT" },
  { name: "purchase_account_id", label: "Purchase tax account", type: "account", categories: ["other_current_asset"], wide: true, placeholder: "Default: Input VAT" },
  { name: "is_active", label: "Active", type: "switch" },
];
