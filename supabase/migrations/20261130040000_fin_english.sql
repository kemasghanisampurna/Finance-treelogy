-- =============================================================================
-- Treelogy Finance · 17 · English messages
-- -----------------------------------------------------------------------------
-- The app's interface moves from Indonesian to English (terms as in Mekari
-- Jurnal's English UI: Sales invoice, Vendor, Payout, Lock date, …). This
-- migration only changes text; no logic, signature or privilege changes.
--
--   * Every fin_* function that produces user-visible text is recreated from
--     its latest definition with only its string literals translated: error
--     messages, audit-log summaries, the memos and line descriptions written
--     when posting, and labels such as fin__doc_label.
--   * The system labels in fin_account_categories and fin_account_links are
--     renamed. Business data (account, contact, product and channel names,
--     and memos already posted) is left as it is.
--
-- The `create or replace` statements keep each function's grants and owner.
-- =============================================================================

update public.fin_account_categories c
   set name = v.name
  from (values
    ('cash_bank',                'Cash & bank'),
    ('accounts_receivable',      'Accounts receivable (A/R)'),
    ('inventory',                'Inventory'),
    ('other_current_asset',      'Other current assets'),
    ('fixed_asset',              'Fixed assets'),
    ('accumulated_depreciation', 'Depreciation & amortization'),
    ('other_asset',              'Other assets'),
    ('accounts_payable',         'Accounts payable (A/P)'),
    ('credit_card',              'Credit card'),
    ('other_current_liability',  'Other current liabilities'),
    ('long_term_liability',      'Long-term liabilities'),
    ('equity',                   'Equity'),
    ('revenue',                  'Income'),
    ('cogs',                     'Cost of goods sold'),
    ('expense',                  'Expenses'),
    ('other_income',             'Other income'),
    ('other_expense',            'Other expenses')
  ) as v (key, name)
 where c.key = v.key;

update public.fin_account_links l
   set label = v.label, hint = v.hint
  from (values
    ('ar',                   'Accounts receivable',    'Unpaid sales invoices'),
    ('ap',                   'Accounts payable',       'Purchase invoices and expenses paid later'),
    ('sales',                'Sales revenue',          'Default income account for products and channels'),
    ('sales_shipping',       'Shipping charged',       'Shipping paid by the buyer (website, manual sales)'),
    ('cogs',                 'Cost of goods sold',     'Default COGS when goods are sold'),
    ('inventory',            'Inventory',              'Default inventory account for products'),
    ('inventory_adjustment', 'Inventory adjustment',   'Offset account for stock counts'),
    ('vat_out',              'Output VAT',             'Tax on sales'),
    ('vat_in',               'Input VAT',              'Tax on purchases'),
    ('opening_equity',       'Opening balance equity', 'Offset for opening balances'),
    ('retained_earnings',    'Retained earnings',      'Profits of prior years on the balance sheet'),
    ('marketplace_fee',      'Marketplace fees',       'Default account for deductions on marketplace payouts'),
    ('gateway_fee',          'Payment gateway fees',   'Default account for deductions on website payouts'),
    ('bank_fee',             'Bank fees',              'Bank admin and transfer fees'),
    ('depreciation_expense', 'Depreciation expense',   'Default depreciation expense account for fixed assets')
  ) as v (key, label, hint)
 where l.key = v.key;

