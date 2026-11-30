-- =============================================================================
-- Treelogy Finance · 22 · Bring Mekari Jurnal's history across
-- -----------------------------------------------------------------------------
-- Treelogy is leaving Mekari Jurnal. Its whole history (opening balance of
-- 16 Aug 2026 onwards) comes across from Jurnal's own Journal export, line for
-- line, so every account balance in Finance equals Jurnal's:
--
--   Expense                 -> an Expense, paid from the account Jurnal paid it from
--   Purchase Invoice        -> a Purchase invoice;  Purchase Payment -> its payment
--   Sales Invoice           -> a Sales invoice (tagged and referenced by its order
--                              code);  Receive Payment -> its payment
--   Journal Entry, Reversal,
--   Purchase Order Payment  -> a journal entry, under Jurnal's own number
--   Opening Balance         -> the opening balance entry
--
-- Except what Finance already books itself. From the books start (1 Nov 2026)
-- every Jurnal sales invoice was raised by omnichannel for an order Finance books
-- straight from the shared database, so those invoices, their deposits into the
-- pooling accounts and returns against them are not brought twice. A Jurnal
-- receipt of such an order into the bank (consignment, WhatsApp, La Brisa ...)
-- becomes that order's payout.
--
-- Each document's journal entry carries Jurnal's exact lines (amounts to the
-- cent; Jurnal's sub-cent remainders go to the transaction's largest line), and
-- fin_staging.jurnal_map records what every Jurnal transaction became.
--
-- The export is loaded into fin_staging.jurnal_lines (and the payees into
-- fin_staging.jurnal_contacts) by fin_app with \copy, then
-- fin_staging.import_jurnal(from, to) is run by the database owner, a period at
-- a time. Running it again skips what is already in the map.
-- =============================================================================

create schema if not exists fin_staging;
revoke all on schema fin_staging from public;
grant usage on schema fin_staging to fin_app;

create table fin_staging.jurnal_lines (
  id            bigint generated always as identity primary key,
  txn_type      text not null,
  txn_no        text not null,
  txn_date      date not null,
  created_text  text not null default '',
  account_code  text not null,
  account_name  text not null default '',
  description   text not null default '',
  debit         numeric(20, 6) not null default 0,
  credit        numeric(20, 6) not null default 0
);
create index on fin_staging.jurnal_lines (txn_type, txn_no);
create index on fin_staging.jurnal_lines (txn_date);

-- Who a transaction was with, from Jurnal's Expense list / Purchase list.
create table fin_staging.jurnal_contacts (
  txn_type  text not null,
  txn_no    text not null,
  contact   text not null default '',
  status    text not null default '',
  due_date  date,
  primary key (txn_type, txn_no)
);

create table fin_staging.jurnal_map (
  txn_type      text not null,
  txn_no        text not null,
  txn_date      date not null,
  action        text not null,
  order_code    text,
  entry_id      uuid,
  document_id   uuid,
  payment_id    uuid,
  settlement_id uuid,
  note          text not null default '',
  imported_at   timestamptz not null default now(),
  primary key (txn_type, txn_no)
);

-- Omnichannel order codes, for naming the buyer of a Jurnal invoice and finding
-- the order a Jurnal receipt paid. Rebuilt at the start of every run.
create table fin_staging.order_codes (
  code      text primary key,
  channel   text not null,
  order_id  text not null,
  customer  text not null default ''
);

grant select, insert, delete on fin_staging.jurnal_lines, fin_staging.jurnal_contacts to fin_app;
grant select on fin_staging.jurnal_map to fin_app;

-- ---------------------------------------------------------------------------
-- The order code in a Jurnal memo ("...; Memo: Shopee SP-2611014RUMFAKN").
create or replace function fin_staging.memo_code(p_text text)
returns text language sql immutable set search_path = '' as $$
  select (regexp_match(split_part(coalesce(p_text, ''), 'Memo: ', 2),
          '(?:^|[[:space:]])((?:SP|TP|TT|WA|WX|SHF|CS|LB|DP|DW|WS|RS)-[^;,[:space:]]+)'))[1]
