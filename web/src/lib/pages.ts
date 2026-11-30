/** Data loading shared by several pages. */
import type { APIContext } from "astro";

import { UUID_RE, batch } from "./api";
import type { Currency, PaymentMethod, Term } from "@/islands/DocumentForm";

import type { AccountOption, ContactOption, DocType, DocumentDetail, ProductOption, Tag, Tax } from "./types";

type Locals = APIContext["locals"];

export type FormOptions = {
  accounts: AccountOption[]; contacts: ContactOption[]; products: ProductOption[]; taxes: Tax[];
  terms: Term[]; paymentMethods: PaymentMethod[]; tags: Tag[]; currencies: Currency[];
};

const OPTION_CALLS = {
  accounts: { op: "accounts.options" },
  contacts: { op: "contacts.options" },
  products: { op: "products.options" },
  taxes: { op: "taxes.list" },
  terms: { op: "terms.list" },
  paymentMethods: { op: "payment_methods.list" },
  tags: { op: "tags.list" },
  currencies: { op: "currencies.list" },
} as const;

/** The pick-lists every transaction form needs. All four come from the API's memory. */
export function formOptions(locals: Locals): Promise<FormOptions> {
  return batch<FormOptions>(locals, OPTION_CALLS);
}

/** One document of the expected kind, or null when the id is malformed, unknown or of another kind. */
export async function loadDocument(
  locals: Locals,
  id: string | undefined,
  types: DocType[],
): Promise<{ doc: DocumentDetail; accounts: AccountOption[]; tags: Tag[] } | null> {
  if (!id || !UUID_RE.test(id)) return null;
  const { doc, accounts, tags } = await batch<{ doc: DocumentDetail | null; accounts: AccountOption[]; tags: Tag[] }>(locals, {
    doc: { op: "documents.get", args: { id } },
    accounts: { op: "accounts.options" },
    tags: { op: "tags.list" },
  });
  return doc && types.includes(doc.doc_type) ? { doc, accounts, tags } : null;
}

/** A document together with the form pick-lists, for edit pages. */
export async function loadDocumentForm(
  locals: Locals,
  id: string | undefined,
  types: DocType[],
): Promise<({ doc: DocumentDetail } & FormOptions) | null> {
  if (!id || !UUID_RE.test(id)) return null;
  const data = await batch<{ doc: DocumentDetail | null } & FormOptions>(locals, {
    doc: { op: "documents.get", args: { id } },
    ...OPTION_CALLS,
  });
  return data.doc && types.includes(data.doc.doc_type) ? { ...data, doc: data.doc } : null;
}
