// Generated the data part of supabase/migrations/20261130050000_fin_jurnal_coa.sql from supabase/seed/jurnal-coa.tsv
// (the two function definitions at the end of that file were added by hand). Kept to show where every row came
// from; re-running it overwrites the migration, so append the functions again if you do.
import { readFileSync, writeFileSync } from "node:fs";

const ROOT = new URL("..", import.meta.url).pathname.replace(/\/$/, "");
const CATEGORY = {
  "Cash & Bank": "cash_bank",
  "Accounts Receivable (A/R)": "accounts_receivable",
  "Inventory": "inventory",
  "Other Current Assets": "other_current_asset",
  "Fixed Assets": "fixed_asset",
  "Other Assets": "other_asset",
  "Depreciation & Amortization": "accumulated_depreciation",
  "Accounts Payable (A/P)": "accounts_payable",
  "Other Current Liabilities": "other_current_liability",
  "Long Term Liabilities": "long_term_liability",
  "Equity": "equity",
  "Income": "revenue",
  "Cost of Sales": "cogs",
  "Expenses": "expense",
  "Other Income": "other_income",
  "Other Expense": "other_expense",
};
const q = (s) => `'${String(s).replace(/'/g, "''")}'`;
const rows = readFileSync(`${ROOT}/supabase/seed/jurnal-coa.tsv`, "utf8").trim().split("\n").slice(1).map((l) => l.split("\t"));
for (const [code, , cat] of rows) if (!CATEGORY[cat]) throw new Error(`unknown category ${cat} for ${code}`);
const codes = new Set(rows.map((r) => r[0]));

// Jurnal's account mapping (Settings → Account Mapping), section by section, plus the
// accounts Treelogy's omnichannel integration posts payouts to.
const LINKS = [
  ["sales", "Sales revenue", "Sales: default income account for products and channels", "41.01.01", 30],
  ["sales_discount", "Sales discount", "Sales: discounts given on invoices", "41.02.01", 31],
  ["sales_return", "Sales return", "Sales: goods returned by customers", "41.02.02", 32],
  ["sales_shipping", "Sales shipping", "Sales: shipping paid by the buyer", "71.02.04", 40],
  ["unearned_revenue", "Unearned revenue", "Sales: payments received before delivery", "22.02.02", 41],
  ["unbilled_sales", "Unbilled sales", "Sales: delivered but not yet invoiced", "41.01.02", 42],
  ["unbilled_receivable", "Unbilled receivable", "Sales: receivable for unbilled sales", "12.01.08", 43],
  ["vat_out", "Sales tax payable", "Sales: output VAT", "22.01.01", 80],
  ["cogs", "Purchase (COGS)", "Purchase: cost of goods sold", "51.01.01", 50],
  ["purchase_shipping", "Purchase shipping", "Purchase: shipping on purchases", "51.03.01", 51],
  ["prepayment", "Prepayment", "Purchase: down payments to vendors", "14.01.01", 52],
  ["unbilled_payable", "Unbilled payable", "Purchase: received but not yet billed", "21.01.03", 53],
  ["vat_in", "Purchase tax receivable", "Purchase: input VAT", "14.02.01", 90],
  ["ar", "Account receivable", "AR/AP: unpaid sales invoices", "12.01.00", 10],
  ["ap", "Account payable", "AR/AP: purchase invoices and expenses paid later", "21.01.00", 20],
  ["inventory", "Inventory", "Inventory: default inventory account for products", "13.06.01", 60],
  ["inventory_adjustment", "Inventory general", "Inventory: offset account for stock adjustments", "81.02.04", 70],
  ["inventory_waste", "Inventory waste", "Inventory: goods written off", "62.07.07", 71],
  ["inventory_production", "Inventory production", "Inventory: cost of production", "51.01.02", 72],
  ["opening_equity", "Opening balance equity", "Others: offset for opening balances", "31.02.05", 100],
  ["fixed_asset", "Fixed asset", "Others: default fixed asset account", "15.04.01", 101],
  ["retained_earnings", "Retained earnings", "Others: profits of prior years", "31.02.01", 110],
  ["bank_revaluation", "Bank revaluation", "Multi-currency: revaluation of foreign-currency banks", "8-80003", 160],
  ["fx_realised", "Realised gain/loss", "Multi-currency: realised exchange difference", "81.01.04", 161],
  ["fx_unrealised", "Unrealised gain/loss", "Multi-currency: unrealised exchange difference", "81.01.03", 162],
  ["marketplace_fee", "Marketplace fees", "Payouts: default deduction account for marketplaces", "51.03.03", 120],
  ["gateway_fee", "Payment gateway fees", "Payouts: deductions on website payouts (Xendit)", "51.03.02", 130],
  ["bank_fee", "Bank charges", "Payouts: bank admin and transfer fees", "62.07.01", 140],
  ["depreciation_expense", "Depreciation expense", "Fixed assets: default depreciation expense", "64.01.05", 150],
];
for (const l of LINKS) if (!codes.has(l[3])) throw new Error(`link ${l[0]} → ${l[3]} not in COA`);