CREATE OR REPLACE FUNCTION public.fin__assert_balanced()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
    raise exception 'Journal entry is not balanced: debit % ≠ credit %.', v_debit, v_credit
      using errcode = '23514';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin__check_open(p_date date)
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_lock date;
begin
  if p_date is null then
    raise exception 'Transaction date is required.';
  end if;
  select lock_date into v_lock from public.fin_settings;
  if v_lock is not null and p_date <= v_lock then
    raise exception 'The period up to % is locked. Use a later date, or unlock the period in Settings → Lock date.',
      to_char(v_lock, 'DD/MM/YYYY');
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin__check_password(p_password text)
 RETURNS void
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$
begin
  if p_password is null or length(p_password) < 10 then
    raise exception 'Password must be at least 10 characters.';
  end if;
  if p_password !~ '[A-Za-z]' or p_password !~ '[0-9]' then
    raise exception 'Password must contain both letters and numbers.';
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin__customer(p_name text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_name text := left(btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')), 200);
  v_id uuid;
begin
  if v_name = '' then
    return null;
  end if;
  select id into v_id from public.fin_contacts
   where lower(name) = lower(v_name) and channel is null
   order by is_customer desc, created_at limit 1;
  if v_id is null then
    insert into public.fin_contacts (name, is_customer, notes)
    values (v_name, true, 'Created automatically from an omnichannel order')
    returning id into v_id;
  elsif not (select is_customer from public.fin_contacts where id = v_id) then
    update public.fin_contacts set is_customer = true where id = v_id;
  end if;
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin__doc_label(p_type text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select case p_type
    when 'sales_invoice' then 'Sales invoice'
    when 'purchase_invoice' then 'Purchase invoice'
    when 'expense' then 'Expense'
    when 'receive_money' then 'Receive money'
    when 'spend_money' then 'Pay money'
    when 'transfer' then 'Transfer funds'
    else p_type
  end
$function$;

CREATE OR REPLACE FUNCTION public.fin__link(p_key text)
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid;
begin
  select account_id into v_id from public.fin_account_links where key = p_key;
  if v_id is null then
    raise exception 'Account mapping "%" is not set (Settings → Account mapping).', p_key;
  end if;
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin__log(p_action text, p_entity text, p_entity_id text, p_summary text, p_detail jsonb DEFAULT NULL::jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid uuid := (select auth.uid());
  v_name text;
begin
  select coalesce(nullif(m.full_name, ''), m.email) into v_name from public.fin_members m where m.user_id = v_uid;
  insert into public.fin_audit_log (actor, actor_name, action, entity, entity_id, summary, detail)
  values (v_uid, coalesce(v_name, 'System'), p_action, p_entity, coalesce(p_entity_id, ''), coalesce(p_summary, ''), p_detail);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin__next_no(p_key text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
    raise exception 'Numbering "%" is not set up.', p_key;
  end if;
  return v_prefix || lpad(v_no::text, v_pad, '0');
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin__open_items(p_kind text, p_as_of date)
 RETURNS TABLE(contact_id uuid, contact_name text, source text, ref_id text, ref_no text, label text, date date, due_date date, total numeric, balance numeric, days_overdue integer)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select x.contact_id, coalesce(ct.name, '(No contact)'), x.source, x.ref_id, x.ref_no, x.label,
         x.date, x.due_date, x.total, x.balance, greatest(p_as_of - x.due_date, 0)
    from (
      select d.contact_id, 'document' as source, d.id::text as ref_id, d.doc_no as ref_no,
             public.fin__doc_label(d.doc_type) as label,
             d.date, coalesce(d.due_date, d.date) as due_date, d.total,
             d.total - coalesce((
               select sum(pa.amount)
                 from public.fin_payment_allocations pa
                 join public.fin_payments pm on pm.id = pa.payment_id
                where pa.document_id = d.id and pm.status = 'posted' and pm.date <= p_as_of), 0) as balance
        from public.fin_documents d
       where d.status <> 'void' and d.date <= p_as_of and d.cash_account_id is null
         and case when p_kind = 'receivable' then d.doc_type = 'sales_invoice'
                  else d.doc_type in ('purchase_invoice', 'expense') end
      union all
      select op.contact_id, 'channel', op.channel || ':' || op.order_id, op.order_id, c.name,
             op.posted_date, op.posted_date + c.term_days, op.gross, op.gross
        from public.fin_order_postings op
        join public.fin_channels c on c.channel = op.channel_key
        left join public.fin_settlements st on st.id = op.settlement_id and st.status = 'posted'
       where p_kind = 'receivable'
         and op.state = 'posted' and op.gross > 0 and op.posted_date <= p_as_of
         and (st.id is null or st.date > p_as_of)
    ) x
    left join public.fin_contacts ct on ct.id = x.contact_id
   where x.balance > 0
$function$;

CREATE OR REPLACE FUNCTION public.fin__post_order(p_channel text, p_order_id text, p_force boolean DEFAULT false)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_o        public.orders%rowtype;
  v_p        public.fin_order_postings%rowtype;
  v_has_p    boolean;
  v_s        public.fin_settings%rowtype;
  v_c        public.fin_channels%rowtype;
  v_key      text;
  v_odate    date;
  v_desired  boolean := false;
  v_goods    numeric := 0;
  v_ship     numeric := 0;
  v_gross    numeric := 0;
  v_tax      numeric := 0;
  v_rate     numeric;
  v_tax_acct uuid;
  v_cogs     numeric := 0;
  v_sig      text;
  v_fp       text;
  v_contact  uuid;
  v_lines    jsonb := '[]'::jsonb;
  v_items    jsonb;
  v_entry    uuid;
  v_date     date;
  v_lock     date;
  v_rev      integer := 1;
  v_ref      text;
  v_uncosted integer := 0;
  v_in_place boolean := false;
  v_old_date date;
  v_old_stat text;
  v_label    text;
begin
  select * into v_o from public.orders where channel = p_channel and id = p_order_id;
  select * into v_p from public.fin_order_postings where channel = p_channel and order_id = p_order_id for update;
  v_has_p := found;
  select * into v_s from public.fin_settings;
  v_lock := v_s.lock_date;

  if v_o.id is not null then
    v_key := public.fin__channel_key(v_o.channel, v_o.payload);
    select * into v_c from public.fin_channels where channel = v_key;
    if not found and v_o.channel = 'manual' then
      select * into v_c from public.fin_channels where channel = 'manual';
    end if;
    v_odate := (v_o.created_at at time zone 'Asia/Jakarta')::date;
    v_desired := v_c.channel is not null
             and v_s.channel_auto_post and v_c.auto_post
             and v_o.stage in ('to_ship', 'shipping', 'delivered', 'completed')
             and v_odate >= v_s.books_start_date;
  end if;

  if not v_desired then
    if v_has_p and v_p.state = 'posted' then
      perform public.fin__unpost_order(p_channel, p_order_id,
        case when v_o.id is null then 'order deleted'
             when v_o.stage in ('cancelled', 'returned') then 'order ' || v_o.stage
             else 'no longer posted' end);
      update public.fin_order_postings
         set state = 'reversed', updated_at = now()
       where channel = p_channel and order_id = p_order_id;
      return 'reversed';
    end if;
    return 'skipped';
  end if;

  -- What the order is worth ----------------------------------------------------
  select coalesce(sum((l.unit_price - l.unit_discount) * l.qty), 0),
         coalesce(string_agg(coalesce(l.sku, '?') || ':' || l.qty || ':' || l.unit_price || ':' || l.unit_discount,
                             ',' order by l.line_no), '')
    into v_goods, v_sig
    from public.order_lines l
   where l.channel = p_channel and l.order_id = p_order_id;
  v_ship := coalesce(nullif(v_o.payload -> 'finance' ->> 'shipping', '')::numeric, 0);
  if not v_c.earns_revenue then
    v_goods := 0;
    v_ship := 0;
  end if;
  v_goods := round(greatest(v_goods, 0), 2);
  v_ship := round(greatest(v_ship, 0), 2);
  v_gross := v_goods + v_ship;

  v_fp := md5(concat_ws('|', v_c.channel, v_odate, v_goods, v_ship, v_sig, v_s.is_pkp, v_s.channel_tax_id,
                        coalesce(v_o.payload ->> 'customer', ''),
                        v_c.receivable_account_id, v_c.revenue_account_id, v_c.cogs_account_id));

  if v_has_p and v_p.state = 'posted' and v_p.fingerprint = v_fp and not p_force then
    return 'unchanged';
  end if;

  -- Who owes it ------------------------------------------------------------------
  v_contact := v_c.contact_id;
  if v_o.channel = 'manual' then
    v_contact := coalesce(public.fin__customer(coalesce(nullif(v_o.payload ->> 'customer', ''), v_o.buyer)), v_contact);
  end if;

  -- Revenue side -----------------------------------------------------------------
  if v_s.is_pkp and v_s.channel_tax_id is not null and v_goods > 0 then
    select rate, sales_account_id into v_rate, v_tax_acct from public.fin_taxes where id = v_s.channel_tax_id;
    v_tax := round(v_goods * v_rate / (100 + v_rate), 0);
  end if;

  v_label := v_c.name || ' ' || v_o.id;
  if v_gross > 0 then
    v_lines := jsonb_build_array(
      jsonb_build_object('account_id', v_c.receivable_account_id, 'debit', v_gross,
                         'description', 'Receivable ' || v_label, 'contact_id', v_contact, 'channel', v_c.channel),
      jsonb_build_object('account_id', v_c.revenue_account_id, 'credit', v_goods - v_tax,
                         'description', 'Sales ' || v_label, 'contact_id', v_contact, 'channel', v_c.channel),
      jsonb_build_object('account_id', public.fin__link('sales_shipping'), 'credit', v_ship,
                         'description', 'Shipping ' || v_label, 'contact_id', v_contact, 'channel', v_c.channel),
      jsonb_build_object('account_id', v_tax_acct, 'credit', v_tax,
                         'description', 'Output VAT ' || v_label, 'channel', v_c.channel));
  end if;

  -- Cost side ----------------------------------------------------------------------
  select jsonb_agg(jsonb_build_object('product_id', pr.id, 'qty', l.qty)),
         count(*) filter (where pr.id is null
                             or (pr.kind <> 'service' and public.fin__unit_cost(pr.id) = 0))
    into v_items, v_uncosted
    from public.order_lines l
    left join public.fin_products pr on pr.sku = l.sku
   where l.channel = p_channel and l.order_id = p_order_id;

  select coalesce(sum(round(e.qty * e.unit_cost, 2)), 0) into v_cogs from public.fin__explode(v_items) e;
  if v_cogs > 0 then
    v_lines := v_lines || coalesce((
      select jsonb_agg(x.line)
        from (
          select jsonb_build_object('account_id', coalesce(v_c.cogs_account_id, e.cogs_account_id),
                                    'debit', sum(round(e.qty * e.unit_cost, 2)),
                                    'description', 'COGS ' || v_label, 'channel', v_c.channel) as line
            from public.fin__explode(v_items) e
           group by coalesce(v_c.cogs_account_id, e.cogs_account_id)
          union all
          select jsonb_build_object('account_id', e.inventory_account_id,
                                    'credit', sum(round(e.qty * e.unit_cost, 2)),
                                    'description', 'Inventory out ' || v_label, 'channel', v_c.channel)
            from public.fin__explode(v_items) e
           group by e.inventory_account_id
        ) x), '[]'::jsonb);
  end if;

  -- Where the entry goes -----------------------------------------------------------
  if v_has_p then
    v_rev := v_p.revision;
    if v_p.entry_id is not null then
      select date, status into v_old_date, v_old_stat from public.fin_journal_entries where id = v_p.entry_id;
      if v_old_date is not null and (v_lock is null or v_old_date > v_lock) then
        v_in_place := true;
      elsif v_old_date is not null and v_old_stat = 'posted' and v_p.state = 'posted' then
        -- Booked in a period that has since been closed: reverse it today and book afresh.
        perform public.fin__unpost_order(p_channel, p_order_id, 'order changed');
        v_rev := v_rev + 1;
      else
        v_rev := v_rev + 1;
      end if;
    end if;
  end if;
  v_ref := p_channel || ':' || p_order_id || case when v_rev > 1 then '#' || v_rev else '' end;
  -- A late order from a closed period is booked on the first open day.
  v_date := public.fin__open_date(case when v_in_place or not v_has_p or v_p.entry_id is null then v_odate
                                       else public.fin__today() end);

  if jsonb_array_length(v_lines) > 0 and (v_gross > 0 or v_cogs > 0) then
    v_entry := public.fin__write_entry(case when v_in_place then v_p.entry_id end, v_date,
      case when v_c.earns_revenue then 'Sales ' else 'Shipment ' end || v_label,
      'channel_order', null, v_ref, v_lines);
    delete from public.fin_inventory_moves where entry_id = v_entry;
    insert into public.fin_inventory_moves (date, product_id, qty, unit_cost, value, source, entry_id, note)
    select v_date, e.component_id, -sum(e.qty), max(e.unit_cost), -sum(round(e.qty * e.unit_cost, 2)),
           'channel_order', v_entry, v_label
      from public.fin__explode(v_items) e
     group by e.component_id;
  elsif v_in_place then
    -- Nothing left to book (a free order whose cost was removed).
    perform public.fin__void_entry(v_p.entry_id, 'order value became zero');
    v_entry := v_p.entry_id;
  end if;

  insert into public.fin_order_postings as t
    (channel, order_id, channel_key, state, entry_id, revision, posted_date, order_date, contact_id,
     gross, shipping, tax, cogs, uncosted_lines, fingerprint, updated_at)
  values
    (p_channel, p_order_id, v_c.channel, 'posted', v_entry, v_rev, v_date, v_odate, v_contact,
     v_gross, v_ship, v_tax, v_cogs, coalesce(v_uncosted, 0), v_fp, now())
  on conflict (channel, order_id) do update
     set channel_key = excluded.channel_key, state = 'posted', entry_id = excluded.entry_id,
         revision = excluded.revision, posted_date = excluded.posted_date, order_date = excluded.order_date,
         contact_id = excluded.contact_id, gross = excluded.gross, shipping = excluded.shipping,
         tax = excluded.tax, cogs = excluded.cogs, uncosted_lines = excluded.uncosted_lines,
         fingerprint = excluded.fingerprint, updated_at = now();

  return case when v_has_p then 'updated' else 'posted' end;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin__require(VARIADIC p_roles text[])
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_role text;
begin
  if public.fin__is_system() then
    return;
  end if;
  v_role := public.fin_role();
  if v_role is null then
    raise exception 'Access denied: your account is not registered or has been deactivated.' using errcode = '42501';
  end if;
  if not (v_role = any (p_roles)) then
    raise exception 'Access denied: the "%" role is not allowed to do this.', v_role using errcode = '42501';
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin__unpost_order(p_channel text, p_order_id text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_p public.fin_order_postings%rowtype;
  v_e public.fin_journal_entries%rowtype;
  v_lock date;
  v_rev uuid;
  v_date date;
begin
  select * into v_p from public.fin_order_postings where channel = p_channel and order_id = p_order_id for update;
  if not found or v_p.entry_id is null then
    return;
  end if;
  select * into v_e from public.fin_journal_entries where id = v_p.entry_id;
  if not found or v_e.status = 'void' then
    return;
  end if;
  select lock_date into v_lock from public.fin_settings;

  if v_lock is null or v_e.date > v_lock then
    perform public.fin__void_entry(v_e.id, p_reason);
    return;
  end if;

  v_date := public.fin__open_date(public.fin__today());
  v_rev := public.fin__write_entry(null, v_date,
    'Reversal of ' || v_e.memo || ' (' || p_reason || ')',
    'channel_order', null, v_e.source_ref || '#rev',
    (select jsonb_agg(jsonb_build_object(
              'account_id', l.account_id, 'debit', l.credit, 'credit', l.debit,
              'description', 'Reversal: ' || l.description, 'contact_id', l.contact_id, 'channel', l.channel)
            order by l.line_no)
       from public.fin_journal_lines l where l.entry_id = v_e.id));

  insert into public.fin_inventory_moves (date, product_id, qty, unit_cost, value, source, entry_id, note)
  select v_date, m.product_id, -m.qty, m.unit_cost, -m.value, 'channel_order', v_rev, 'Reversal of ' || m.note
    from public.fin_inventory_moves m where m.entry_id = v_e.id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin__void_entry(p_entry_id uuid, p_reason text, p_check_lock boolean DEFAULT true)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_date date;
  v_status text;
begin
  select date, status into v_date, v_status from public.fin_journal_entries where id = p_entry_id for update;
  if not found or v_status = 'void' then
    return;
  end if;
  if p_check_lock then
    perform public.fin__check_open(v_date);
  end if;
  if exists (select 1 from public.fin_journal_lines where entry_id = p_entry_id and reconciliation_id is not null) then
    raise exception 'This transaction has been reconciled with a bank statement. Undo the reconciliation first.';
  end if;
  update public.fin_journal_entries
     set status = 'void', voided_at = now(), voided_by = (select auth.uid()),
         void_reason = coalesce(p_reason, ''), updated_at = now()
   where id = p_entry_id;
  update public.fin_journal_lines set is_void = true where entry_id = p_entry_id;
  delete from public.fin_inventory_moves where entry_id = p_entry_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin__write_entry(p_entry_id uuid, p_date date, p_memo text, p_source text, p_source_id uuid, p_source_ref text, p_lines jsonb, p_check_lock boolean DEFAULT true)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid := p_entry_id;
  v_old_date date;
  v_count integer;
  v_debit numeric;
  v_credit numeric;
  v_bad integer;
begin
  with src as (
    select public.fin__uuid(e.obj, 'account_id') as account_id,
           round(public.fin__num(e.obj, 'debit') - public.fin__num(e.obj, 'credit'), 2) as net
      from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) as e (obj)
  )
  select count(*) filter (where net <> 0),
         coalesce(sum(net) filter (where net > 0), 0),
         coalesce(-sum(net) filter (where net < 0), 0),
         count(*) filter (where net <> 0 and account_id is null)
    into v_count, v_debit, v_credit, v_bad
    from src;

  if v_bad > 0 then
    raise exception 'Every journal line must have an account.';
  end if;
  if v_count < 2 then
    raise exception 'A journal entry needs at least two lines with an amount.';
  end if;
  if v_debit <> v_credit then
    raise exception 'Journal entry is not balanced: total debit % ≠ total credit %.', v_debit, v_credit;
  end if;

  if exists (
    select 1
      from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) as e (obj)
      left join public.fin_accounts a on a.id = public.fin__uuid(e.obj, 'account_id')
     where public.fin__uuid(e.obj, 'account_id') is not null and a.id is null
  ) then
    raise exception 'The journal entry uses an account that was not found.';
  end if;

  if p_check_lock then
    perform public.fin__check_open(p_date);
  end if;

  if v_id is null then
    insert into public.fin_journal_entries (entry_no, date, memo, source, source_id, source_ref, total, created_by)
    values (public.fin__next_no('journal'), p_date, coalesce(p_memo, ''), p_source, p_source_id, p_source_ref,
            v_debit, (select auth.uid()))
    returning id into v_id;
  else
    select date into v_old_date from public.fin_journal_entries where id = v_id for update;
    if not found then
      raise exception 'Journal entry not found.';
    end if;
    if p_check_lock then
      perform public.fin__check_open(v_old_date);
    end if;
    if exists (select 1 from public.fin_journal_lines where entry_id = v_id and reconciliation_id is not null) then
      raise exception 'This transaction has been reconciled with a bank statement. Undo the reconciliation first.';
    end if;
    update public.fin_journal_entries
       set date = p_date,
           memo = coalesce(p_memo, ''),
           source_ref = coalesce(p_source_ref, source_ref),
           total = v_debit,
           status = 'posted',
           voided_at = null,
           voided_by = null,
           void_reason = '',
           updated_at = now()
     where id = v_id;
    delete from public.fin_journal_lines where entry_id = v_id;
  end if;

  insert into public.fin_journal_lines (entry_id, line_no, date, account_id, debit, credit, description, contact_id, channel)
  select v_id,
         row_number() over (order by ord),
         p_date,
         account_id,
         greatest(net, 0),
         greatest(-net, 0),
         coalesce(description, ''),
         contact_id,
         nullif(channel, '')
    from (
      select e.ord,
             public.fin__uuid(e.obj, 'account_id') as account_id,
             round(public.fin__num(e.obj, 'debit') - public.fin__num(e.obj, 'credit'), 2) as net,
             e.obj ->> 'description' as description,
             public.fin__uuid(e.obj, 'contact_id') as contact_id,
             e.obj ->> 'channel' as channel
        from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) with ordinality as e (obj, ord)
    ) s
   where net <> 0;

  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_adjust_inventory(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_date  date := public.fin__date(p, 'date');
  v_mode  text := coalesce(nullif(public.fin__text(p, 'mode'), ''), 'adjustment');
  v_memo  text := public.fin__text(p, 'memo');
  v_entry uuid;
  v_lines jsonb;
  v_count integer;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_mode not in ('adjustment', 'opening') then
    raise exception 'Unknown adjustment mode.';
  end if;
  perform public.fin__check_open(v_date);

  create temporary table fin__adj on commit drop as
  select pr.id as product_id, pr.sku,
         public.fin__num(e.obj, 'qty') as qty,
         coalesce(nullif(public.fin__num(e.obj, 'unit_cost'), 0), pr.unit_cost) as unit_cost,
         coalesce(pr.inventory_account_id, public.fin__link('inventory')) as inventory_account_id
    from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) as e (obj)
    join public.fin_products pr on pr.id = public.fin__uuid(e.obj, 'product_id')
   where pr.kind = 'goods' and pr.track_inventory and public.fin__num(e.obj, 'qty') <> 0;

  select count(*) into v_count from fin__adj;
  if v_count = 0 then
    drop table fin__adj;
    raise exception 'Enter a quantity for at least one product with tracked stock.';
  end if;

  if v_mode = 'adjustment' then
    select jsonb_agg(x.line) into v_lines
      from (
        select jsonb_build_object('account_id', inventory_account_id,
                                  'debit', sum(round(qty * unit_cost, 2)),
                                  'description', 'Stock adjustment') as line
          from fin__adj group by inventory_account_id
        union all
        select jsonb_build_object('account_id', public.fin__link('inventory_adjustment'),
                                  'credit', sum(round(qty * unit_cost, 2)),
                                  'description', 'Stock adjustment')
          from fin__adj
      ) x;
    if (select coalesce(sum(round(qty * unit_cost, 2)), 0) from fin__adj) <> 0 then
      v_entry := public.fin__write_entry(null, v_date,
        'Stock adjustment' || coalesce(' · ' || nullif(v_memo, ''), ''),
        'inventory_adjustment', null, null, v_lines);
    end if;
  end if;

  insert into public.fin_inventory_moves (date, product_id, qty, unit_cost, value, source, entry_id, note)
  select v_date, product_id, qty, unit_cost, round(qty * unit_cost, 2),
         case when v_mode = 'opening' then 'opening' else 'adjustment' end, v_entry, v_memo
    from fin__adj;

  drop table fin__adj;
  perform public.fin__log('create', 'inventory_adjustment', coalesce(v_entry::text, ''),
    case when v_mode = 'opening' then 'Record opening stock' else 'Stock adjustment' end
      || ' (' || v_count || ' products)', p);
  return v_entry;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_admin_create_user(p_email text, p_full_name text, p_role text, p_password text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_name  text := btrim(coalesce(p_full_name, ''));
  v_id    uuid;
  v_fresh boolean := false;
begin
  perform public.fin__require('owner', 'admin');
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'Invalid email address.';
  end if;
  if p_role not in ('owner', 'admin', 'accountant', 'viewer') then
    raise exception 'Unknown role.';
  end if;
  if p_role in ('owner', 'admin') and not public.fin__is_system() and public.fin_role() <> 'owner' then
    raise exception 'Only an owner can add an owner or admin.' using errcode = '42501';
  end if;
  if exists (select 1 from public.fin_members where lower(email) = v_email) then
    raise exception 'User % is already registered.', v_email;
  end if;

  select id into v_id from auth.users where lower(email) = v_email and deleted_at is null limit 1;
  if v_id is null then
    perform public.fin__check_password(p_password);
    v_id := gen_random_uuid();
    v_fresh := true;
    insert into auth.users (
      instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
      raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
      confirmation_token, recovery_token, email_change_token_new, email_change)
    values (
      '00000000-0000-0000-0000-000000000000', v_id, 'authenticated', 'authenticated', v_email,
      extensions.crypt(p_password, extensions.gen_salt('bf', 10)), now(),
      jsonb_build_object('provider', 'email', 'providers', jsonb_build_array('email')),
      jsonb_build_object('full_name', v_name), now(), now(), '', '', '', '');
    insert into auth.identities (id, user_id, provider_id, provider, identity_data, created_at, updated_at)
    values (gen_random_uuid(), v_id, v_id::text, 'email',
            jsonb_build_object('sub', v_id::text, 'email', v_email, 'email_verified', true, 'phone_verified', false),
            now(), now());
  end if;

  insert into public.fin_members (user_id, email, full_name, role, must_change_password, created_by)
  values (v_id, v_email, v_name, p_role, v_fresh, (select auth.uid()));

  perform public.fin__log('create', 'member', v_id::text, 'Add user ' || v_email || ' (' || p_role || ')', null);
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_admin_reset_password(p_user_id uuid, p_password text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_old public.fin_members%rowtype;
begin
  perform public.fin__require('owner', 'admin');
  select * into v_old from public.fin_members where user_id = p_user_id for update;
  if not found then
    raise exception 'User not found.';
  end if;
  if not public.fin__is_system() and public.fin_role() <> 'owner' and v_old.role in ('owner', 'admin') then
    raise exception 'Only an owner can reset the password of an owner or admin.' using errcode = '42501';
  end if;
  perform public.fin__check_password(p_password);
  update auth.users
     set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf', 10)), updated_at = now()
   where id = p_user_id;
  update public.fin_members set must_change_password = true, updated_at = now() where user_id = p_user_id;
  perform public.fin__log('update', 'member', p_user_id::text, 'Reset password ' || v_old.email, null);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_admin_update_member(p_user_id uuid, p_full_name text, p_role text, p_is_active boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_old  public.fin_members%rowtype;
  v_mine text := public.fin_role();
begin
  perform public.fin__require('owner', 'admin');
  select * into v_old from public.fin_members where user_id = p_user_id for update;
  if not found then
    raise exception 'User not found.';
  end if;
  if p_role not in ('owner', 'admin', 'accountant', 'viewer') then
    raise exception 'Unknown role.';
  end if;
  if not public.fin__is_system() and v_mine <> 'owner'
     and (v_old.role in ('owner', 'admin') or p_role in ('owner', 'admin')) then
    raise exception 'Only an owner can change an owner or admin.' using errcode = '42501';
  end if;
  if v_old.role = 'owner' and (p_role <> 'owner' or not p_is_active)
     and not exists (select 1 from public.fin_members
                      where role = 'owner' and is_active and user_id <> p_user_id) then
    raise exception 'There must be at least one active owner.';
  end if;
  update public.fin_members
     set full_name = btrim(coalesce(p_full_name, full_name)), role = p_role, is_active = p_is_active, updated_at = now()
   where user_id = p_user_id;
  perform public.fin__log('update', 'member', p_user_id::text, 'Edit user ' || v_old.email,
    jsonb_build_object('role_before', v_old.role, 'role_after', p_role,
                       'active_before', v_old.is_active, 'active_after', p_is_active));
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_channel_balances()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_result jsonb;
begin
  if not (public.fin__is_system() or public.fin_is_member()) then
    raise exception 'Access denied.' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.sort), '[]'::jsonb) into v_result
    from (
      select c.channel, c.name, c.sort, c.order_channel, c.manual_source, c.auto_post, c.earns_revenue, c.term_days,
             c.receivable_account_id, c.revenue_account_id, c.fee_account_id, c.cogs_account_id,
             coalesce(s.open_orders, 0) as open_orders,
             coalesce(s.open_gross, 0) as open_gross,
             s.oldest_open,
             coalesce(s.posted_orders, 0) as posted_orders,
             (select max(st.date) from public.fin_settlements st where st.channel = c.channel and st.status = 'posted') as last_settlement
        from public.fin_channels c
        left join (
          select op.channel_key,
                 count(*) filter (where op.settlement_id is null and op.gross > 0) as open_orders,
                 sum(op.gross) filter (where op.settlement_id is null) as open_gross,
                 min(op.posted_date) filter (where op.settlement_id is null and op.gross > 0) as oldest_open,
                 count(*) as posted_orders
            from public.fin_order_postings op
           where op.state = 'posted'
           group by op.channel_key
        ) s on s.channel_key = c.channel
    ) x;
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_channel_order(p_channel text, p_order_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_result jsonb;
begin
  if not (public.fin__is_system() or public.fin_is_member()) then
    raise exception 'Access denied.' using errcode = '42501';
  end if;
  select jsonb_build_object(
           'channel', o.channel, 'id', o.id, 'created_at', o.created_at, 'stage', o.stage, 'status', o.status,
           'total', o.total, 'buyer', coalesce(nullif(o.payload ->> 'customer', ''), o.buyer),
           'channel_key', public.fin__channel_key(o.channel, o.payload),
           'shipping', coalesce(nullif(o.payload -> 'finance' ->> 'shipping', '')::numeric, 0),
           'tracking', o.tracking, 'carrier', o.carrier,
           'posting', (select to_jsonb(op) from public.fin_order_postings op
                        where op.channel = o.channel and op.order_id = o.id),
           'lines', coalesce((
             select jsonb_agg(jsonb_build_object(
                      'line_no', l.line_no, 'sku', l.sku, 'raw_sku', l.raw_sku, 'name', l.name, 'qty', l.qty,
                      'unit_price', l.unit_price, 'unit_discount', l.unit_discount,
                      'product_id', pr.id, 'unit_cost', public.fin__unit_cost(pr.id)) order by l.line_no)
               from public.order_lines l
               left join public.fin_products pr on pr.sku = l.sku
              where l.channel = o.channel and l.order_id = o.id), '[]'::jsonb))
    into v_result
    from public.orders o
   where o.channel = p_channel and o.id = p_order_id;
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_channel_orders(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_from   date := public.fin__date(p, 'from');
  v_to     date := public.fin__date(p, 'to');
  v_key    text := nullif(public.fin__text(p, 'channel_key'), '');
  v_state  text := nullif(public.fin__text(p, 'state'), '');
  v_search text := nullif(lower(public.fin__text(p, 'search')), '');
  v_limit  integer := least(greatest(coalesce(nullif(public.fin__text(p, 'limit'), '')::integer, 50), 1), 500);
  v_offset integer := greatest(coalesce(nullif(public.fin__text(p, 'offset'), '')::integer, 0), 0);
  v_result jsonb;
begin
  if not (public.fin__is_system() or public.fin_is_member()) then
    raise exception 'Access denied.' using errcode = '42501';
  end if;

  with base as (
    select o.channel, o.id, o.created_at, (o.created_at at time zone 'Asia/Jakarta')::date as order_date,
           o.stage, o.status, o.total, o.items,
           coalesce(nullif(o.payload ->> 'customer', ''), o.buyer) as buyer,
           public.fin__channel_key(o.channel, o.payload) as channel_key,
           op.state, op.entry_id, op.posted_date, op.gross, op.shipping, op.cogs, op.uncosted_lines,
           op.settlement_id, je.entry_no, st.settle_no
      from public.orders o
      left join public.fin_order_postings op on op.channel = o.channel and op.order_id = o.id
      left join public.fin_journal_entries je on je.id = op.entry_id
      left join public.fin_settlements st on st.id = op.settlement_id
     where (v_from is null or o.created_at >= (v_from::timestamp at time zone 'Asia/Jakarta'))
       and (v_to is null or o.created_at < ((v_to + 1)::timestamp at time zone 'Asia/Jakarta'))
  ),
  filtered as (
    select * from base b
     where (v_key is null or b.channel_key = v_key or (v_key not like 'manual:%' and b.channel = v_key))
       and (v_search is null or lower(b.id) like '%' || v_search || '%' or lower(b.buyer) like '%' || v_search || '%')
       and case v_state
             when 'posted' then b.state = 'posted'
             when 'reversed' then b.state = 'reversed'
             when 'unposted' then b.state is null
             when 'unsettled' then b.state = 'posted' and b.settlement_id is null and b.gross > 0
             when 'uncosted' then b.state = 'posted' and b.uncosted_lines > 0
             else true
           end
  )
  select jsonb_build_object(
           'total', (select count(*) from filtered),
           'summary', (select jsonb_build_object(
                         'orders', count(*),
                         'posted', count(*) filter (where state = 'posted'),
                         'gross', coalesce(sum(gross) filter (where state = 'posted'), 0),
                         'cogs', coalesce(sum(cogs) filter (where state = 'posted'), 0),
                         'unsettled', coalesce(sum(gross) filter (where state = 'posted' and settlement_id is null), 0),
                         'uncosted', count(*) filter (where state = 'posted' and uncosted_lines > 0))
                         from filtered),
           'rows', coalesce((
             select jsonb_agg(to_jsonb(x))
               from (select * from filtered order by created_at desc, id limit v_limit offset v_offset) x), '[]'::jsonb))
    into v_result;
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_delete_account(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_old public.fin_accounts%rowtype;
begin
  perform public.fin__require('owner', 'admin');
  select * into v_old from public.fin_accounts where id = p_id;
  if not found then
    raise exception 'Account not found.';
  end if;
  if v_old.is_system then
    raise exception 'A system account cannot be deleted.';
  end if;
  begin
    delete from public.fin_accounts where id = p_id;
  exception when foreign_key_violation then
    raise exception 'Account % is still used by transactions or settings. Deactivate it instead if it is no longer needed.', v_old.code;
  end;
  perform public.fin__log('delete', 'account', p_id::text, 'Delete account ' || v_old.code || ' ' || v_old.name, to_jsonb(v_old));
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_delete_contact(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_name text;
  v_channel text;
begin
  perform public.fin__require('owner', 'admin');
  select name, channel into v_name, v_channel from public.fin_contacts where id = p_id;
  if not found then
    raise exception 'Contact not found.';
  end if;
  if v_channel is not null then
    raise exception 'A sales channel contact cannot be deleted.';
  end if;
  begin
    delete from public.fin_contacts where id = p_id;
  exception when foreign_key_violation then
    raise exception 'Contact "%" already has transactions. Deactivate it instead if it is no longer needed.', v_name;
  end;
  perform public.fin__log('delete', 'contact', p_id::text, 'Delete contact ' || v_name, null);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_delete_fixed_asset(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_name text;
begin
  perform public.fin__require('owner', 'admin');
  if exists (select 1 from public.fin_depreciations where asset_id = p_id) then
    raise exception 'This asset already has depreciation. Dispose of it instead if it is no longer in use.';
  end if;
  delete from public.fin_fixed_assets where id = p_id returning name into v_name;
  if not found then
    raise exception 'Asset not found.';
  end if;
  perform public.fin__log('delete', 'fixed_asset', p_id::text, 'Delete fixed asset ' || v_name, null);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_delete_product(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_sku text;
begin
  perform public.fin__require('owner', 'admin');
  select sku into v_sku from public.fin_products where id = p_id;
  if not found then
    raise exception 'Product not found.';
  end if;
  begin
    delete from public.fin_products where id = p_id;
  exception when foreign_key_violation then
    raise exception 'Product % already has transactions or is a bundle component. Deactivate it instead if it is no longer sold.', v_sku;
  end;
  perform public.fin__log('delete', 'product', p_id::text, 'Delete product ' || v_sku, null);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_delete_reconciliation(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_r public.fin_reconciliations%rowtype;
begin
  perform public.fin__require('owner', 'admin');
  select * into v_r from public.fin_reconciliations where id = p_id for update;
  if not found then
    raise exception 'Reconciliation not found.';
  end if;
  if exists (select 1 from public.fin_reconciliations
              where account_id = v_r.account_id and statement_date > v_r.statement_date) then
    raise exception 'Only the latest reconciliation can be undone.';
  end if;
  delete from public.fin_reconciliations where id = p_id;
  perform public.fin__log('delete', 'reconciliation', p_id::text,
    'Undo reconciliation as of ' || to_char(v_r.statement_date, 'DD/MM/YYYY'), null);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_delete_tag(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_name text;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if exists (select 1 from public.fin_document_tags where tag_id = p_id) then
    raise exception 'This tag is used on transactions. Archive it instead so it no longer appears in the list.';
  end if;
  delete from public.fin_tags where id = p_id returning name into v_name;
  if v_name is null then
    raise exception 'Tag not found.';
  end if;
  perform public.fin__log('delete', 'tag', p_id::text, 'Delete tag ' || v_name, null);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_recost_channel_sales(p_from date, p_started_at timestamp with time zone, p_limit integer DEFAULT 250)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_lock   date;
  v_n      integer := 0;
  v_remain bigint;
  r        record;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select lock_date into v_lock from public.fin_settings;
  for r in
    select p.channel, p.order_id
      from public.fin_order_postings p
     where p.state = 'posted'
       and p.posted_date >= coalesce(p_from, '-infinity'::date)
       and (v_lock is null or p.posted_date > v_lock)
       and p.updated_at < p_started_at
     order by p.posted_date, p.channel, p.order_id
     limit least(greatest(coalesce(p_limit, 250), 1), 2000)
  loop
    perform public.fin__post_order(r.channel, r.order_id, true);
    -- Touch rows the repost left untouched so the loop always terminates.
    update public.fin_order_postings set updated_at = now()
     where channel = r.channel and order_id = r.order_id and updated_at < p_started_at;
    v_n := v_n + 1;
  end loop;
  select count(*) into v_remain
    from public.fin_order_postings p
   where p.state = 'posted'
     and p.posted_date >= coalesce(p_from, '-infinity'::date)
     and (v_lock is null or p.posted_date > v_lock)
     and p.updated_at < p_started_at;
  if v_remain = 0 then
    perform public.fin__log('update', 'channel_sales', '', 'Recalculate COGS of channel sales since '
      || coalesce(to_char(p_from, 'DD/MM/YYYY'), 'the beginning'), null);
  end if;
  return jsonb_build_object('processed', v_n, 'remaining', v_remain);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_run_depreciation(p_period date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_period date := date_trunc('month', p_period)::date;
  v_date   date := (date_trunc('month', p_period) + interval '1 month - 1 day')::date;
  v_lines  jsonb;
  v_entry  uuid;
  v_count  integer;
  v_total  numeric;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_period > date_trunc('month', public.fin__today())::date then
    raise exception 'Depreciation cannot be run for a future month.';
  end if;
  perform public.fin__check_open(v_date);

  create temporary table fin__dep on commit drop as
  select a.id as asset_id, a.name, a.asset_no, a.accum_account_id, a.expense_account_id,
         least(round((a.cost - a.residual_value) / a.useful_life_months, 2),
               a.cost - a.residual_value - coalesce(d.done, 0)) as amount
    from public.fin_fixed_assets a
    left join (select asset_id, sum(amount) as done from public.fin_depreciations group by asset_id) d
           on d.asset_id = a.id
   where a.status = 'active'
     and a.depreciation_start <= v_period
     and not exists (select 1 from public.fin_depreciations x where x.asset_id = a.id and x.period = v_period)
     and a.cost - a.residual_value - coalesce(d.done, 0) > 0;

  select count(*), coalesce(sum(amount), 0) into v_count, v_total from fin__dep;
  if v_count = 0 then
    drop table fin__dep;
    return jsonb_build_object('assets', 0, 'amount', 0);
  end if;

  select jsonb_agg(x.line) into v_lines
    from (
      select jsonb_build_object('account_id', expense_account_id, 'debit', amount,
                                'description', 'Depreciation ' || asset_no || ' ' || name) as line from fin__dep
      union all
      select jsonb_build_object('account_id', accum_account_id, 'credit', amount,
                                'description', 'Accumulated depreciation ' || asset_no || ' ' || name) from fin__dep
    ) x;

  v_entry := public.fin__write_entry(null, v_date, 'Fixed asset depreciation ' || to_char(v_period, 'MM/YYYY'),
                                     'depreciation', null, null, v_lines);
  insert into public.fin_depreciations (asset_id, period, amount, entry_id)
  select asset_id, v_period, amount, v_entry from fin__dep;
  drop table fin__dep;

  perform public.fin__log('create', 'depreciation', v_entry::text,
    'Depreciation ' || to_char(v_period, 'MM/YYYY') || ' for ' || v_count || ' assets',
    jsonb_build_object('amount', v_total));
  return jsonb_build_object('assets', v_count, 'amount', v_total, 'entry_id', v_entry);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_sales_by_product(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_result jsonb;
begin
  if not (public.fin__is_system() or public.fin_is_member()) then
    raise exception 'Access denied.' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.revenue desc, x.qty desc), '[]'::jsonb) into v_result
    from (
      select s.sku, max(s.name) as name, max(s.kind) as kind,
             sum(s.qty) as qty, sum(s.revenue) as revenue, sum(s.cost) as cost,
             sum(s.revenue) - sum(s.cost) as margin
        from (
          select coalesce(l.sku, l.raw_sku, '(no SKU)') as sku,
                 coalesce(pr.name, l.name) as name, coalesce(pr.kind, '') as kind,
                 l.qty::numeric as qty,
                 case when c.earns_revenue then (l.unit_price - l.unit_discount) * l.qty else 0 end as revenue,
                 coalesce(public.fin__unit_cost(pr.id), 0) * l.qty as cost
            from public.fin_order_postings op
            join public.fin_channels c on c.channel = op.channel_key
            join public.order_lines l on l.channel = op.channel and l.order_id = op.order_id
            left join public.fin_products pr on pr.sku = l.sku
           where op.state = 'posted' and op.posted_date between p_from and p_to
          union all
          select coalesce(pr.sku, '(non-product)'), coalesce(pr.name, dl.description), coalesce(pr.kind, ''),
                 dl.qty, dl.amount, coalesce(public.fin__unit_cost(pr.id), 0) * dl.qty
            from public.fin_document_lines dl
            join public.fin_documents d on d.id = dl.document_id
            left join public.fin_products pr on pr.id = dl.product_id
           where d.doc_type = 'sales_invoice' and d.status <> 'void' and d.date between p_from and p_to
        ) s
       group by s.sku
    ) x;
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_sales_invoices(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_status  text := coalesce(nullif(public.fin__text(p, 'status'), ''), '');
  v_q       text := nullif(lower(btrim(public.fin__text(p, 'q'))), '');
  v_tag     uuid := public.fin__uuid(p, 'tag_id');
  v_channel text := nullif(public.fin__text(p, 'channel'), '');
  v_limit   integer := least(greatest(coalesce(nullif(public.fin__text(p, 'limit'), '')::integer, 50), 1), 500);
  v_offset  integer := greatest(coalesce(nullif(public.fin__text(p, 'offset'), '')::integer, 0), 0);
  v_today   date := (now() at time zone 'Asia/Jakarta')::date;
  v_result  jsonb;
begin
  if not (public.fin__is_system() or public.fin_is_member()) then
    raise exception 'Access denied.' using errcode = '42501';
  end if;

  with docs as (
    select 'invoice'::text as kind, d.id::text as id, d.doc_no as number,
           nullif(coalesce(nullif(d.reference, ''), d.memo), '') as ref,
           d.date, d.due_date, c.name as customer, d.status, d.balance_due, d.total, d.created_at,
           coalesce((select array_agg(t.name order by lower(t.name))
                       from public.fin_document_tags dt join public.fin_tags t on t.id = dt.tag_id
                      where dt.document_id = d.id), '{}') as tags,
           null::text as channel
      from public.fin_documents d
      left join public.fin_contacts c on c.id = d.contact_id
     where d.doc_type = 'sales_invoice'
       and v_channel is null
       and (v_tag is null or exists (select 1 from public.fin_document_tags dt where dt.document_id = d.id and dt.tag_id = v_tag))
       and (v_q is null or lower(d.doc_no) like '%' || v_q || '%' or lower(d.reference) like '%' || v_q || '%'
            or lower(d.memo) like '%' || v_q || '%' or lower(coalesce(c.name, '')) like '%' || v_q || '%')
  ),
  orders as (
    select 'order'::text as kind, op.channel || ':' || op.order_id as id, op.order_id as number,
           ch.name as ref, op.order_date as date, op.order_date + ch.term_days as due_date,
           coalesce(nullif(o.payload ->> 'customer', ''), nullif(o.buyer, ''), ch.name) as customer,
           case when op.state = 'reversed' then 'void' else 'paid' end as status,
           0::numeric as balance_due, op.gross as total, o.created_at,
           array[ch.name] as tags, op.channel_key as channel
      from public.fin_order_postings op
      join public.fin_channels ch on ch.channel = op.channel_key
      left join public.orders o on o.channel = op.channel and o.id = op.order_id
     where v_tag is null
       and (v_channel is null or op.channel_key = v_channel)
       and (v_q is null or lower(op.order_id) like '%' || v_q || '%' or lower(ch.name) like '%' || v_q || '%'
            or lower(coalesce(nullif(o.payload ->> 'customer', ''), o.buyer, '')) like '%' || v_q || '%')
  ),
  combined as (select * from docs union all select * from orders),
  filtered as (
    select * from combined e
     where case v_status
             when '' then true
             when 'unpaid' then e.status in ('open', 'partial')
             when 'overdue' then e.status in ('open', 'partial') and e.due_date < v_today
             else e.status = v_status
           end
  ),
  -- The three cards Jurnal shows, over everything regardless of the filters.
  stats as (
    select
      (select count(*) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial')) as unpaid_count,
      (select coalesce(sum(d.balance_due), 0) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial')) as unpaid_amount,
      (select count(*) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial') and d.due_date < v_today) as overdue_count,
      (select coalesce(sum(d.balance_due), 0) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial') and d.due_date < v_today) as overdue_amount,
      (select count(*) from public.fin_payment_allocations pa
         join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted' and pm.date >= v_today - 30
         join public.fin_documents d on d.id = pa.document_id and d.doc_type = 'sales_invoice')
      + (select count(*) from public.fin_order_postings op where op.state = 'posted' and op.order_date >= v_today - 30) as received_count,
      (select coalesce(sum(pa.amount), 0) from public.fin_payment_allocations pa
         join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted' and pm.date >= v_today - 30
         join public.fin_documents d on d.id = pa.document_id and d.doc_type = 'sales_invoice')
      + (select coalesce(sum(op.gross), 0) from public.fin_order_postings op where op.state = 'posted' and op.order_date >= v_today - 30) as received_amount
  )
  select jsonb_build_object(
           'total', (select count(*) from filtered),
           'stats', (select to_jsonb(s) from stats s),
           'rows', coalesce((
             select jsonb_agg(jsonb_build_object(
                      'kind', x.kind, 'id', x.id, 'number', x.number, 'ref', x.ref, 'date', x.date,
                      'due_date', x.due_date, 'customer', x.customer, 'status', x.status,
                      'balance_due', x.balance_due, 'total', x.total, 'tags', to_jsonb(x.tags), 'channel', x.channel)
                      order by x.date desc, x.created_at desc, x.number desc)
               from (select * from filtered order by date desc, created_at desc, number desc
                      limit v_limit offset v_offset) x), '[]'::jsonb))
    into v_result;
  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_account(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid := public.fin__uuid(p, 'id');
  v_code text := public.fin__text(p, 'code');
  v_name text := public.fin__text(p, 'name');
  v_category text := public.fin__text(p, 'category');
  v_active boolean := public.fin__bool(p, 'is_active', true);
  v_old public.fin_accounts%rowtype;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_code = '' or v_name = '' then
    raise exception 'Account code and name are required.';
  end if;
  if not exists (select 1 from public.fin_account_categories where key = v_category) then
    raise exception 'Unknown account category.';
  end if;
  if exists (select 1 from public.fin_accounts where code = v_code and id is distinct from v_id) then
    raise exception 'Account code % is already in use.', v_code;
  end if;

  if v_id is null then
    insert into public.fin_accounts (code, name, category, description, is_active, bank_name, bank_account_no, bank_account_holder)
    values (v_code, v_name, v_category, public.fin__text(p, 'description'), v_active,
            public.fin__text(p, 'bank_name'), public.fin__text(p, 'bank_account_no'), public.fin__text(p, 'bank_account_holder'))
    returning id into v_id;
    perform public.fin__log('create', 'account', v_id::text, 'New account ' || v_code || ' ' || v_name, p);
  else
    select * into v_old from public.fin_accounts where id = v_id for update;
    if not found then
      raise exception 'Account not found.';
    end if;
    if v_old.category <> v_category and exists (select 1 from public.fin_journal_lines where account_id = v_id) then
      if (select class from public.fin_account_categories where key = v_old.category)
         <> (select class from public.fin_account_categories where key = v_category) then
        raise exception 'An account with transactions can only move to a category of the same kind (asset to asset, expense to expense, and so on).';
      end if;
    end if;
    if not v_active and (v_old.is_system or exists (select 1 from public.fin_account_links where account_id = v_id)) then
      raise exception 'This account is used by automatic posting and cannot be deactivated. Change it in Account mapping first.';
    end if;
    update public.fin_accounts
       set code = v_code, name = v_name, category = v_category,
           description = public.fin__text(p, 'description'), is_active = v_active,
           bank_name = public.fin__text(p, 'bank_name'),
           bank_account_no = public.fin__text(p, 'bank_account_no'),
           bank_account_holder = public.fin__text(p, 'bank_account_holder'),
           updated_at = now()
     where id = v_id;
    perform public.fin__log('update', 'account', v_id::text, 'Edit account ' || v_code || ' ' || v_name,
      jsonb_build_object('before', to_jsonb(v_old), 'after', p));
  end if;
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_channel(p jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_channel text := public.fin__text(p, 'channel');
begin
  perform public.fin__require('owner', 'admin');
  update public.fin_channels
     set name = coalesce(nullif(public.fin__text(p, 'name'), ''), name),
         receivable_account_id = coalesce(public.fin__uuid(p, 'receivable_account_id'), receivable_account_id),
         revenue_account_id = coalesce(public.fin__uuid(p, 'revenue_account_id'), revenue_account_id),
         fee_account_id = coalesce(public.fin__uuid(p, 'fee_account_id'), fee_account_id),
         cogs_account_id = case when p ? 'cogs_account_id' then public.fin__uuid(p, 'cogs_account_id') else cogs_account_id end,
         term_days = coalesce(nullif(public.fin__text(p, 'term_days'), '')::integer, term_days),
         auto_post = public.fin__bool(p, 'auto_post', auto_post)
   where channel = v_channel;
  if not found then
    raise exception 'Sales channel not found.';
  end if;
  -- Account or switch changes apply to every order of the channel.
  perform public.fin__reset_channel_sync();
  perform public.fin__log('update', 'channel', v_channel, 'Edit channel settings ' || v_channel, p);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_contact(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid := public.fin__uuid(p, 'id');
  v_name text := public.fin__text(p, 'name');
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_name = '' then
    raise exception 'Contact name is required.';
  end if;
  if not (public.fin__bool(p, 'is_customer', false) or public.fin__bool(p, 'is_supplier', false)
          or public.fin__bool(p, 'is_employee', false) or public.fin__bool(p, 'is_other', false)) then
    raise exception 'Choose at least one contact type (customer, vendor, employee or other).';
  end if;
  if v_id is null then
    insert into public.fin_contacts (name, company, is_customer, is_supplier, is_employee, is_other,
                                     email, phone, address, npwp, notes, is_active)
    values (v_name, public.fin__text(p, 'company'),
            public.fin__bool(p, 'is_customer', false), public.fin__bool(p, 'is_supplier', false),
            public.fin__bool(p, 'is_employee', false), public.fin__bool(p, 'is_other', false),
            public.fin__text(p, 'email'), public.fin__text(p, 'phone'), public.fin__text(p, 'address'),
            public.fin__text(p, 'npwp'), public.fin__text(p, 'notes'), public.fin__bool(p, 'is_active', true))
    returning id into v_id;
    perform public.fin__log('create', 'contact', v_id::text, 'New contact ' || v_name, null);
  else
    update public.fin_contacts
       set name = v_name, company = public.fin__text(p, 'company'),
           is_customer = public.fin__bool(p, 'is_customer', false),
           is_supplier = public.fin__bool(p, 'is_supplier', false),
           is_employee = public.fin__bool(p, 'is_employee', false),
           is_other = public.fin__bool(p, 'is_other', false),
           email = public.fin__text(p, 'email'), phone = public.fin__text(p, 'phone'),
           address = public.fin__text(p, 'address'), npwp = public.fin__text(p, 'npwp'),
           notes = public.fin__text(p, 'notes'), is_active = public.fin__bool(p, 'is_active', true),
           updated_at = now()
     where id = v_id;
    if not found then
      raise exception 'Contact not found.';
    end if;
    perform public.fin__log('update', 'contact', v_id::text, 'Edit contact ' || v_name, null);
  end if;
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_document(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id       uuid := public.fin__uuid(p, 'id');
  v_type     text := public.fin__text(p, 'doc_type');
  v_date     date := public.fin__date(p, 'date');
  v_due      date := public.fin__date(p, 'due_date');
  v_contact  uuid := public.fin__uuid(p, 'contact_id');
  v_cash     uuid := public.fin__uuid(p, 'cash_account_id');
  v_to       uuid := public.fin__uuid(p, 'to_account_id');
  v_incl     boolean := public.fin__bool(p, 'price_includes_tax', false);
  v_new      boolean := v_id is null;
  v_old      public.fin_documents%rowtype;
  v_no       text;
  v_control  uuid;
  v_subtotal numeric := 0;
  v_tax      numeric := 0;
  v_total    numeric := 0;
  v_paid     numeric := 0;
  v_status   text;
  v_lines    jsonb := '[]'::jsonb;
  v_entry    uuid;
  v_cname    text;
  v_memo     text;
  v_count    integer := 0;
  r          record;
  v_product  public.fin_products%rowtype;
  v_account  uuid;
  v_qty      numeric;
  v_price    numeric;
  v_disc     numeric;
  v_tax_id   uuid;
  v_rate     numeric;
  v_gross    numeric;
  v_amount   numeric;
  v_ltax     numeric;
  v_is_sale  boolean;
  v_cat      text;
begin
  perform public.fin__require('owner', 'admin', 'accountant');

  if v_type not in ('sales_invoice', 'purchase_invoice', 'expense', 'receive_money', 'spend_money', 'transfer') then
    raise exception 'Unknown transaction type.';
  end if;
  v_is_sale := v_type in ('sales_invoice', 'receive_money');

  if not v_new then
    select * into v_old from public.fin_documents where id = v_id for update;
    if not found then
      raise exception 'Transaction not found.';
    end if;
    if v_old.status = 'void' then
      raise exception 'A void transaction cannot be edited.';
    end if;
    if v_old.doc_type <> v_type then
      raise exception 'The transaction type cannot be changed.';
    end if;
    perform public.fin__check_open(v_old.date);
    v_paid := v_old.amount_paid;
  end if;
  perform public.fin__check_open(v_date);

  -- Rules per type -----------------------------------------------------------
  if v_type = 'sales_invoice' and v_contact is null then
    raise exception 'Choose a customer for the sales invoice.';
  end if;
  if v_type = 'purchase_invoice' and v_contact is null then
    raise exception 'Choose a vendor for the purchase invoice.';
  end if;
  if v_type in ('receive_money', 'spend_money', 'transfer') and v_cash is null then
    raise exception 'Choose a cash/bank account.';
  end if;
  if v_type = 'expense' and v_cash is null and v_contact is null then
    raise exception 'An expense paid later needs a beneficiary (contact) so it is recorded as a payable.';
  end if;
  if v_type = 'transfer' then
    if v_to is null or v_to = v_cash then
      raise exception 'Choose a transfer destination account different from the source account.';
    end if;
  else
    v_to := null;
  end if;
  if v_type in ('sales_invoice', 'purchase_invoice') then
    v_cash := null;
  end if;

  for v_account in select unnest(array[v_cash, v_to]) loop
    if v_account is not null then
      select category into v_cat from public.fin_accounts where id = v_account and is_active;
      if v_cat is null or v_cat not in ('cash_bank', 'credit_card') then
        raise exception 'The payment account must be an active account in the Cash & bank or Credit card category.';
      end if;
    end if;
  end loop;

  if v_contact is not null then
    select name into v_cname from public.fin_contacts where id = v_contact;
    if v_cname is null then
      raise exception 'Contact not found.';
    end if;
  end if;

  if not v_new and v_paid > 0 and v_old.cash_account_id is null and v_type in ('sales_invoice', 'purchase_invoice', 'expense') then
    if v_contact is distinct from v_old.contact_id then
      raise exception 'The contact cannot be changed because this transaction has already received payments.';
    end if;
    if v_type = 'expense' and v_cash is not null then
      raise exception 'This expense already has payments, so how it is paid cannot be changed.';
    end if;
  end if;

  -- Header -------------------------------------------------------------------
  if v_new then
    v_no := public.fin__next_no(v_type);
    insert into public.fin_documents (doc_type, doc_no, date, created_by)
    values (v_type, v_no, v_date, (select auth.uid()))
    returning id into v_id;
  else
    v_no := v_old.doc_no;
  end if;

  -- Lines --------------------------------------------------------------------
  delete from public.fin_document_lines where document_id = v_id;

  if v_type = 'transfer' then
    v_subtotal := round(public.fin__num(p, 'amount'), 2);
  else
    for r in
      select e.obj, e.ord
        from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) with ordinality as e (obj, ord)
       order by e.ord
    loop
      v_account := public.fin__uuid(r.obj, 'account_id');
      v_price := public.fin__num(r.obj, 'unit_price');
      v_qty := public.fin__num(r.obj, 'qty');
      v_disc := public.fin__num(r.obj, 'discount_pct');
      v_tax_id := public.fin__uuid(r.obj, 'tax_id');
      v_product := null;
      if public.fin__uuid(r.obj, 'product_id') is not null then
        select * into v_product from public.fin_products where id = public.fin__uuid(r.obj, 'product_id');
        if v_product.id is null then
          raise exception 'Line %: product not found.', r.ord;
        end if;
      end if;

      -- An untouched row in the form is not an error, just nothing.
      if v_account is null and v_product.id is null and v_price = 0 and public.fin__text(r.obj, 'description') = '' then
        continue;
      end if;
      if v_qty = 0 then
        v_qty := 1;
      end if;
      if v_qty < 0 or v_price < 0 then
        raise exception 'Line %: quantity and price cannot be negative.', r.ord;
      end if;
      if v_disc < 0 or v_disc > 100 then
        raise exception 'Line %: discount must be between 0 and 100%%.', r.ord;
      end if;

      if v_account is null and v_product.id is not null then
        if v_type = 'sales_invoice' then
          v_account := coalesce(v_product.sales_account_id, public.fin__link('sales'));
        elsif v_type = 'purchase_invoice' and v_product.kind = 'goods' and v_product.track_inventory then
          v_account := coalesce(v_product.inventory_account_id, public.fin__link('inventory'));
        end if;
      end if;
      if v_account is null then
        raise exception 'Line %: choose an account.', r.ord;
      end if;
      if v_type = 'purchase_invoice' and v_product.kind = 'bundle' then
        raise exception 'Line %: a bundle cannot be purchased. Record the purchase of its components.', r.ord;
      end if;

      v_gross := round(v_qty * v_price * (1 - v_disc / 100), 2);
      v_rate := 0;
      if v_tax_id is not null then
        select rate into v_rate from public.fin_taxes where id = v_tax_id;
        if v_rate is null then
          raise exception 'Line %: tax not found.', r.ord;
        end if;
      end if;
      if v_tax_id is null then
        v_amount := v_gross;
        v_ltax := 0;
      elsif v_incl then
        v_ltax := round(v_gross * v_rate / (100 + v_rate), 0);
        v_amount := v_gross - v_ltax;
      else
        v_amount := v_gross;
        v_ltax := round(v_gross * v_rate / 100, 0);
      end if;

      v_count := v_count + 1;
      insert into public.fin_document_lines (document_id, line_no, product_id, account_id, description, qty,
                                             unit_price, discount_pct, tax_id, amount, tax_amount)
      values (v_id, v_count, v_product.id, v_account,
              coalesce(nullif(public.fin__text(r.obj, 'description'), ''), v_product.name, ''),
              v_qty, v_price, v_disc, v_tax_id, v_amount, v_ltax);
      v_subtotal := v_subtotal + v_amount;
      v_tax := v_tax + v_ltax;
    end loop;
    if v_count = 0 then
      raise exception 'Add at least one transaction line.';
    end if;
  end if;

  v_total := v_subtotal + v_tax;
  if v_total <= 0 then
    raise exception 'The transaction total must be greater than zero.';
  end if;
  if v_paid > v_total then
    raise exception 'The new total (%) is less than the payments already received (%).', v_total, v_paid;
  end if;

  -- Journal ------------------------------------------------------------------
  v_memo := public.fin__doc_label(v_type) || ' ' || v_no
            || coalesce(' · ' || v_cname, '')
            || coalesce(' · ' || nullif(public.fin__text(p, 'memo'), ''), '');

  if v_type = 'transfer' then
    v_lines := jsonb_build_array(
      jsonb_build_object('account_id', v_to, 'debit', v_total, 'description', 'Transfer in'),
      jsonb_build_object('account_id', v_cash, 'credit', v_total, 'description', 'Transfer out'));
    v_status := 'paid';
    v_paid := v_total;
  else
    -- Income or cost lines, one per document line.
    select coalesce(jsonb_agg(jsonb_build_object(
             'account_id', l.account_id,
             case when v_is_sale then 'credit' else 'debit' end, l.amount,
             'description', l.description,
             'contact_id', v_contact) order by l.line_no), '[]'::jsonb)
      into v_lines
      from public.fin_document_lines l
     where l.document_id = v_id;

    -- Tax, per tax account.
    v_lines := v_lines || coalesce((
      select jsonb_agg(jsonb_build_object(
               'account_id', t.account_id,
               case when v_is_sale then 'credit' else 'debit' end, t.amount,
               'description', t.name))
        from (
          select case when v_is_sale then tx.sales_account_id else tx.purchase_account_id end as account_id,
                 tx.name, sum(l.tax_amount) as amount
            from public.fin_document_lines l
            join public.fin_taxes tx on tx.id = l.tax_id
           where l.document_id = v_id and l.tax_amount <> 0
           group by 1, 2
        ) t), '[]'::jsonb);

    -- The other side: receivable, payable or cash.
    if v_type = 'sales_invoice' then
      v_control := coalesce(v_old.control_account_id, public.fin__link('ar'));
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_control, 'debit', v_total, 'description', 'Receivable ' || v_no, 'contact_id', v_contact));
    elsif v_type = 'purchase_invoice' or (v_type = 'expense' and v_cash is null) then
      v_control := coalesce(v_old.control_account_id, public.fin__link('ap'));
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_control, 'credit', v_total, 'description', 'Payable ' || v_no, 'contact_id', v_contact));
    elsif v_type = 'receive_money' then
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_cash, 'debit', v_total, 'description', 'Receive money ' || v_no, 'contact_id', v_contact));
    else
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_cash, 'credit', v_total, 'description', public.fin__doc_label(v_type) || ' ' || v_no,
        'contact_id', v_contact));
    end if;

    -- Cost of goods sold.
    if v_type = 'sales_invoice' then
      v_lines := v_lines || coalesce((
        select jsonb_agg(x.line)
          from (
            select jsonb_build_object('account_id', e.cogs_account_id, 'debit', sum(round(e.qty * e.unit_cost, 2)),
                                      'description', 'COGS ' || v_no) as line
              from public.fin__explode((
                     select jsonb_agg(jsonb_build_object('product_id', l.product_id, 'qty', l.qty))
                       from public.fin_document_lines l
                      where l.document_id = v_id and l.product_id is not null)) e
             group by e.cogs_account_id
            union all
            select jsonb_build_object('account_id', e.inventory_account_id, 'credit', sum(round(e.qty * e.unit_cost, 2)),
                                      'description', 'Inventory out ' || v_no)
              from public.fin__explode((
                     select jsonb_agg(jsonb_build_object('product_id', l.product_id, 'qty', l.qty))
                       from public.fin_document_lines l
                      where l.document_id = v_id and l.product_id is not null)) e
             group by e.inventory_account_id
          ) x), '[]'::jsonb);
    end if;

    if v_cash is not null then
      v_status := 'paid';
      v_paid := v_total;
    else
      v_status := case when v_paid = 0 then 'open' when v_paid < v_total then 'partial' else 'paid' end;
    end if;
  end if;

  v_entry := public.fin__write_entry(v_old.journal_entry_id, v_date, v_memo, 'document', v_id, null, v_lines);

  -- Stock -------------------------------------------------------------------
  delete from public.fin_inventory_moves where entry_id = v_entry;
  if v_type = 'sales_invoice' then
    insert into public.fin_inventory_moves (date, product_id, qty, unit_cost, value, source, entry_id, note)
    select v_date, e.component_id, -sum(e.qty), max(e.unit_cost), -sum(round(e.qty * e.unit_cost, 2)),
           'document', v_entry, v_no
      from public.fin__explode((
             select jsonb_agg(jsonb_build_object('product_id', l.product_id, 'qty', l.qty))
               from public.fin_document_lines l
              where l.document_id = v_id and l.product_id is not null)) e
     group by e.component_id;
  elsif v_type = 'purchase_invoice' then
    insert into public.fin_inventory_moves (date, product_id, qty, unit_cost, value, source, entry_id, note)
    select v_date, l.product_id, sum(l.qty), round(sum(l.amount) / sum(l.qty), 2), sum(l.amount),
           'document', v_entry, v_no
      from public.fin_document_lines l
      join public.fin_products pr on pr.id = l.product_id and pr.kind = 'goods' and pr.track_inventory
      join public.fin_accounts a on a.id = l.account_id and a.category = 'inventory'
     where l.document_id = v_id
     group by l.product_id;
  end if;

  update public.fin_documents
     set date = v_date,
         due_date = case when v_type in ('sales_invoice', 'purchase_invoice') or (v_type = 'expense' and v_cash is null)
                         then coalesce(v_due, v_date) end,
         contact_id = v_contact,
         cash_account_id = v_cash,
         to_account_id = v_to,
         control_account_id = v_control,
         status = v_status,
         price_includes_tax = v_incl,
         subtotal = v_subtotal,
         tax_total = v_tax,
         total = v_total,
         amount_paid = v_paid,
         reference = public.fin__text(p, 'reference'),
         memo = public.fin__text(p, 'memo'),
         journal_entry_id = v_entry,
         updated_at = now()
   where id = v_id;

  perform public.fin__log(case when v_new then 'create' else 'update' end, v_type, v_id::text,
    case when v_new then 'Create ' else 'Edit ' end || public.fin__doc_label(v_type) || ' ' || v_no,
    jsonb_build_object('total', v_total, 'contact', v_cname,
                       'total_before', case when v_new then null else v_old.total end));
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_fixed_asset(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id       uuid := public.fin__uuid(p, 'id');
  v_name     text := public.fin__text(p, 'name');
  v_acquired date := public.fin__date(p, 'acquired_date');
  v_start    date := public.fin__date(p, 'depreciation_start');
  v_cost     numeric := round(public.fin__num(p, 'cost'), 2);
  v_residual numeric := round(public.fin__num(p, 'residual_value'), 2);
  v_life     integer := nullif(public.fin__text(p, 'useful_life_months'), '')::integer;
  v_done     numeric;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_name = '' or v_acquired is null then
    raise exception 'Asset name and acquisition date are required.';
  end if;
  if v_cost <= 0 or coalesce(v_life, 0) <= 0 then
    raise exception 'Acquisition cost and useful life must be greater than zero.';
  end if;
  if v_residual < 0 or v_residual >= v_cost then
    raise exception 'Residual value must be less than the acquisition cost.';
  end if;
  if public.fin__uuid(p, 'asset_account_id') is null or public.fin__uuid(p, 'accum_account_id') is null
     or public.fin__uuid(p, 'expense_account_id') is null then
    raise exception 'Choose the asset account, the accumulated depreciation account and the depreciation expense account.';
  end if;
  v_start := date_trunc('month', coalesce(v_start, v_acquired))::date;

  if v_id is null then
    insert into public.fin_fixed_assets (asset_no, name, asset_account_id, accum_account_id, expense_account_id,
                                         acquired_date, cost, residual_value, useful_life_months, depreciation_start,
                                         notes, created_by)
    values (public.fin__next_no('fixed_asset'), v_name, public.fin__uuid(p, 'asset_account_id'),
            public.fin__uuid(p, 'accum_account_id'), public.fin__uuid(p, 'expense_account_id'),
            v_acquired, v_cost, v_residual, v_life, v_start, public.fin__text(p, 'notes'), (select auth.uid()))
    returning id into v_id;
    perform public.fin__log('create', 'fixed_asset', v_id::text, 'New fixed asset ' || v_name, p);
  else
    select coalesce(sum(amount), 0) into v_done from public.fin_depreciations where asset_id = v_id;
    if v_done > v_cost - v_residual then
      raise exception 'The depreciable amount (%) is less than the depreciation already posted (%).',
        v_cost - v_residual, v_done;
    end if;
    update public.fin_fixed_assets
       set name = v_name, asset_account_id = public.fin__uuid(p, 'asset_account_id'),
           accum_account_id = public.fin__uuid(p, 'accum_account_id'),
           expense_account_id = public.fin__uuid(p, 'expense_account_id'),
           acquired_date = v_acquired, cost = v_cost, residual_value = v_residual,
           useful_life_months = v_life, depreciation_start = v_start, notes = public.fin__text(p, 'notes')
     where id = v_id;
    if not found then
      raise exception 'Asset not found.';
    end if;
    perform public.fin__log('update', 'fixed_asset', v_id::text, 'Edit fixed asset ' || v_name, p);
  end if;
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_journal(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid := public.fin__uuid(p, 'id');
  v_source text;
  v_status text;
  v_new boolean := v_id is null;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if not v_new then
    select source, status into v_source, v_status from public.fin_journal_entries where id = v_id;
    if not found then
      raise exception 'Journal entry not found.';
    end if;
    if v_source <> 'manual' then
      raise exception 'This journal entry was created automatically from another transaction. Edit the source transaction instead.';
    end if;
    if v_status = 'void' then
      raise exception 'A void journal entry cannot be edited.';
    end if;
  end if;
  v_id := public.fin__write_entry(v_id, public.fin__date(p, 'date'), public.fin__text(p, 'memo'),
                                  'manual', null, null, p -> 'lines');
  perform public.fin__log(case when v_new then 'create' else 'update' end, 'journal', v_id::text,
    'Journal entry ' || (select entry_no from public.fin_journal_entries where id = v_id), p);
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_opening_balances(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid;
  v_date date := public.fin__date(p, 'date');
  v_lines jsonb;
  v_diff numeric;
begin
  perform public.fin__require('owner', 'admin');
  if v_date is null then
    select books_start_date - 1 into v_date from public.fin_settings;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'account_id', l.account_id, 'debit', l.debit, 'credit', l.credit, 'description', 'Opening balance')), '[]'::jsonb),
         coalesce(sum(coalesce(l.debit, 0) - coalesce(l.credit, 0)), 0)
    into v_lines, v_diff
    from jsonb_to_recordset(coalesce(p -> 'lines', '[]'::jsonb)) as l (account_id uuid, debit numeric, credit numeric)
   where coalesce(l.debit, 0) <> coalesce(l.credit, 0);

  select id into v_id from public.fin_journal_entries where source = 'opening' order by created_at limit 1;

  if jsonb_array_length(v_lines) = 0 then
    if v_id is not null then
      perform public.fin__void_entry(v_id, 'Opening balances cleared');
    end if;
    perform public.fin__log('update', 'opening', coalesce(v_id::text, ''), 'Opening balances cleared', null);
    return v_id;
  end if;

  if v_diff <> 0 then
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_id', public.fin__link('opening_equity'),
      'debit', greatest(-v_diff, 0), 'credit', greatest(v_diff, 0),
      'description', 'Opening balance offset'));
  end if;

  v_id := public.fin__write_entry(v_id, v_date, 'Opening balance', 'opening', null, null, v_lines);
  perform public.fin__log('update', 'opening', v_id::text, 'Save opening balances as of ' || to_char(v_date, 'DD/MM/YYYY'), null);
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_payment(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_dir     text := public.fin__text(p, 'direction');
  v_date    date := public.fin__date(p, 'date');
  v_cash    uuid := public.fin__uuid(p, 'cash_account_id');
  v_id      uuid;
  v_no      text;
  v_total   numeric := 0;
  v_lines   jsonb := '[]'::jsonb;
  v_contact uuid;
  v_cat     text;
  v_entry   uuid;
  v_doc     public.fin_documents%rowtype;
  r         record;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_dir not in ('in', 'out') then
    raise exception 'Unknown payment direction.';
  end if;
  perform public.fin__check_open(v_date);
  select category into v_cat from public.fin_accounts where id = v_cash and is_active;
  if v_cat is null or v_cat not in ('cash_bank', 'credit_card') then
    raise exception 'Choose an active cash/bank account.';
  end if;

  v_no := public.fin__next_no(case when v_dir = 'in' then 'payment_in' else 'payment_out' end);
  insert into public.fin_payments (pay_no, direction, date, cash_account_id, amount, reference, memo, created_by)
  values (v_no, v_dir, v_date, v_cash, 1, public.fin__text(p, 'reference'), public.fin__text(p, 'memo'), (select auth.uid()))
  returning id into v_id;

  for r in
    select public.fin__uuid(e.obj, 'document_id') as document_id,
           round(public.fin__num(e.obj, 'amount'), 2) as amount
      from jsonb_array_elements(coalesce(p -> 'allocations', '[]'::jsonb)) as e (obj)
  loop
    if r.amount = 0 then
      continue;
    end if;
    if r.amount < 0 then
      raise exception 'The payment amount cannot be negative.';
    end if;
    select * into v_doc from public.fin_documents where id = r.document_id for update;
    if not found then
      raise exception 'Invoice not found.';
    end if;
    if v_dir = 'in' and v_doc.doc_type <> 'sales_invoice' then
      raise exception '% is not a sales invoice.', v_doc.doc_no;
    end if;
    if v_dir = 'out' and not (v_doc.doc_type = 'purchase_invoice' or (v_doc.doc_type = 'expense' and v_doc.cash_account_id is null)) then
      raise exception '% is not a bill that can be paid.', v_doc.doc_no;
    end if;
    if v_doc.status not in ('open', 'partial') then
      raise exception '% is already paid or void.', v_doc.doc_no;
    end if;
    if r.amount > v_doc.balance_due then
      raise exception 'Payment for % (%) exceeds the balance due (%).', v_doc.doc_no, r.amount, v_doc.balance_due;
    end if;
    if v_contact is null then
      v_contact := v_doc.contact_id;
    elsif v_contact is distinct from v_doc.contact_id then
      raise exception 'One payment can only cover invoices from the same contact.';
    end if;

    insert into public.fin_payment_allocations (payment_id, document_id, amount) values (v_id, v_doc.id, r.amount);
    update public.fin_documents
       set amount_paid = amount_paid + r.amount,
           status = case when amount_paid + r.amount >= total then 'paid' else 'partial' end,
           updated_at = now()
     where id = v_doc.id;

    v_total := v_total + r.amount;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_id', v_doc.control_account_id,
      case when v_dir = 'in' then 'credit' else 'debit' end, r.amount,
      'description', 'Payment ' || v_doc.doc_no,
      'contact_id', v_doc.contact_id));
  end loop;

  if v_total <= 0 then
    raise exception 'Enter a payment amount for at least one invoice.';
  end if;

  v_lines := v_lines || jsonb_build_array(jsonb_build_object(
    'account_id', v_cash,
    case when v_dir = 'in' then 'debit' else 'credit' end, v_total,
    'description', case when v_dir = 'in' then 'Receive payment ' else 'Pay bill ' end || v_no,
    'contact_id', v_contact));

  v_entry := public.fin__write_entry(null, v_date,
    case when v_dir = 'in' then 'Receive payment ' else 'Purchase payment ' end || v_no
      || coalesce(' · ' || (select name from public.fin_contacts where id = v_contact), ''),
    'payment', v_id, null, v_lines);

  update public.fin_payments
     set amount = v_total, contact_id = v_contact, journal_entry_id = v_entry
   where id = v_id;

  perform public.fin__log('create', 'payment', v_id::text,
    case when v_dir = 'in' then 'Receive payment ' else 'Pay bill ' end || v_no,
    jsonb_build_object('amount', v_total));
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_product(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid := public.fin__uuid(p, 'id');
  v_sku text := public.fin__text(p, 'sku');
  v_name text := public.fin__text(p, 'name');
  v_kind text := coalesce(nullif(public.fin__text(p, 'kind'), ''), 'goods');
  v_track boolean;
  v_old_cost numeric;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_sku = '' or v_name = '' then
    raise exception 'SKU and product name are required.';
  end if;
  if v_kind not in ('goods', 'service', 'bundle') then
    raise exception 'Unknown product type.';
  end if;
  if exists (select 1 from public.fin_products where sku = v_sku and id is distinct from v_id) then
    raise exception 'SKU % is already used by another product.', v_sku;
  end if;
  -- Only goods carry stock of their own; a bundle moves its components.
  v_track := v_kind = 'goods' and public.fin__bool(p, 'track_inventory', true);

  if v_id is null then
    insert into public.fin_products (sku, name, kind, unit, sell_price, buy_price, unit_cost, track_inventory,
                                     sales_account_id, cogs_account_id, inventory_account_id, is_active,
                                     category, min_stock)
    values (v_sku, v_name, v_kind, coalesce(nullif(public.fin__text(p, 'unit'), ''), 'pcs'),
            public.fin__num(p, 'sell_price'), public.fin__num(p, 'buy_price'), public.fin__num(p, 'unit_cost'), v_track,
            public.fin__uuid(p, 'sales_account_id'), public.fin__uuid(p, 'cogs_account_id'),
            public.fin__uuid(p, 'inventory_account_id'), public.fin__bool(p, 'is_active', true),
            btrim(public.fin__text(p, 'category')), greatest(public.fin__num(p, 'min_stock'), 0))
    returning id into v_id;
    perform public.fin__log('create', 'product', v_id::text, 'New product ' || v_sku, null);
  else
    select unit_cost into v_old_cost from public.fin_products where id = v_id for update;
    if not found then
      raise exception 'Product not found.';
    end if;
    update public.fin_products
       set sku = v_sku, name = v_name, kind = v_kind,
           unit = coalesce(nullif(public.fin__text(p, 'unit'), ''), 'pcs'),
           sell_price = public.fin__num(p, 'sell_price'), buy_price = public.fin__num(p, 'buy_price'),
           unit_cost = public.fin__num(p, 'unit_cost'), track_inventory = v_track,
           sales_account_id = public.fin__uuid(p, 'sales_account_id'),
           cogs_account_id = public.fin__uuid(p, 'cogs_account_id'),
           inventory_account_id = public.fin__uuid(p, 'inventory_account_id'),
           is_active = public.fin__bool(p, 'is_active', true),
           -- Callers that predate these fields leave them as they are.
           category = case when p ? 'category' then btrim(public.fin__text(p, 'category')) else category end,
           min_stock = case when p ? 'min_stock' then greatest(public.fin__num(p, 'min_stock'), 0) else min_stock end,
           updated_at = now()
     where id = v_id;
    perform public.fin__log('update', 'product', v_id::text, 'Edit product ' || v_sku,
      case when v_old_cost <> public.fin__num(p, 'unit_cost')
           then jsonb_build_object('unit_cost_before', v_old_cost, 'unit_cost_after', public.fin__num(p, 'unit_cost')) end);
  end if;

  delete from public.fin_product_components where bundle_id = v_id;
  if v_kind = 'bundle' then
    insert into public.fin_product_components (bundle_id, component_id, qty)
    select v_id, c.component_id, c.qty
      from jsonb_to_recordset(coalesce(p -> 'components', '[]'::jsonb)) as c (component_id uuid, qty numeric)
     where c.component_id is not null and coalesce(c.qty, 0) > 0;
    if exists (
      select 1 from public.fin_product_components pc
        join public.fin_products cp on cp.id = pc.component_id
       where pc.bundle_id = v_id and cp.kind = 'bundle'
    ) then
      raise exception 'A bundle component cannot be another bundle.';
    end if;
  end if;
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_reconciliation(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_account uuid := public.fin__uuid(p, 'account_id');
  v_date    date := public.fin__date(p, 'statement_date');
  v_balance numeric := round(public.fin__num(p, 'statement_balance'), 2);
  v_ids     bigint[];
  v_prior   numeric;
  v_picked  numeric;
  v_found   integer;
  v_id      uuid;
  v_code    text;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select code into v_code from public.fin_accounts where id = v_account and category in ('cash_bank', 'credit_card');
  if v_code is null then
    raise exception 'Only cash/bank accounts can be reconciled.';
  end if;
  if v_date is null then
    raise exception 'Bank statement date is required.';
  end if;
  if exists (select 1 from public.fin_reconciliations where account_id = v_account and statement_date >= v_date) then
    raise exception 'This account already has a reconciliation on or after that date.';
  end if;

  select coalesce(array_agg(x::bigint), '{}') into v_ids
    from jsonb_array_elements_text(coalesce(p -> 'line_ids', '[]'::jsonb)) as x;

  select coalesce(sum(debit - credit), 0) into v_prior
    from public.fin_journal_lines
   where account_id = v_account and not is_void and reconciliation_id is not null;
  select coalesce(sum(debit - credit), 0), count(*) into v_picked, v_found
    from public.fin_journal_lines
   where id = any (v_ids) and account_id = v_account and not is_void
     and reconciliation_id is null and date <= v_date;
  if v_found <> coalesce(array_length(v_ids, 1), 0) then
    raise exception 'Some of the selected lines are not valid for this reconciliation. Reload the page.';
  end if;
  if v_prior + v_picked <> v_balance then
    raise exception 'Not matched yet: the reconciled balance is % but the bank statement balance is % (difference %).',
      v_prior + v_picked, v_balance, v_balance - v_prior - v_picked;
  end if;

  insert into public.fin_reconciliations (account_id, statement_date, statement_balance, note, created_by)
  values (v_account, v_date, v_balance, public.fin__text(p, 'note'), (select auth.uid()))
  returning id into v_id;
  update public.fin_journal_lines set reconciliation_id = v_id where id = any (v_ids);

  perform public.fin__log('create', 'reconciliation', v_id::text,
    'Reconcile account ' || v_code || ' as of ' || to_char(v_date, 'DD/MM/YYYY'),
    jsonb_build_object('statement_balance', v_balance, 'lines', v_found));
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_settings(p jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_old public.fin_settings%rowtype;
  v_start date := public.fin__date(p, 'books_start_date');
begin
  perform public.fin__require('owner', 'admin');
  select * into v_old from public.fin_settings for update;
  update public.fin_settings
     set company_name = coalesce(nullif(public.fin__text(p, 'company_name'), ''), company_name),
         legal_name = case when p ? 'legal_name' then public.fin__text(p, 'legal_name') else legal_name end,
         npwp = case when p ? 'npwp' then public.fin__text(p, 'npwp') else npwp end,
         address = case when p ? 'address' then public.fin__text(p, 'address') else address end,
         phone = case when p ? 'phone' then public.fin__text(p, 'phone') else phone end,
         email = case when p ? 'email' then public.fin__text(p, 'email') else email end,
         books_start_date = coalesce(v_start, books_start_date),
         fiscal_year_start_month = coalesce(nullif(public.fin__text(p, 'fiscal_year_start_month'), '')::integer, fiscal_year_start_month),
         is_pkp = public.fin__bool(p, 'is_pkp', is_pkp),
         channel_tax_id = case when p ? 'channel_tax_id' then public.fin__uuid(p, 'channel_tax_id') else channel_tax_id end,
         channel_auto_post = public.fin__bool(p, 'channel_auto_post', channel_auto_post),
         updated_at = now(), updated_by = (select auth.uid());
  -- These decide which orders are booked and how, so every order is looked at again.
  if exists (
    select 1 from public.fin_settings s
     where s.books_start_date is distinct from v_old.books_start_date
        or s.is_pkp is distinct from v_old.is_pkp
        or s.channel_tax_id is distinct from v_old.channel_tax_id
        or s.channel_auto_post is distinct from v_old.channel_auto_post
  ) then
    delete from public.fin_state where key = 'channel_sync';
  end if;
  perform public.fin__log('update', 'settings', '', 'Edit company settings',
    jsonb_build_object('before', to_jsonb(v_old), 'after', p));
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_settlement(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id      uuid := public.fin__uuid(p, 'id');
  v_new     boolean := v_id is null;
  v_key     text := public.fin__text(p, 'channel');
  v_date    date := public.fin__date(p, 'date');
  v_cash    uuid := public.fin__uuid(p, 'cash_account_id');
  v_net     numeric := round(public.fin__num(p, 'net_amount'), 2);
  v_fee     numeric := 0;
  v_gross   numeric;
  v_c       public.fin_channels%rowtype;
  v_old     public.fin_settlements%rowtype;
  v_no      text;
  v_cat     text;
  v_lines   jsonb;
  v_entry   uuid;
  v_alloc   numeric := 0;
  v_through date := public.fin__date(p, 'mark_through');
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select * into v_c from public.fin_channels where channel = v_key;
  if not found then
    raise exception 'Choose a sales channel.';
  end if;
  if not v_new then
    select * into v_old from public.fin_settlements where id = v_id for update;
    if not found then
      raise exception 'Payout not found.';
    end if;
    if v_old.status = 'void' then
      raise exception 'A void payout cannot be edited.';
    end if;
    perform public.fin__check_open(v_old.date);
  end if;
  perform public.fin__check_open(v_date);

  select category into v_cat from public.fin_accounts where id = v_cash and is_active;
  if v_cat is null or v_cat <> 'cash_bank' then
    raise exception 'Choose the cash/bank account that receives the funds.';
  end if;
  if v_net < 0 then
    raise exception 'Funds received cannot be negative.';
  end if;

  select coalesce(sum(round(public.fin__num(e.obj, 'amount'), 2)), 0) into v_fee
    from jsonb_array_elements(coalesce(p -> 'fees', '[]'::jsonb)) as e (obj)
   where public.fin__num(e.obj, 'amount') <> 0;
  if exists (
    select 1 from jsonb_array_elements(coalesce(p -> 'fees', '[]'::jsonb)) as e (obj)
     where public.fin__num(e.obj, 'amount') < 0
        or (public.fin__num(e.obj, 'amount') <> 0 and public.fin__uuid(e.obj, 'account_id') is null)
  ) then
    raise exception 'Every deduction needs an account and a positive amount.';
  end if;
  v_gross := v_net + v_fee;
  if v_gross <= 0 then
    raise exception 'Enter the funds received or the deductions.';
  end if;

  if v_new then
    v_no := public.fin__next_no('settlement');
    insert into public.fin_settlements (settle_no, channel, date, cash_account_id, gross_amount, fee_total, created_by)
    values (v_no, v_key, v_date, v_cash, v_gross, v_fee, (select auth.uid()))
    returning id into v_id;
  else
    v_no := v_old.settle_no;
    update public.fin_order_postings set settlement_id = null where settlement_id = v_id;
  end if;

  delete from public.fin_settlement_fees where settlement_id = v_id;
  insert into public.fin_settlement_fees (settlement_id, account_id, description, amount)
  select v_id, public.fin__uuid(e.obj, 'account_id'), public.fin__text(e.obj, 'description'),
         round(public.fin__num(e.obj, 'amount'), 2)
    from jsonb_array_elements(coalesce(p -> 'fees', '[]'::jsonb)) with ordinality as e (obj, ord)
   where public.fin__num(e.obj, 'amount') <> 0
   order by e.ord;

  -- Sales this payout covers (same receivable account only).
  update public.fin_order_postings op
     set settlement_id = v_id
    from jsonb_array_elements(coalesce(p -> 'orders', '[]'::jsonb)) as e (obj),
         public.fin_channels oc
   where op.channel = e.obj ->> 'channel' and op.order_id = e.obj ->> 'order_id'
     and oc.channel = op.channel_key and oc.receivable_account_id = v_c.receivable_account_id
     and op.state = 'posted' and op.settlement_id is null;
  if v_through is not null then
    update public.fin_order_postings op
       set settlement_id = v_id
      from public.fin_channels oc
     where oc.channel = op.channel_key and oc.receivable_account_id = v_c.receivable_account_id
       and op.channel_key = v_key
       and op.state = 'posted' and op.settlement_id is null and op.posted_date <= v_through;
  end if;

  -- Credit the receivable per customer where the covered sales say whose it
  -- was; whatever is left belongs to the channel itself.
  select coalesce(sum(gross), 0) into v_alloc from public.fin_order_postings where settlement_id = v_id;

  select jsonb_agg(x.line) into v_lines
    from (
      select jsonb_build_object('account_id', v_cash, 'debit', v_net,
                                'description', 'Payout ' || v_c.name || ' ' || v_no, 'channel', v_key) as line
      union all
      select jsonb_build_object('account_id', f.account_id, 'debit', f.amount,
                                'description', coalesce(nullif(f.description, ''), 'Deduction ' || v_c.name),
                                'channel', v_key)
        from public.fin_settlement_fees f where f.settlement_id = v_id
      union all
      select jsonb_build_object('account_id', v_c.receivable_account_id, 'credit', s.amount,
                                'description', 'Receivable settlement ' || v_c.name || ' ' || v_no,
                                'contact_id', s.contact_id, 'channel', v_key)
        from (
          select op.contact_id, sum(op.gross) as amount
            from public.fin_order_postings op
           where op.settlement_id = v_id and v_alloc <= v_gross
           group by op.contact_id
        ) s
      union all
      select jsonb_build_object('account_id', v_c.receivable_account_id,
                                'credit', v_gross - case when v_alloc <= v_gross then v_alloc else 0 end,
                                'description', 'Receivable settlement ' || v_c.name || ' ' || v_no,
                                'contact_id', v_c.contact_id, 'channel', v_key)
    ) x;

  v_entry := public.fin__write_entry(v_old.journal_entry_id, v_date,
    'Payout ' || v_c.name || ' ' || v_no || coalesce(' · ' || nullif(public.fin__text(p, 'memo'), ''), ''),
    'settlement', v_id, null, v_lines);

  update public.fin_settlements
     set channel = v_key, date = v_date, cash_account_id = v_cash, gross_amount = v_gross, fee_total = v_fee,
         period_from = public.fin__date(p, 'period_from'), period_to = public.fin__date(p, 'period_to'),
         reference = public.fin__text(p, 'reference'), memo = public.fin__text(p, 'memo'),
         journal_entry_id = v_entry
   where id = v_id;

  perform public.fin__log(case when v_new then 'create' else 'update' end, 'settlement', v_id::text,
    case when v_new then 'Record ' else 'Edit ' end || 'payout ' || v_c.name || ' ' || v_no,
    jsonb_build_object('net', v_net, 'fees', v_fee, 'gross', v_gross));
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_tag(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id   uuid := public.fin__uuid(p, 'id');
  v_name text := btrim(public.fin__text(p, 'name'));
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_name = '' then
    raise exception 'Tag name is required.';
  end if;
  if exists (select 1 from public.fin_tags t where lower(t.name) = lower(v_name) and t.id is distinct from v_id) then
    raise exception 'Tag "%" already exists.', v_name;
  end if;
  if v_id is null then
    insert into public.fin_tags (name, is_active) values (v_name, public.fin__bool(p, 'is_active', true))
    returning id into v_id;
    perform public.fin__log('create', 'tag', v_id::text, 'New tag ' || v_name, null);
  else
    update public.fin_tags set name = v_name, is_active = public.fin__bool(p, 'is_active', true) where id = v_id;
    if not found then
      raise exception 'Tag not found.';
    end if;
    perform public.fin__log('update', 'tag', v_id::text, 'Edit tag ' || v_name, null);
  end if;
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_save_tax(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid := public.fin__uuid(p, 'id');
  v_name text := public.fin__text(p, 'name');
begin
  perform public.fin__require('owner', 'admin');
  if v_name = '' then
    raise exception 'Tax name is required.';
  end if;
  if exists (select 1 from public.fin_taxes where lower(name) = lower(v_name) and id is distinct from v_id) then
    raise exception 'Tax "%" already exists.', v_name;
  end if;
  if v_id is null then
    insert into public.fin_taxes (name, rate, sales_account_id, purchase_account_id, is_active)
    values (v_name, public.fin__num(p, 'rate'),
            coalesce(public.fin__uuid(p, 'sales_account_id'), public.fin__link('vat_out')),
            coalesce(public.fin__uuid(p, 'purchase_account_id'), public.fin__link('vat_in')),
            public.fin__bool(p, 'is_active', true))
    returning id into v_id;
  else
    update public.fin_taxes
       set name = v_name, rate = public.fin__num(p, 'rate'),
           sales_account_id = coalesce(public.fin__uuid(p, 'sales_account_id'), sales_account_id),
           purchase_account_id = coalesce(public.fin__uuid(p, 'purchase_account_id'), purchase_account_id),
           is_active = public.fin__bool(p, 'is_active', true)
     where id = v_id;
    if not found then
      raise exception 'Tax not found.';
    end if;
  end if;
  perform public.fin__log('save', 'tax', v_id::text, 'Save tax ' || v_name, p);
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_set_account_link(p_key text, p_account_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_label text;
begin
  perform public.fin__require('owner', 'admin');
  if not exists (select 1 from public.fin_accounts where id = p_account_id and is_active) then
    raise exception 'Account not found or inactive.';
  end if;
  update public.fin_account_links set account_id = p_account_id where key = p_key returning label into v_label;
  if not found then
    raise exception 'Unknown account mapping "%".', p_key;
  end if;
  perform public.fin__log('update', 'account_link', p_key, 'Edit account mapping: ' || v_label,
    jsonb_build_object('account_id', p_account_id));
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_set_document_tags(p_document_id uuid, p_tag_ids uuid[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_doc public.fin_documents;
  v_ids uuid[] := coalesce(p_tag_ids, '{}');
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select * into v_doc from public.fin_documents where id = p_document_id;
  if not found then
    raise exception 'Transaction not found.';
  end if;
  if exists (select 1 from unnest(v_ids) i where not exists (select 1 from public.fin_tags t where t.id = i)) then
    raise exception 'Tag not found.';
  end if;
  delete from public.fin_document_tags where document_id = p_document_id and tag_id <> all (v_ids);
  insert into public.fin_document_tags (document_id, tag_id)
  select p_document_id, i from unnest(v_ids) i on conflict do nothing;
  perform public.fin__log('update', 'document', p_document_id::text,
    'Tags ' || v_doc.doc_no || ': ' || coalesce((
      select string_agg(t.name, ', ' order by t.name) from public.fin_tags t where t.id = any (v_ids)), '(none)'), null);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_set_fixed_asset_status(p_id uuid, p_status text, p_date date DEFAULT NULL::date)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_name text;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if p_status not in ('active', 'disposed') then
    raise exception 'Unknown asset status.';
  end if;
  update public.fin_fixed_assets
     set status = p_status,
         disposed_date = case when p_status = 'disposed' then coalesce(p_date, public.fin__today()) end
   where id = p_id
  returning name into v_name;
  if not found then
    raise exception 'Asset not found.';
  end if;
  perform public.fin__log('update', 'fixed_asset', p_id::text,
    case when p_status = 'disposed' then 'Dispose fixed asset ' else 'Reactivate fixed asset ' end || v_name, null);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_set_lock_date(p_date date)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_old date;
begin
  perform public.fin__require('owner', 'admin');
  select lock_date into v_old from public.fin_settings for update;
  if p_date is not null and p_date >= public.fin__today() then
    raise exception 'The lock date must be before today.';
  end if;
  update public.fin_settings set lock_date = p_date, updated_at = now(), updated_by = (select auth.uid());
  perform public.fin__log('update', 'lock_date', '',
    case when p_date is null then 'Unlock all periods'
         else 'Lock books up to ' || to_char(p_date, 'DD/MM/YYYY') end,
    jsonb_build_object('before', v_old, 'after', p_date));
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_void_depreciation(p_period date)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_period date := date_trunc('month', p_period)::date;
  v_entry  uuid;
begin
  perform public.fin__require('owner', 'admin');
  if exists (select 1 from public.fin_depreciations where period > v_period) then
    raise exception 'Void the depreciation of later months first.';
  end if;
  for v_entry in select distinct entry_id from public.fin_depreciations where period = v_period loop
    perform public.fin__void_entry(v_entry, 'Depreciation voided');
  end loop;
  delete from public.fin_depreciations where period = v_period;
  perform public.fin__log('void', 'depreciation', '', 'Void depreciation ' || to_char(v_period, 'MM/YYYY'), null);
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_void_document(p_id uuid, p_reason text DEFAULT ''::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_doc public.fin_documents%rowtype;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select * into v_doc from public.fin_documents where id = p_id for update;
  if not found then
    raise exception 'Transaction not found.';
  end if;
  if v_doc.status = 'void' then
    return;
  end if;
  if exists (
    select 1 from public.fin_payment_allocations pa
      join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted'
     where pa.document_id = p_id
  ) then
    raise exception 'This transaction already has payments. Void the payments first.';
  end if;
  perform public.fin__void_entry(v_doc.journal_entry_id, p_reason);
  update public.fin_documents
     set status = 'void', amount_paid = 0, voided_at = now(), void_reason = coalesce(p_reason, ''), updated_at = now()
   where id = p_id;
  perform public.fin__log('void', v_doc.doc_type, p_id::text,
    'Void ' || public.fin__doc_label(v_doc.doc_type) || ' ' || v_doc.doc_no,
    jsonb_build_object('reason', p_reason, 'total', v_doc.total));
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_void_journal(p_id uuid, p_reason text DEFAULT ''::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_source text;
  v_no text;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select source, entry_no into v_source, v_no from public.fin_journal_entries where id = p_id;
  if not found then
    raise exception 'Journal entry not found.';
  end if;
  if v_source not in ('manual', 'opening') then
    raise exception 'This journal entry was created automatically from another transaction. Void the source transaction instead.';
  end if;
  perform public.fin__void_entry(p_id, p_reason);
  perform public.fin__log('void', 'journal', p_id::text, 'Void journal entry ' || v_no,
    jsonb_build_object('reason', p_reason));
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_void_payment(p_id uuid, p_reason text DEFAULT ''::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_pay public.fin_payments%rowtype;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select * into v_pay from public.fin_payments where id = p_id for update;
  if not found then
    raise exception 'Payment not found.';
  end if;
  if v_pay.status = 'void' then
    return;
  end if;
  perform public.fin__void_entry(v_pay.journal_entry_id, p_reason);

  update public.fin_documents d
     set amount_paid = d.amount_paid - pa.amount,
         status = case when d.amount_paid - pa.amount <= 0 then 'open' else 'partial' end,
         updated_at = now()
    from public.fin_payment_allocations pa
   where pa.payment_id = p_id and d.id = pa.document_id;

  update public.fin_payments
     set status = 'void', voided_at = now(), void_reason = coalesce(p_reason, '')
   where id = p_id;
  perform public.fin__log('void', 'payment', p_id::text, 'Void payment ' || v_pay.pay_no,
    jsonb_build_object('reason', p_reason, 'amount', v_pay.amount));
end;
$function$;

CREATE OR REPLACE FUNCTION public.fin_void_settlement(p_id uuid, p_reason text DEFAULT ''::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_s public.fin_settlements%rowtype;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select * into v_s from public.fin_settlements where id = p_id for update;
  if not found then
    raise exception 'Payout not found.';
  end if;
  if v_s.status = 'void' then
    return;
  end if;
  perform public.fin__void_entry(v_s.journal_entry_id, p_reason);
  update public.fin_order_postings set settlement_id = null where settlement_id = p_id;
  update public.fin_settlements
     set status = 'void', voided_at = now(), void_reason = coalesce(p_reason, '')
   where id = p_id;
  perform public.fin__log('void', 'settlement', p_id::text, 'Void payout ' || v_s.settle_no,
    jsonb_build_object('reason', p_reason, 'gross', v_s.gross_amount));
end;
$function$;