$$;

-- The source label in front of it ("Shopee", "WhatsApp / direct sales").
create or replace function fin_staging.memo_label(p_text text)
returns text language sql immutable set search_path = '' as $$
  select nullif(btrim((regexp_match(split_part(coalesce(p_text, ''), 'Memo: ', 2),
          '^(.*?)[[:space:]]+(?:SP|TP|TT|WA|WX|SHF|CS|LB|DP|DW|WS|RS)-'))[1]), '')
$$;

-- The Finance channel an order code belongs to.
create or replace function fin_staging.code_channel(p_code text)
returns text language sql immutable set search_path = '' as $$
  select case split_part(p_code, '-', 1)
           when 'SP' then 'shopee' when 'TP' then 'tokopedia' when 'TT' then 'tiktok_shop'
           when 'WA' then 'shopify' when 'WX' then 'shopify' when 'SHF' then 'shopify'
           when '' then null
           else 'manual:' || split_part(p_code, '-', 1)
         end
$$;

-- ---------------------------------------------------------------------------
-- One Jurnal transaction.
create or replace function fin_staging.import_txn(p_type text, p_no text)
returns text
language plpgsql
set search_path = ''
as $function$
declare
  v_date     date;
  v_desc     text;
  v_lines    jsonb;
  v_n        integer;
  v_resid    numeric;
  v_idx      integer;
  v_entry    uuid;
  v_doc      uuid;
  v_pay      uuid;
  v_set      uuid;
  v_code     text;
  v_label    text;
  v_contact  uuid;
  v_cname    text;
  v_control  uuid;
  v_cash     uuid;
  v_total    numeric;
  v_sub      numeric;
  v_paid     numeric := 0;
  v_key      text;
  v_term     integer;
  v_refs     text[];
  v_skipped  integer;
  v_status   text;
  v_ref      text := 'jurnal:' || p_type || ':' || p_no;
  v_due      date;
  v_rcv      uuid;
  v_owed     boolean;
  r          record;