// Treelogy's omnichannel → Jurnal integration (omnichannel src/mekari/sources.js): marketplace and
// website orders are paid straight into the channel's pooling account; the others stay receivable.
const CHANNELS = [
  ["shopee", "11.00.11", "51.03.03", "Shopee"],
  ["tokopedia", "11.00.12", "51.03.04", "Tokopedia"],
  ["tiktok_shop", "11.00.12", "51.03.04", "Tokopedia"],
  ["shopify", "11.00.13", "51.03.02", "Website"],
  ["manual:CS", "15.00.01", "62.07.01", "Consignment"],
  ["manual:WS", "15.00.01", "62.07.01", "Wholesale"],
  ["manual:LB", "15.00.02", "62.07.01", "La Brisa"],
  ["manual:DP", "15.00.02", "62.07.01", "Whatsapp"],
  ["manual:DW", "15.00.02", "62.07.01", "Walk in"],
  ["manual:RS", "15.00.02", "62.07.01", "Kirim ulang"],
  ["manual", "15.00.02", "62.07.01", null],
];
const TAGS = ["capsule shell", "Consignment", "Factory", "Farm", "Farm 1", "Farm 2", "Kirim ulang", "La Brisa", "Leaves",
  "Livestock", "Mailer Box", "Meta Ads", "Office", "purchasing", "Sales", "Seeds", "Shopee", "Tokopedia", "WA Order",
  "Walk in", "Website", "Whatsapp", "Wholesale"];

const sql = `-- =============================================================================
-- Treelogy Finance · 18 · Chart of accounts, account mapping and tags from Mekari Jurnal
-- -----------------------------------------------------------------------------
-- Treelogy keeps its books in Mekari Jurnal today. So that Finance can take over
-- without anyone relearning an account, this brings over, as of 30 Nov 2026:
--
--   * the chart of accounts: all ${rows.length} active accounts, same codes, names and
--     categories (supabase/seed/jurnal-coa.tsv, read from my.jurnal.id);
--   * Jurnal's account mapping (Settings → Account Mapping) as the account roles
--     automatic postings use, with the roles Finance does not post yet recorded too;
--   * the omnichannel → Jurnal integration (omnichannel src/mekari/sources.js):
--     Shopee, Tokopedia/TikTok Shop and Website orders are paid into the channel's
--     pooling account (11.00.11/12/13, Cash & bank); consignment and wholesale stay in
--     15.00.01, La Brisa, WhatsApp, walk-in and resends in 15.00.02; payout deductions
--     go to Shopee Fee, Tokopedia Fee and Xendit Fee;
--   * Jurnal's 23 tags, each sales channel carrying the tag Jurnal gives its orders.
--
-- Products sell into the mapped revenue account and, as in Jurnal, carry no account
-- of their own. The previous Finance chart is archived, not deleted; channel sales
-- are booked again into the new accounts by the next sync.
-- =============================================================================

-- Accounts -------------------------------------------------------------------
insert into public.fin_accounts (code, name, category, description, is_active)
values
${rows.map(([code, name, cat, desc]) => `  (${q(code)}, ${q(name)}, ${q(CATEGORY[cat])}, ${q(desc ?? "")}, true)`).join(",\n")}
on conflict (code) do update
   set name = excluded.name, category = excluded.category, description = excluded.description,
       is_active = true, updated_at = now();

-- Account mapping --------------------------------------------------------------
insert into public.fin_account_links (key, label, hint, account_id, sort)
select v.key, v.label, v.hint, a.id, v.sort
  from (values
${LINKS.map((l) => `    (${q(l[0])}, ${q(l[1])}, ${q(l[2])}, ${q(l[3])}, ${l[4]})`).join(",\n")}
  ) as v (key, label, hint, code, sort)
  join public.fin_accounts a on a.code = v.code
on conflict (key) do update
   set label = excluded.label, hint = excluded.hint, account_id = excluded.account_id, sort = excluded.sort;

-- Taxes post VAT where Jurnal does.
update public.fin_taxes
   set sales_account_id = (select id from public.fin_accounts where code = '22.01.01'),
       purchase_account_id = (select id from public.fin_accounts where code = '14.02.01');

-- Tags --------------------------------------------------------------------------
insert into public.fin_tags (name)
select v.name from (values ${TAGS.map((t) => `(${q(t)})`).join(", ")}) as v (name)
 where not exists (select 1 from public.fin_tags t where lower(t.name) = lower(v.name));

-- A channel's orders carry its tag, as Jurnal tags each channel's invoices.
alter table public.fin_channels add column tag_id uuid references public.fin_tags (id) on delete set null;

-- Sales channels ------------------------------------------------------------------
update public.fin_channels c
   set receivable_account_id = r.id,
       revenue_account_id = (select id from public.fin_accounts where code = '41.01.01'),
       fee_account_id = f.id,
       cogs_account_id = null,
       tag_id = (select t.id from public.fin_tags t where lower(t.name) = lower(v.tag))
  from (values
${CHANNELS.map((c) => `    (${q(c[0])}, ${q(c[1])}, ${q(c[2])}, ${c[3] ? q(c[3]) : "null"})`).join(",\n")}
  ) as v (channel, receivable, fee, tag)
  join public.fin_accounts r on r.code = v.receivable
  join public.fin_accounts f on f.code = v.fee
 where c.channel = v.channel;

-- Products: no account of their own, as in Jurnal (the mapping above decides).
update public.fin_products set sales_account_id = null, cogs_account_id = null, inventory_account_id = null;

-- Accounts automatic postings rely on are system accounts; the old chart is archived.
update public.fin_accounts a
   set is_system = exists (select 1 from public.fin_account_links k where k.account_id = a.id)
                or exists (select 1 from public.fin_channels c
                            where a.id in (c.receivable_account_id, c.revenue_account_id, c.fee_account_id))
                or exists (select 1 from public.fin_taxes t where a.id in (t.sales_account_id, t.purchase_account_id)),
       is_active = a.code in (${[...codes].map(q).join(", ")}),
       updated_at = now();

-- Every channel order is booked again into the new accounts by the next sync run.
delete from public.fin_state where key = 'channel_sync';
`;
writeFileSync(`${ROOT}/supabase/migrations/20261130050000_fin_jurnal_coa.sql`, sql);
console.log(`accounts=${rows.length} links=${LINKS.length} channels=${CHANNELS.length} tags=${TAGS.length} bytes=${sql.length}`);
