-- =============================================================================
-- Treelogy Finance · 01 · Core schema
-- -----------------------------------------------------------------------------
-- Lives beside the omnichannel tables (public.orders, public.order_lines, ...)
-- in the same database. Every object is prefixed fin_ and nothing here alters
-- an omnichannel object: finance only READS orders.
--
-- Access model
--   * Tables: RLS on, SELECT for finance members only, no direct writes.
--   * Writes: only through SECURITY DEFINER functions (fin_*) that check the
--     caller's role, the period lock and the double-entry invariants.
--   * Internal helpers are named fin__* and are not callable from the API.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Members and roles
-- ---------------------------------------------------------------------------
create table public.fin_members (
  user_id              uuid primary key references auth.users (id) on delete cascade,
  email                text not null,
  full_name            text not null default '',
  role                 text not null check (role in ('owner', 'admin', 'accountant', 'viewer')),
  is_active            boolean not null default true,
  must_change_password boolean not null default false,
  created_at           timestamptz not null default now(),
  created_by           uuid,
  updated_at           timestamptz not null default now()
);
comment on table public.fin_members is
  'Finance app users. owner/admin manage settings and users, accountant records transactions, viewer is read-only.';

-- Role of the calling user, null when the caller is not an active member.
create function public.fin_role() returns text
language sql stable security definer set search_path = '' as $$
  select m.role from public.fin_members m
  where m.user_id = (select auth.uid()) and m.is_active
$$;

create function public.fin_is_member() returns boolean
language sql stable security definer set search_path = '' as $$
  select public.fin_role() is not null
$$;

-- True for trusted server-side callers: a direct database session (migrations,
-- pg_cron) or the service role. API users always arrive as "authenticator".
create function public.fin__is_system() returns boolean
language sql stable set search_path = '' as $$
  select session_user in ('postgres', 'supabase_admin')
      or coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', '') = 'service_role'
$$;

create function public.fin__require(variadic p_roles text[]) returns void
language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text;
begin
  if public.fin__is_system() then
    return;
  end if;
  v_role := public.fin_role();
  if v_role is null then
    raise exception 'Akses ditolak: akun Anda tidak terdaftar atau sudah dinonaktifkan.' using errcode = '42501';
  end if;
  if not (v_role = any (p_roles)) then
    raise exception 'Akses ditolak: peran "%" tidak diizinkan melakukan tindakan ini.', v_role using errcode = '42501';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Company settings (single row)
-- ---------------------------------------------------------------------------
create table public.fin_settings (
  id                      boolean primary key default true check (id),
  company_name            text not null default 'Treelogy',
  legal_name              text not null default '',
  npwp                    text not null default '',
  address                 text not null default '',
  phone                   text not null default '',
  email                   text not null default '',
  -- First day the books are kept here. Channel orders before it are ignored.
  books_start_date        date not null,
  -- Everything dated on or before this day is closed (tutup buku).
  lock_date               date,
  fiscal_year_start_month integer not null default 1 check (fiscal_year_start_month between 1 and 12),
  -- PKP: sales carry PPN Keluaran. Marketplace prices are tax-inclusive.
  is_pkp                  boolean not null default false,
  channel_tax_id          uuid,
  channel_auto_post       boolean not null default true,
  updated_at              timestamptz not null default now(),
  updated_by              uuid
);

-- ---------------------------------------------------------------------------
-- Chart of accounts
-- ---------------------------------------------------------------------------
create table public.fin_account_categories (
  key            text primary key,
  name           text not null,
  class          text not null check (class in ('asset', 'liability', 'equity', 'income', 'expense')),
  normal_balance text not null check (normal_balance in ('debit', 'credit')),
  -- Where a movement against this category lands on the cash-flow statement.
  cash_flow      text not null check (cash_flow in ('cash', 'operating', 'investing', 'financing')),
  sort           integer not null
);