begin
  -- The lines, to the cent, in Jurnal's order.
  select min(l.txn_date),
         (array_agg(l.description order by l.id))[1],
         jsonb_agg(jsonb_build_object(
           'account_id', a.id, 'code', a.code, 'category', a.category,
           'debit', round(l.debit, 2), 'credit', round(l.credit, 2),
           'description', left(l.description, 1000)) order by l.id)
    into v_date, v_desc, v_lines
    from fin_staging.jurnal_lines l
    join public.fin_accounts a on a.code = l.account_code
   where l.txn_type = p_type and l.txn_no = p_no;

  if v_lines is null then
    raise exception 'Jurnal % % has no lines with a known account.', p_type, p_no;
  end if;

  -- Sub-cent remainders: onto the largest line of the side that is short.
  select coalesce(sum((e ->> 'debit')::numeric - (e ->> 'credit')::numeric), 0) into v_resid
    from jsonb_array_elements(v_lines) e;
  if v_resid <> 0 then
    select (o - 1)::int into v_idx
      from jsonb_array_elements(v_lines) with ordinality as x (e, o)
     order by case when v_resid > 0 then (e ->> 'credit')::numeric else (e ->> 'debit')::numeric end desc
     limit 1;
    if v_resid > 0 then
      v_lines := jsonb_set(v_lines, array[v_idx::text, 'credit'], to_jsonb((v_lines -> v_idx ->> 'credit')::numeric + v_resid));
    else
      v_lines := jsonb_set(v_lines, array[v_idx::text, 'debit'], to_jsonb((v_lines -> v_idx ->> 'debit')::numeric - v_resid));
    end if;
  end if;

  select count(*) into v_n from jsonb_array_elements(v_lines) e
   where (e ->> 'debit')::numeric <> (e ->> 'credit')::numeric;
  if v_n < 2 then
    insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, note)
    values (p_type, p_no, v_date, 'skipped', 'no amount');
    return 'skipped';
  end if;

  -- =========================================================================
  if p_type = 'Sales Invoice' then
    v_code := fin_staging.memo_code(v_desc);
    if v_date >= (select books_start_date from public.fin_settings) then
      insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, order_code, note)
      values (p_type, p_no, v_date, 'skipped', v_code, 'booked by Finance from the omnichannel order');
      return 'skipped';
    end if;

    v_label := fin_staging.memo_label(v_desc);
    v_key := fin_staging.code_channel(v_code);
    select oc.customer into v_cname from fin_staging.order_codes oc where oc.code = v_code;
    v_cname := coalesce(nullif(btrim(v_cname), ''), v_label,
                        (select c.name from public.fin_channels c where c.channel = v_key), 'Customer (from Jurnal)');
    v_contact := public.fin__customer(v_cname);
    select c.term_days into v_term from public.fin_channels c where c.channel = v_key;

    -- The receivable it was raised on.
    select (e ->> 'account_id')::uuid, sum((e ->> 'debit')::numeric) into v_control, v_total
      from jsonb_array_elements(v_lines) e
     where e ->> 'category' = 'accounts_receivable' and (e ->> 'debit')::numeric > 0
     group by 1 order by 2 desc limit 1;
    if v_control is null then
      raise exception 'Jurnal sales invoice % has no receivable line.', p_no;
    end if;
    select coalesce(sum((e ->> 'debit')::numeric), 0) into v_total
      from jsonb_array_elements(v_lines) e
     where e ->> 'category' = 'accounts_receivable';

    insert into public.fin_documents (doc_type, doc_no, date, due_date, contact_id, control_account_id, status,
                                      subtotal, total, reference, memo)
    values ('sales_invoice', p_no, v_date, v_date + coalesce(v_term, 0), v_contact, v_control, 'open',
            v_total, v_total, coalesce(v_code, ''), left(coalesce(nullif(split_part(v_desc, 'Memo: ', 2), ''), ''), 500))
    returning id into v_doc;

    -- Income lines; a discount comes off the line it was given on.
    v_n := 0;
    for r in
      select e ->> 'account_id' as account_id, e ->> 'description' as description,
             (e ->> 'credit')::numeric as amount
        from jsonb_array_elements(v_lines) with ordinality as x (e, o)
       where (e ->> 'credit')::numeric > 0
       order by o
    loop
      v_n := v_n + 1;
      insert into public.fin_document_lines (document_id, line_no, account_id, description, qty, unit_price, amount)
      values (v_doc, v_n, r.account_id::uuid, coalesce(r.description, ''), 1, r.amount, r.amount);
    end loop;
    select coalesce(sum((e ->> 'debit')::numeric), 0) into v_sub
      from jsonb_array_elements(v_lines) e
     where e ->> 'category' <> 'accounts_receivable' and (e ->> 'debit')::numeric > 0;
    if v_sub > 0 then
      update public.fin_document_lines
         set discount_pct = round(least(v_sub / nullif(unit_price, 0) * 100, 100), 3), amount = amount - v_sub
       where document_id = v_doc and line_no = 1 and unit_price >= v_sub;
    end if;
    update public.fin_documents
       set subtotal = (select sum(amount) from public.fin_document_lines where document_id = v_doc),
           tax_total = v_total - (select sum(amount) from public.fin_document_lines where document_id = v_doc)
     where id = v_doc;

    v_entry := public.fin__write_entry(null, v_date, 'Sales invoice ' || p_no || ' · ' || v_cname, 'document', v_doc, v_ref,
      (select jsonb_agg(e || jsonb_build_object('contact_id', v_contact)) from jsonb_array_elements(v_lines) e), false);
    update public.fin_documents set journal_entry_id = v_entry where id = v_doc;

    insert into public.fin_document_tags (document_id, tag_id)
    select v_doc, c.tag_id from public.fin_channels c where c.channel = v_key and c.tag_id is not null
    on conflict do nothing;

    insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, order_code, entry_id, document_id)
    values (p_type, p_no, v_date, 'sales_invoice', v_code, v_entry, v_doc);
    return 'sales_invoice';

  -- =========================================================================
  elsif p_type = 'Receive Payment' then
    select array_agg(distinct m[1]) into v_refs
      from jsonb_array_elements(v_lines) e, regexp_matches(e ->> 'description', 'Sales Invoice #([^ ,.;]+)', 'g') m
     where e ->> 'category' = 'accounts_receivable';
    select count(*) into v_skipped from fin_staging.jurnal_map m
     where m.txn_type = 'Sales Invoice' and m.txn_no = any (coalesce(v_refs, '{}')) and m.action = 'skipped';

    if v_refs is not null and v_skipped = cardinality(v_refs) then
      -- The invoices are orders Finance books itself. What the receipt means depends on
      -- the order's channel in Finance, not on where Jurnal put the money.
      select array_agg(distinct op.channel_key), (array_agg(c.receivable_account_id))[1],
             bool_or(ra.category = 'accounts_receivable')
        into v_refs, v_rcv, v_owed
        from fin_staging.jurnal_map m
        join fin_staging.order_codes oc on oc.code = m.order_code
        join public.fin_order_postings op on op.channel = oc.channel and op.order_id = oc.order_id and op.state = 'posted'
        join public.fin_channels c on c.channel = op.channel_key
        join public.fin_accounts ra on ra.id = c.receivable_account_id
       where m.txn_type = 'Sales Invoice' and m.action = 'skipped'
         and m.txn_no in (select mm[1] from jsonb_array_elements(v_lines) e,
                                 regexp_matches(e ->> 'description', 'Sales Invoice #([^ ,.;]+)', 'g') mm);

      if v_refs is null or cardinality(v_refs) > 1 then
        -- No booked order (cancelled or returned since): a deposit into a pooling account
        -- went with the order; anything else stays the money movement it was.
        if not exists (select 1 from jsonb_array_elements(v_lines) e
                        where (e ->> 'debit')::numeric > 0 and e ->> 'code' not in ('11.00.11', '11.00.12', '11.00.13')) then
          insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, note)
          values (p_type, p_no, v_date, 'skipped', 'deposit into the pooling account for an order Finance does not book');
          return 'skipped';
        end if;
        v_entry := public.fin__write_entry(null, v_date, 'Jurnal Receive Payment #' || p_no, 'manual', null, v_ref, v_lines, false);
        insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, entry_id, note)
        values (p_type, p_no, v_date, 'journal', v_entry, 'receipt for an order Finance does not book');
        return 'journal';
      end if;

      -- Clear the receivable Finance booked the order on, whatever Jurnal's invoice used.
      select jsonb_agg(case when e ->> 'category' = 'accounts_receivable'
                            then e || jsonb_build_object('account_id', v_rcv, 'category', 'receivable')
                            else e end order by o)
        into v_lines
        from jsonb_array_elements(v_lines) with ordinality as x (e, o);

      if not v_owed then
        -- A marketplace or website order: Finance's booking already put the money in the
        -- channel's pooling account. Only a deposit somewhere else is left to record.
        if not exists (
          select 1 from (select e ->> 'account_id' as account_id,
                                sum((e ->> 'debit')::numeric - (e ->> 'credit')::numeric) as net
                           from jsonb_array_elements(v_lines) e group by 1) n
           where n.net <> 0) then
          insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, note)
          values (p_type, p_no, v_date, 'skipped', 'deposit into the pooling account, booked with the order');
          return 'skipped';
        end if;
        v_entry := public.fin__write_entry(null, v_date, 'Jurnal Receive Payment #' || p_no, 'manual', null, v_ref, v_lines, false);
        insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, entry_id, note)
        values (p_type, p_no, v_date, 'journal', v_entry, 'marketplace order paid into another account than its pooling account');
        return 'journal';
      end if;

      -- An order that was owed (consignment, WhatsApp, La Brisa ...): its payout.
      select (e ->> 'account_id')::uuid into v_cash from jsonb_array_elements(v_lines) e
       where e ->> 'category' in ('cash_bank', 'credit_card') and (e ->> 'debit')::numeric > 0
       order by (e ->> 'debit')::numeric desc limit 1;
      select coalesce(sum((e ->> 'credit')::numeric), 0) into v_total from jsonb_array_elements(v_lines) e
       where e ->> 'category' = 'receivable';
      select coalesce(sum((e ->> 'debit')::numeric), 0) into v_sub from jsonb_array_elements(v_lines) e
       where coalesce(e ->> 'category', '') not in ('cash_bank', 'credit_card', 'receivable')
         and (e ->> 'debit')::numeric > 0;
      if v_cash is null or v_total <= 0 or v_sub > v_total then
        raise exception 'Jurnal receive payment % cannot be read as a payout.', p_no;
      end if;
      insert into public.fin_settlements (settle_no, channel, date, cash_account_id, gross_amount, fee_total,
                                          reference, memo, status)
      values ('RP-' || p_no, v_refs[1], v_date, v_cash, v_total, v_sub, 'Jurnal Receive Payment #' || p_no,
              left(coalesce(v_desc, ''), 500), 'posted')
      returning id into v_set;
      v_entry := public.fin__write_entry(null, v_date,
        'Payout ' || (select name from public.fin_channels where channel = v_refs[1]) || ' RP-' || p_no,
        'settlement', v_set, v_ref, v_lines, false);
      update public.fin_settlements set journal_entry_id = v_entry where id = v_set;
      update public.fin_order_postings op set settlement_id = v_set
        from fin_staging.jurnal_map m
        join fin_staging.order_codes oc on oc.code = m.order_code
       where op.channel = oc.channel and op.order_id = oc.order_id and op.state = 'posted'
         and m.txn_type = 'Sales Invoice' and m.action = 'skipped'
         and m.txn_no in (select mm[1] from jsonb_array_elements(v_lines) e,
                                 regexp_matches(e ->> 'description', 'Sales Invoice #([^ ,.;]+)', 'g') mm);
      insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, entry_id, settlement_id)
      values (p_type, p_no, v_date, 'payout', v_entry, v_set);
      return 'payout';
    end if;

    if v_skipped > 0 then
      raise exception 'Jurnal receive payment % pays both booked and imported invoices.', p_no;
    end if;

    if v_refs is null then
      v_entry := public.fin__write_entry(null, v_date, 'Jurnal Receive Payment #' || p_no, 'manual', null, v_ref, v_lines, false);
      insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, entry_id, note)
      values (p_type, p_no, v_date, 'journal', v_entry, 'no invoice named');
      return 'journal';
    end if;

    -- A payment of imported invoices.
    select (e ->> 'account_id')::uuid into v_cash from jsonb_array_elements(v_lines) e
     where (e ->> 'debit')::numeric > 0
     order by (e ->> 'category') in ('cash_bank', 'credit_card') desc, (e ->> 'debit')::numeric desc limit 1;
    select coalesce(sum((e ->> 'credit')::numeric), 0) into v_total from jsonb_array_elements(v_lines) e
     where e ->> 'category' = 'accounts_receivable';
    select d.contact_id, ct.name into v_contact, v_cname
      from public.fin_documents d left join public.fin_contacts ct on ct.id = d.contact_id
     where d.doc_type = 'sales_invoice' and d.doc_no = v_refs[1];

    insert into public.fin_payments (pay_no, direction, date, contact_id, cash_account_id, amount, reference, memo)
    values ('RP-' || p_no, 'in', v_date, v_contact, v_cash, v_total, 'Jurnal Receive Payment #' || p_no, left(coalesce(v_desc, ''), 500))
    returning id into v_pay;
    v_entry := public.fin__write_entry(null, v_date, 'Receive payment RP-' || p_no || coalesce(' · ' || v_cname, ''),
      'payment', v_pay, v_ref,
      (select jsonb_agg(e || jsonb_build_object('contact_id', v_contact)) from jsonb_array_elements(v_lines) e), false);
    update public.fin_payments set journal_entry_id = v_entry where id = v_pay;

    for r in
      select d.id as doc_id, sum((e ->> 'credit')::numeric) as amount
        from jsonb_array_elements(v_lines) e
        cross join lateral (select (regexp_match(e ->> 'description', 'Sales Invoice #([^ ,.;]+)'))[1] as no) x
        join public.fin_documents d on d.doc_type = 'sales_invoice' and d.doc_no = x.no
       where e ->> 'category' = 'accounts_receivable' and (e ->> 'credit')::numeric > 0
       group by d.id
    loop
      insert into public.fin_payment_allocations (payment_id, document_id, amount) values (v_pay, r.doc_id, r.amount);
      update public.fin_documents
         set amount_paid = least(amount_paid + r.amount, total),
             status = case when amount_paid + r.amount >= total then 'paid' else 'partial' end,
             updated_at = now()
       where id = r.doc_id;
    end loop;

    insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, entry_id, payment_id)
    values (p_type, p_no, v_date, 'payment', v_entry, v_pay);
    return 'payment';

  -- =========================================================================
  elsif p_type in ('Expense', 'Purchase Invoice') then
    select nullif(btrim(jc.contact), ''), jc.status, jc.due_date into v_cname, v_status, v_due
      from fin_staging.jurnal_contacts jc where jc.txn_type = p_type and jc.txn_no = p_no;
    if v_cname is not null then
      select id into v_contact from public.fin_contacts
       where lower(name) = lower(v_cname) and channel is null order by is_supplier desc, created_at limit 1;
      if v_contact is null then
        insert into public.fin_contacts (name, is_supplier, notes)
        values (v_cname, true, 'Brought across from Mekari Jurnal') returning id into v_contact;
      else
        update public.fin_contacts set is_supplier = true where id = v_contact and not is_supplier;
      end if;
    end if;

    if p_type = 'Expense' then
      -- Paid from a cash/bank account, or owed on a liability.
      select (e ->> 'account_id')::uuid, (e ->> 'credit')::numeric into v_cash, v_total
        from jsonb_array_elements(v_lines) e
       where e ->> 'category' in ('cash_bank', 'credit_card') and (e ->> 'credit')::numeric > 0
       order by (e ->> 'credit')::numeric desc limit 1;
      if v_cash is null then
        select (e ->> 'account_id')::uuid, (e ->> 'credit')::numeric into v_control, v_total
          from jsonb_array_elements(v_lines) e where (e ->> 'credit')::numeric > 0
         order by (e ->> 'credit')::numeric desc limit 1;
      end if;
    else
      select (e ->> 'account_id')::uuid into v_control from jsonb_array_elements(v_lines) e
       where e ->> 'category' = 'accounts_payable' and (e ->> 'credit')::numeric > 0
       order by (e ->> 'credit')::numeric desc limit 1;
      -- A down payment on the purchase order counts as paid.
      select coalesce(sum((e ->> 'credit')::numeric), 0) into v_paid from jsonb_array_elements(v_lines) e
       where e ->> 'category' <> 'accounts_payable' and (e ->> 'credit')::numeric > 0;
      select coalesce(sum((e ->> 'debit')::numeric), 0) into v_total from jsonb_array_elements(v_lines) e;
    end if;

    insert into public.fin_documents (doc_type, doc_no, date, due_date, contact_id, cash_account_id, control_account_id,
                                      status, total, amount_paid, memo)
    values (case when p_type = 'Expense' then 'expense' else 'purchase_invoice' end, p_no, v_date, coalesce(v_due, v_date), v_contact,
            v_cash, v_control, 'open', v_total, 0, left(coalesce(v_desc, ''), 500))
    returning id into v_doc;

    v_n := 0;
    for r in
      select e ->> 'account_id' as account_id, e ->> 'description' as description, (e ->> 'debit')::numeric as amount
        from jsonb_array_elements(v_lines) with ordinality as x (e, o)
       where (e ->> 'debit')::numeric > 0
       order by o
    loop
      v_n := v_n + 1;
      insert into public.fin_document_lines (document_id, line_no, account_id, description, qty, unit_price, amount)
      values (v_doc, v_n, r.account_id::uuid, coalesce(r.description, ''), 1, r.amount, r.amount);
    end loop;
    select coalesce(sum(amount), 0) into v_sub from public.fin_document_lines where document_id = v_doc;

    v_paid := case when v_cash is not null then v_total else least(v_paid, v_total) end;
    update public.fin_documents
       set subtotal = v_sub, tax_total = v_total - v_sub, amount_paid = v_paid,
           status = case when v_paid >= v_total then 'paid' when v_paid > 0 then 'partial' else 'open' end
     where id = v_doc;

    v_entry := public.fin__write_entry(null, v_date,
      public.fin__doc_label(case when p_type = 'Expense' then 'expense' else 'purchase_invoice' end) || ' ' || p_no
        || coalesce(' · ' || v_cname, ''),
      'document', v_doc, v_ref,
      (select jsonb_agg(e || jsonb_build_object('contact_id', v_contact)) from jsonb_array_elements(v_lines) e), false);
    update public.fin_documents set journal_entry_id = v_entry where id = v_doc;

    insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, entry_id, document_id)
    values (p_type, p_no, v_date, case when p_type = 'Expense' then 'expense' else 'purchase_invoice' end, v_entry, v_doc);
    return 'document';

  -- =========================================================================
  elsif p_type = 'Purchase Payment' then
    select (e ->> 'account_id')::uuid into v_cash from jsonb_array_elements(v_lines) e
     where (e ->> 'credit')::numeric > 0
     order by (e ->> 'category') in ('cash_bank', 'credit_card') desc, (e ->> 'credit')::numeric desc limit 1;
    select coalesce(sum((e ->> 'debit')::numeric), 0) into v_total from jsonb_array_elements(v_lines) e
     where e ->> 'category' = 'accounts_payable';
    select d.id, d.contact_id, ct.name into v_doc, v_contact, v_cname
      from jsonb_array_elements(v_lines) e
      cross join lateral (select (regexp_match(e ->> 'description', 'Purchase Invoice #([^ ,;]+)'))[1] as no) x
      join public.fin_documents d on d.doc_type = 'purchase_invoice' and d.doc_no = rtrim(x.no, '.')
      left join public.fin_contacts ct on ct.id = d.contact_id
     limit 1;

    insert into public.fin_payments (pay_no, direction, date, contact_id, cash_account_id, amount, reference, memo)
    values ('PP-' || p_no, 'out', v_date, v_contact, v_cash, v_total, 'Jurnal Purchase Payment #' || p_no, left(coalesce(v_desc, ''), 500))
    returning id into v_pay;
    v_entry := public.fin__write_entry(null, v_date, 'Purchase payment PP-' || p_no || coalesce(' · ' || v_cname, ''),
      'payment', v_pay, v_ref,
      (select jsonb_agg(e || jsonb_build_object('contact_id', v_contact)) from jsonb_array_elements(v_lines) e), false);
    update public.fin_payments set journal_entry_id = v_entry where id = v_pay;
    if v_doc is not null then
      insert into public.fin_payment_allocations (payment_id, document_id, amount) values (v_pay, v_doc, v_total);
      update public.fin_documents
         set amount_paid = least(amount_paid + v_total, total),
             status = case when amount_paid + v_total >= total then 'paid' else 'partial' end, updated_at = now()
       where id = v_doc;
    end if;
    insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, entry_id, payment_id, note)
    values (p_type, p_no, v_date, 'payment', v_entry, v_pay, case when v_doc is null then 'no purchase invoice found' else '' end);
    return 'payment';

  -- =========================================================================
  elsif p_type = 'Sales Return' then
    select array_agg(distinct m[1]) into v_refs
      from jsonb_array_elements(v_lines) e, regexp_matches(e ->> 'description', 'Sales Invoice #([^ ,.;]+)', 'g') m;
    if v_refs is not null and exists (select 1 from fin_staging.jurnal_map m
                                       where m.txn_type = 'Sales Invoice' and m.txn_no = any (v_refs) and m.action = 'skipped') then
      insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, note)
      values (p_type, p_no, v_date, 'skipped', 'return of an order Finance books from omnichannel');
      return 'skipped';
    end if;
  end if;

  -- =========================================================================
  -- Everything else is a journal entry, under Jurnal's own number where it has one.
  v_entry := public.fin__write_entry(null, v_date,
    case when p_type = 'Journal Entry' then coalesce(nullif(left(v_desc, 300), ''), 'Journal entry ' || p_no)
         when p_type = 'Opening Balance' then 'Opening balance'
         else 'Jurnal ' || p_type || ' #' || p_no || coalesce(' · ' || nullif(left(v_desc, 200), ''), '') end,
    case when p_type = 'Opening Balance' then 'opening' else 'manual' end, null, v_ref, v_lines, false);
  if p_type = 'Journal Entry' and not exists (select 1 from public.fin_journal_entries where entry_no = p_no) then
    update public.fin_journal_entries set entry_no = p_no where id = v_entry;
  end if;
  insert into fin_staging.jurnal_map (txn_type, txn_no, txn_date, action, entry_id)
  values (p_type, p_no, v_date, case when p_type = 'Opening Balance' then 'opening' else 'journal' end, v_entry);
  return 'journal';