insert into public.fin_account_categories (key, name, class, normal_balance, cash_flow, sort) values
  ('cash_bank',                'Kas & Bank',                 'asset',     'debit',  'cash',      10),
  ('accounts_receivable',      'Akun Piutang',               'asset',     'debit',  'operating', 20),
  ('inventory',                'Persediaan',                 'asset',     'debit',  'operating', 30),
  ('other_current_asset',      'Aktiva Lancar Lainnya',      'asset',     'debit',  'operating', 40),
  ('fixed_asset',              'Aktiva Tetap',               'asset',     'debit',  'investing', 50),
  ('accumulated_depreciation', 'Depresiasi & Amortisasi',    'asset',     'credit', 'investing', 60),
  ('other_asset',              'Aktiva Lainnya',             'asset',     'debit',  'investing', 70),
  ('accounts_payable',         'Akun Hutang',                'liability', 'credit', 'operating', 80),
  ('credit_card',              'Kartu Kredit',               'liability', 'credit', 'operating', 90),
  ('other_current_liability',  'Kewajiban Lancar Lainnya',   'liability', 'credit', 'operating', 100),
  ('long_term_liability',      'Kewajiban Jangka Panjang',   'liability', 'credit', 'financing', 110),
  ('equity',                   'Ekuitas',                    'equity',    'credit', 'financing', 120),
  ('revenue',                  'Pendapatan',                 'income',    'credit', 'operating', 130),
  ('cogs',                     'Harga Pokok Penjualan',      'expense',   'debit',  'operating', 140),
  ('expense',                  'Beban',                      'expense',   'debit',  'operating', 150),
  ('other_income',             'Pendapatan Lainnya',         'income',    'credit', 'operating', 160),
  ('other_expense',            'Beban Lainnya',              'expense',   'debit',  'operating', 170);

create table public.fin_accounts (
  id                  uuid primary key default gen_random_uuid(),
  code                text not null unique check (code ~ '^[0-9A-Za-z][0-9A-Za-z.\-]{0,19}$'),
  name                text not null check (length(btrim(name)) > 0),
  category            text not null references public.fin_account_categories (key),
  description         text not null default '',
  is_active           boolean not null default true,
  -- System accounts are wired into automatic postings and cannot be deleted.
  is_system           boolean not null default false,
  bank_name           text not null default '',
  bank_account_no     text not null default '',
  bank_account_holder text not null default '',
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);
create index fin_accounts_category_idx on public.fin_accounts (category, code);

-- Named roles an account plays in automatic postings ("Pemetaan Akun").
create table public.fin_account_links (
  key        text primary key,
  label      text not null,
  hint       text not null default '',
  account_id uuid not null references public.fin_accounts (id),
  sort       integer not null default 0
);

create table public.fin_taxes (
  id                  uuid primary key default gen_random_uuid(),
  name                text not null unique,
  rate                numeric(7, 4) not null check (rate >= 0 and rate <= 100),
  sales_account_id    uuid not null references public.fin_accounts (id),
  purchase_account_id uuid not null references public.fin_accounts (id),
  is_active           boolean not null default true,
  created_at          timestamptz not null default now()
);

alter table public.fin_settings
  add constraint fin_settings_channel_tax_fk foreign key (channel_tax_id) references public.fin_taxes (id);

-- ---------------------------------------------------------------------------
-- Contacts and products
-- ---------------------------------------------------------------------------
create table public.fin_contacts (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (length(btrim(name)) > 0),
  company     text not null default '',
  is_customer boolean not null default false,
  is_supplier boolean not null default false,
  is_employee boolean not null default false,
  is_other    boolean not null default false,
  email       text not null default '',
  phone       text not null default '',
  address     text not null default '',
  npwp        text not null default '',
  notes       text not null default '',
  -- Set on the system contact that stands for a sales channel (marketplace).
  channel     text unique,
  is_active   boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index fin_contacts_name_idx on public.fin_contacts (lower(name));

create table public.fin_products (
  id                   uuid primary key default gen_random_uuid(),
  -- Same value as public.order_lines.sku, so channel sales find their product.
  sku                  text not null unique check (length(btrim(sku)) > 0),
  name                 text not null check (length(btrim(name)) > 0),
  kind                 text not null default 'goods' check (kind in ('goods', 'service', 'bundle')),
  unit                 text not null default 'pcs',
  sell_price           numeric(18, 2) not null default 0 check (sell_price >= 0),
  buy_price            numeric(18, 2) not null default 0 check (buy_price >= 0),
  -- Standard cost per unit (HPP). Drives COGS and inventory value.
  unit_cost            numeric(18, 2) not null default 0 check (unit_cost >= 0),
  track_inventory      boolean not null default true,
  sales_account_id     uuid references public.fin_accounts (id),
  cogs_account_id      uuid references public.fin_accounts (id),
  inventory_account_id uuid references public.fin_accounts (id),
  is_active            boolean not null default true,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now()
);

create table public.fin_product_components (
  bundle_id    uuid not null references public.fin_products (id) on delete cascade,
  component_id uuid not null references public.fin_products (id),
  qty          numeric(14, 4) not null check (qty > 0),
  primary key (bundle_id, component_id),
  check (bundle_id <> component_id)
);

-- ---------------------------------------------------------------------------
-- Document numbering
-- ---------------------------------------------------------------------------
create table public.fin_sequences (
  key     text primary key,
  prefix  text not null,
  pad     integer not null default 5 check (pad between 1 and 12),
  next_no bigint not null default 1 check (next_no > 0)
);

create function public.fin__next_no(p_key text) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_prefix text;
  v_pad integer;
  v_no bigint;
begin
  update public.fin_sequences
     set next_no = next_no + 1
   where key = p_key
  returning prefix, pad, next_no - 1 into v_prefix, v_pad, v_no;
  if not found then
    raise exception 'Penomoran "%" belum disiapkan.', p_key;
  end if;
  return v_prefix || lpad(v_no::text, v_pad, '0');
end;
$$;

-- ---------------------------------------------------------------------------
-- General ledger
-- ---------------------------------------------------------------------------
create table public.fin_journal_entries (
  id          uuid primary key default gen_random_uuid(),
  entry_no    text not null unique,
  date        date not null,
  memo        text not null default '',
  -- What produced the entry: manual | opening | document | payment |
  -- channel_order | settlement | depreciation
  source      text not null,
  source_id   uuid,
  -- Natural key for entries that have no fin_ document (e.g. "shopee:2611...").
  source_ref  text,
  status      text not null default 'posted' check (status in ('posted', 'void')),
  total       numeric(18, 2) not null default 0,
  created_by  uuid,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  voided_at   timestamptz,
  voided_by   uuid,
  void_reason text not null default ''
);
create index fin_journal_entries_date_idx on public.fin_journal_entries (date desc, entry_no desc);
create index fin_journal_entries_source_idx on public.fin_journal_entries (source, source_id);
create unique index fin_journal_entries_source_ref_idx
  on public.fin_journal_entries (source, source_ref) where source_ref is not null;

create table public.fin_journal_lines (
  id          bigint generated always as identity primary key,
  entry_id    uuid not null references public.fin_journal_entries (id) on delete cascade,
  line_no     integer not null,
  -- Copied from the entry so balance queries never need the join.
  date        date not null,
  is_void     boolean not null default false,
  account_id  uuid not null references public.fin_accounts (id),
  debit       numeric(18, 2) not null default 0 check (debit >= 0),
  credit      numeric(18, 2) not null default 0 check (credit >= 0),
  description text not null default '',
  contact_id  uuid references public.fin_contacts (id),
  channel     text,
  -- Bank reconciliation the line was cleared in, if any.
  reconciliation_id uuid,
  unique (entry_id, line_no),
  check (not (debit > 0 and credit > 0)),
  check (debit > 0 or credit > 0)
);
create index fin_journal_lines_account_date_idx on public.fin_journal_lines (account_id, date) where not is_void;
create index fin_journal_lines_date_idx on public.fin_journal_lines (date) where not is_void;
create index fin_journal_lines_contact_idx on public.fin_journal_lines (contact_id) where contact_id is not null;

-- Double entry is enforced by the database itself, whatever wrote the lines:
-- at commit, every touched entry must have equal debits and credits.
create function public.fin__assert_balanced() returns trigger
language plpgsql set search_path = '' as $$
declare
  v_entry uuid := coalesce(new.entry_id, old.entry_id);
  v_debit numeric;
  v_credit numeric;
begin
  select coalesce(sum(debit), 0), coalesce(sum(credit), 0)
    into v_debit, v_credit
    from public.fin_journal_lines
   where entry_id = v_entry;
  if v_debit <> v_credit then
    raise exception 'Jurnal tidak seimbang: debit % ≠ kredit %.', v_debit, v_credit
      using errcode = '23514';
  end if;
  return null;
end;
$$;

create constraint trigger fin_journal_lines_balanced
  after insert or update or delete on public.fin_journal_lines
  deferrable initially deferred
  for each row execute function public.fin__assert_balanced();

-- ---------------------------------------------------------------------------
-- Documents: one shape for invoices, bills, expenses and cash transactions
-- ---------------------------------------------------------------------------
create table public.fin_documents (
  id                 uuid primary key default gen_random_uuid(),
  doc_type           text not null check (doc_type in
                       ('sales_invoice', 'purchase_invoice', 'expense', 'receive_money', 'spend_money', 'transfer')),
  doc_no             text not null,
  date               date not null,
  due_date           date,
  contact_id         uuid references public.fin_contacts (id),
  -- sales_invoice: -            purchase_invoice: -
  -- expense: paid from (null = pay later)
  -- receive_money: deposit to   spend_money: paid from   transfer: from
  cash_account_id    uuid references public.fin_accounts (id),
  to_account_id      uuid references public.fin_accounts (id),
  -- Receivable / payable account the open balance sits in.
  control_account_id uuid references public.fin_accounts (id),
  status             text not null default 'open' check (status in ('open', 'partial', 'paid', 'void')),
  price_includes_tax boolean not null default false,
  subtotal           numeric(18, 2) not null default 0,
  tax_total          numeric(18, 2) not null default 0,
  total              numeric(18, 2) not null default 0,
  amount_paid        numeric(18, 2) not null default 0,
  balance_due        numeric(18, 2) generated always as (total - amount_paid) stored,
  reference          text not null default '',
  memo               text not null default '',
  journal_entry_id   uuid references public.fin_journal_entries (id),
  created_by         uuid,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  voided_at          timestamptz,
  void_reason        text not null default '',
  unique (doc_type, doc_no),
  check (amount_paid >= 0 and amount_paid <= total)
);
create index fin_documents_type_date_idx on public.fin_documents (doc_type, date desc, doc_no desc);
create index fin_documents_contact_idx on public.fin_documents (contact_id);
create index fin_documents_open_idx on public.fin_documents (doc_type, due_date) where status in ('open', 'partial');

create table public.fin_document_lines (
  id           bigint generated always as identity primary key,
  document_id  uuid not null references public.fin_documents (id) on delete cascade,
  line_no      integer not null,
  product_id   uuid references public.fin_products (id),
  account_id   uuid not null references public.fin_accounts (id),
  description  text not null default '',
  qty          numeric(14, 4) not null default 1 check (qty > 0),
  unit_price   numeric(18, 2) not null default 0 check (unit_price >= 0),
  discount_pct numeric(6, 3) not null default 0 check (discount_pct >= 0 and discount_pct <= 100),
  tax_id       uuid references public.fin_taxes (id),
  -- Net of discount and tax.
  amount       numeric(18, 2) not null default 0,
  tax_amount   numeric(18, 2) not null default 0,
  unique (document_id, line_no)
);

create table public.fin_payments (
  id               uuid primary key default gen_random_uuid(),
  pay_no           text not null unique,
  direction        text not null check (direction in ('in', 'out')),
  date             date not null,
  contact_id       uuid references public.fin_contacts (id),
  cash_account_id  uuid not null references public.fin_accounts (id),
  amount           numeric(18, 2) not null check (amount > 0),
  reference        text not null default '',
  memo             text not null default '',
  status           text not null default 'posted' check (status in ('posted', 'void')),
  journal_entry_id uuid references public.fin_journal_entries (id),
  created_by       uuid,
  created_at       timestamptz not null default now(),
  voided_at        timestamptz,
  void_reason      text not null default ''
);
create index fin_payments_date_idx on public.fin_payments (date desc);

create table public.fin_payment_allocations (
  payment_id  uuid not null references public.fin_payments (id) on delete cascade,
  document_id uuid not null references public.fin_documents (id),
  amount      numeric(18, 2) not null check (amount > 0),
  primary key (payment_id, document_id)
);
create index fin_payment_allocations_document_idx on public.fin_payment_allocations (document_id);

-- ---------------------------------------------------------------------------
-- Inventory movements (quantity and value at standard cost)
-- ---------------------------------------------------------------------------
create table public.fin_inventory_moves (
  id         bigint generated always as identity primary key,
  date       date not null,
  product_id uuid not null references public.fin_products (id),
  qty        numeric(14, 4) not null check (qty <> 0),
  unit_cost  numeric(18, 2) not null default 0,
  value      numeric(18, 2) not null default 0,
  -- document | channel_order | adjustment
  source     text not null,
  entry_id   uuid references public.fin_journal_entries (id) on delete cascade,
  note       text not null default ''
);
create index fin_inventory_moves_product_idx on public.fin_inventory_moves (product_id, date);
create index fin_inventory_moves_entry_idx on public.fin_inventory_moves (entry_id);

-- ---------------------------------------------------------------------------
-- Sales channels: how omnichannel orders become journal entries
-- ---------------------------------------------------------------------------
create table public.fin_channels (
  -- orders.channel for marketplaces and the web shop ("shopee"), and
  -- "manual:<SOURCE>" for typed-in sales ("manual:CS" = consignment).
  channel               text primary key,
  name                  text not null,
  order_channel         text not null,
  manual_source         text,
  -- Money the channel (or its payment gateway, or the buyer) still owes us.
  receivable_account_id uuid not null references public.fin_accounts (id),
  revenue_account_id    uuid not null references public.fin_accounts (id),
  -- Default account for what the channel keeps when it pays out.
  fee_account_id        uuid not null references public.fin_accounts (id),
  -- When set, the cost of goods goes here instead of the product's HPP account
  -- (resends: goods leave stock but earn nothing).
  cogs_account_id       uuid references public.fin_accounts (id),
  contact_id            uuid references public.fin_contacts (id),
  earns_revenue         boolean not null default true,
  term_days             integer not null default 14 check (term_days >= 0),
  auto_post             boolean not null default true,
  sort                  integer not null default 0,
  unique (order_channel, manual_source)
);

create table public.fin_settlements (
  id               uuid primary key default gen_random_uuid(),
  settle_no        text not null unique,
  channel          text not null references public.fin_channels (channel),
  date             date not null,
  cash_account_id  uuid not null references public.fin_accounts (id),
  -- gross = what leaves the channel receivable; net = what reached the bank.
  gross_amount     numeric(18, 2) not null check (gross_amount > 0),
  fee_total        numeric(18, 2) not null default 0 check (fee_total >= 0),
  net_amount       numeric(18, 2) generated always as (gross_amount - fee_total) stored,
  period_from      date,
  period_to        date,
  reference        text not null default '',
  memo             text not null default '',
  status           text not null default 'posted' check (status in ('posted', 'void')),
  journal_entry_id uuid references public.fin_journal_entries (id),
  created_by       uuid,
  created_at       timestamptz not null default now(),
  voided_at        timestamptz,
  void_reason      text not null default '',
  check (fee_total <= gross_amount)
);
create index fin_settlements_channel_date_idx on public.fin_settlements (channel, date desc);

create table public.fin_settlement_fees (
  id            bigint generated always as identity primary key,
  settlement_id uuid not null references public.fin_settlements (id) on delete cascade,
  account_id    uuid not null references public.fin_accounts (id),
  description   text not null default '',
  amount        numeric(18, 2) not null check (amount > 0)
);
create index fin_settlement_fees_settlement_idx on public.fin_settlement_fees (settlement_id);

-- One row per omnichannel order the ledger has booked. Deliberately NOT a
-- foreign key to public.orders: finance must never be able to block or
-- cascade into the omnichannel tables. A vanished order is reversed by the sync.
create table public.fin_order_postings (
  channel       text not null,
  order_id      text not null,
  channel_key   text not null references public.fin_channels (channel),
  -- posted: the sale is in the ledger. reversed: it was, the order fell through.
  state         text not null check (state in ('posted', 'reversed')),
  entry_id      uuid references public.fin_journal_entries (id) on delete set null,
  -- Bumped every time the order is booked again (source_ref stays unique).
  revision      integer not null default 1,
  posted_date   date not null,
  order_date    date not null,
  contact_id    uuid references public.fin_contacts (id),
  -- gross = goods + shipping = what the receivable was debited with.
  gross         numeric(18, 2) not null default 0,
  shipping      numeric(18, 2) not null default 0,
  tax           numeric(18, 2) not null default 0,
  cogs          numeric(18, 2) not null default 0,
  -- Lines whose SKU has no product or no unit cost yet (COGS incomplete).
  uncosted_lines integer not null default 0,
  -- Fingerprint of everything the entry was built from; a change reposts it.
  fingerprint   text not null,
  settlement_id uuid references public.fin_settlements (id) on delete set null,
  updated_at    timestamptz not null default now(),
  primary key (channel, order_id)
);
create index fin_order_postings_date_idx on public.fin_order_postings (posted_date);
create index fin_order_postings_open_idx on public.fin_order_postings (channel_key, posted_date)
  where state = 'posted' and settlement_id is null;
create index fin_order_postings_settlement_idx on public.fin_order_postings (settlement_id) where settlement_id is not null;

-- Small key/value store for the sync watermark and similar state.
create table public.fin_state (
  key        text primary key,
  value      jsonb not null,
  updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Fixed assets
-- ---------------------------------------------------------------------------
create table public.fin_fixed_assets (
  id                  uuid primary key default gen_random_uuid(),
  asset_no            text not null unique,
  name                text not null check (length(btrim(name)) > 0),
  asset_account_id    uuid not null references public.fin_accounts (id),
  accum_account_id    uuid not null references public.fin_accounts (id),
  expense_account_id  uuid not null references public.fin_accounts (id),
  acquired_date       date not null,
  cost                numeric(18, 2) not null check (cost > 0),
  residual_value      numeric(18, 2) not null default 0 check (residual_value >= 0),
  useful_life_months  integer not null check (useful_life_months > 0),
  -- First month that carries depreciation (always a first-of-month date).
  depreciation_start  date not null,
  status              text not null default 'active' check (status in ('active', 'disposed')),
  disposed_date       date,
  notes               text not null default '',
  created_by          uuid,
  created_at          timestamptz not null default now(),
  check (residual_value < cost)
);

create table public.fin_depreciations (
  asset_id uuid not null references public.fin_fixed_assets (id) on delete cascade,
  period   date not null,
  amount   numeric(18, 2) not null check (amount > 0),
  entry_id uuid references public.fin_journal_entries (id) on delete cascade,
  primary key (asset_id, period)
);

-- ---------------------------------------------------------------------------
-- Bank reconciliation
-- ---------------------------------------------------------------------------
create table public.fin_reconciliations (
  id                uuid primary key default gen_random_uuid(),
  account_id        uuid not null references public.fin_accounts (id),
  statement_date    date not null,
  statement_balance numeric(18, 2) not null,
  note              text not null default '',
  created_by        uuid,
  created_at        timestamptz not null default now(),
  unique (account_id, statement_date)
);
alter table public.fin_journal_lines
  add constraint fin_journal_lines_reconciliation_fk
  foreign key (reconciliation_id) references public.fin_reconciliations (id) on delete set null;
create index fin_journal_lines_reconciliation_idx on public.fin_journal_lines (reconciliation_id) where reconciliation_id is not null;

-- ---------------------------------------------------------------------------
-- Audit trail
-- ---------------------------------------------------------------------------
create table public.fin_audit_log (
  id         bigint generated always as identity primary key,
  at         timestamptz not null default now(),
  actor      uuid,
  actor_name text not null default '',
  action     text not null,
  entity     text not null,
  entity_id  text not null default '',
  summary    text not null default '',
  detail     jsonb
);
create index fin_audit_log_at_idx on public.fin_audit_log (at desc);
create index fin_audit_log_entity_idx on public.fin_audit_log (entity, entity_id);

create function public.fin__log(p_action text, p_entity text, p_entity_id text, p_summary text, p_detail jsonb default null)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := (select auth.uid());
  v_name text;
begin
  select coalesce(nullif(m.full_name, ''), m.email) into v_name from public.fin_members m where m.user_id = v_uid;
  insert into public.fin_audit_log (actor, actor_name, action, entity, entity_id, summary, detail)
  values (v_uid, coalesce(v_name, 'Sistem'), p_action, p_entity, coalesce(p_entity_id, ''), coalesce(p_summary, ''), p_detail);
end;
$$;

-- ---------------------------------------------------------------------------
-- Row level security: members read, nobody writes directly
-- ---------------------------------------------------------------------------
do $$
declare
  t text;
begin
  for t in
    select tablename from pg_tables where schemaname = 'public' and tablename like 'fin\_%'
  loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
    execute format('grant select on table public.%I to authenticated', t);
    execute format(
      'create policy %I on public.%I for select to authenticated using ((select public.fin_is_member()))',
      t || '_member_read', t);
  end loop;
end;
$$;

-- A signed-in user may always read their own membership row (the app uses it
-- to tell "not a member" from "deactivated"). One policy, not two: Postgres
-- would otherwise evaluate both for every row.
drop policy fin_members_member_read on public.fin_members;
create policy fin_members_member_read on public.fin_members
  for select to authenticated
  using ((select public.fin_is_member()) or user_id = (select auth.uid()));