end;
$function$;

-- ---------------------------------------------------------------------------
-- A period of Jurnal's history. Invoices before their payments, the opening
-- balance first; what is already in the map is left alone.
create or replace function fin_staging.import_jurnal(p_from date, p_to date)
returns jsonb
language plpgsql
set search_path = ''
as $function$
declare
  r record;
  v_counts jsonb := '{}'::jsonb;
  v_res text;
  v_missing text;
begin
  select string_agg(distinct l.account_code, ', ') into v_missing
    from fin_staging.jurnal_lines l
    left join public.fin_accounts a on a.code = l.account_code
   where a.id is null and l.txn_date between p_from and p_to;
  if v_missing is not null then
    raise exception 'Accounts not in the chart of accounts: %', v_missing;
  end if;

  truncate fin_staging.order_codes;
  insert into fin_staging.order_codes (code, channel, order_id, customer)
  select distinct on (code) code, channel, id, customer
    from (select public.fin__order_code(o.channel, o.id, o.payload) as code, o.channel, o.id,
                 coalesce(nullif(o.payload ->> 'customer', ''), o.buyer, '') as customer, o.created_at
            from public.orders o) x
   order by code, created_at desc;

  for r in
    select l.txn_type, l.txn_no, min(l.txn_date) as d, min(l.id) as first_id
      from fin_staging.jurnal_lines l
     where l.txn_date between p_from and p_to
       and not exists (select 1 from fin_staging.jurnal_map m where m.txn_type = l.txn_type and m.txn_no = l.txn_no)
     group by 1, 2
     order by d,
              case l.txn_type when 'Opening Balance' then 0 when 'Sales Invoice' then 1 when 'Purchase Invoice' then 1 else 2 end,
              first_id
  loop
    v_res := fin_staging.import_txn(r.txn_type, r.txn_no);
    v_counts := jsonb_set(v_counts, array[v_res], to_jsonb(coalesce((v_counts ->> v_res)::int, 0) + 1));
  end loop;

  -- Numbering carries on from Jurnal's.
  update public.fin_sequences s
     set next_no = greatest(s.next_no, coalesce((
           select max(substring(p.pay_no from 4)::bigint) + 1 from public.fin_payments p
            where p.pay_no ~ ('^' || s.prefix || '[0-9]{1,9}$')), 0))
   where s.key in ('payment_in', 'payment_out');

  return v_counts;
end;
$function$;

revoke all on function fin_staging.import_txn(text, text), fin_staging.import_jurnal(date, date),
  fin_staging.memo_code(text), fin_staging.memo_label(text), fin_staging.code_channel(text) from public;
