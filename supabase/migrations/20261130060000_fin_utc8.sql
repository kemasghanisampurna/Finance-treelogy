-- =============================================================================
-- Treelogy Finance · 19 · One clock: UTC+8
-- -----------------------------------------------------------------------------
-- Treelogy works on Bali time, and the omnichannel system dates every order on
-- UTC+8: Shopee, Tokopedia, TikTok Shop and Shopify all report UTC+8 in their
-- seller centres, typed-in sales are dated on the Bali bench (omnichannel
-- src/clock.js). Finance used WIB (UTC+7), so an order placed between 23:00 and
-- midnight WIB was booked a day earlier than its invoice, and two orders of
-- 1 Nov (UTC+8) fell before the books start.
--
-- Every function that reads the clock now uses Asia/Makassar (WITA, UTC+8): order
-- dates, "today" for due dates, lock dates and reports. Only the zone name changes.
-- Channel sales are booked again on their UTC+8 date by the next sync run.
-- Functions: fin__post_order, fin__today, fin_channel_orders, fin_contact_balances, fin_dashboard, fin_document_stats, fin_sales_invoices.
-- =============================================================================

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
    v_odate := (v_o.created_at at time zone 'Asia/Makassar')::date;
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

CREATE OR REPLACE FUNCTION public.fin__today()
 RETURNS date
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select (now() at time zone 'Asia/Makassar')::date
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
    select o.channel, o.id, o.created_at, (o.created_at at time zone 'Asia/Makassar')::date as order_date,
           o.stage, o.status, o.total, o.items,
           coalesce(nullif(o.payload ->> 'customer', ''), o.buyer) as buyer,
           public.fin__channel_key(o.channel, o.payload) as channel_key,
           op.state, op.entry_id, op.posted_date, op.gross, op.shipping, op.cogs, op.uncosted_lines,
           op.settlement_id, je.entry_no, st.settle_no
      from public.orders o
      left join public.fin_order_postings op on op.channel = o.channel and op.order_id = o.id
      left join public.fin_journal_entries je on je.id = op.entry_id
      left join public.fin_settlements st on st.id = op.settlement_id
     where (v_from is null or o.created_at >= (v_from::timestamp at time zone 'Asia/Makassar'))
       and (v_to is null or o.created_at < ((v_to + 1)::timestamp at time zone 'Asia/Makassar'))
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

CREATE OR REPLACE FUNCTION public.fin_contact_balances()
 RETURNS TABLE(contact_id uuid, receivable numeric, payable numeric)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select x.contact_id, sum(x.receivable), sum(x.payable)
    from (
      select i.contact_id, i.balance as receivable, 0::numeric as payable
        from public.fin__open_items('receivable', (now() at time zone 'Asia/Makassar')::date) i
      union all
      select i.contact_id, 0, i.balance
        from public.fin__open_items('payable', (now() at time zone 'Asia/Makassar')::date) i
    ) x
   where x.contact_id is not null
   group by x.contact_id
$function$;

CREATE OR REPLACE FUNCTION public.fin_dashboard(p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  with span as (
    select p_from as d_from, p_to as d_to,
           (p_from - (p_to - p_from + 1))::date as prev_from, (p_from - 1)::date as prev_to,
           (now() at time zone 'Asia/Makassar')::date as today
  ),
  bal as (
    select b.* from public.fin_account_balances(null, (select today from span)) b
  ),
  pl as (
    select
      coalesce(sum(l.credit - l.debit) filter (where a.category = 'revenue' and l.date between s.d_from and s.d_to), 0) as revenue,
      coalesce(sum(l.debit - l.credit) filter (where a.category = 'cogs' and l.date between s.d_from and s.d_to), 0) as cogs,
      coalesce(sum(l.debit - l.credit) filter (where a.category = 'expense' and l.date between s.d_from and s.d_to), 0) as expense,
      coalesce(sum(l.credit - l.debit) filter (where a.category = 'other_income' and l.date between s.d_from and s.d_to), 0)
        - coalesce(sum(l.debit - l.credit) filter (where a.category = 'other_expense' and l.date between s.d_from and s.d_to), 0) as other_net,
      coalesce(sum(l.credit - l.debit) filter (where a.category = 'revenue' and l.date between s.prev_from and s.prev_to), 0) as prev_revenue,
      coalesce(sum(l.debit - l.credit) filter (where a.category = 'cogs' and l.date between s.prev_from and s.prev_to), 0) as prev_cogs,
      coalesce(sum(l.debit - l.credit) filter (where a.category = 'expense' and l.date between s.prev_from and s.prev_to), 0) as prev_expense,
      coalesce(sum(l.credit - l.debit) filter (where a.category = 'other_income' and l.date between s.prev_from and s.prev_to), 0)
        - coalesce(sum(l.debit - l.credit) filter (where a.category = 'other_expense' and l.date between s.prev_from and s.prev_to), 0) as prev_other_net
      from span s
      left join public.fin_journal_lines l on not l.is_void and l.date between s.prev_from and s.d_to
      left join public.fin_accounts a on a.id = l.account_id
     group by s.d_from
  )
  select jsonb_build_object(
    'period', (select jsonb_build_object('from', d_from, 'to', d_to, 'prev_from', prev_from, 'prev_to', prev_to) from span),
    'pl', (select to_jsonb(pl) from pl),
    'cash_accounts', coalesce((
      select jsonb_agg(jsonb_build_object('account_id', account_id, 'code', code, 'name', name, 'balance', closing) order by code)
        from bal where category = 'cash_bank' and (is_active or closing <> 0)), '[]'::jsonb),
    'cash_total', coalesce((select sum(closing) from bal where category = 'cash_bank'), 0),
    'receivable_total', coalesce((select sum(closing) from bal where category = 'accounts_receivable'), 0),
    'payable_total', coalesce((select -sum(closing) from bal where category in ('accounts_payable', 'credit_card')), 0),
    'inventory_total', coalesce((select sum(closing) from bal where category = 'inventory'), 0),
    'receivables', coalesce((
      select jsonb_agg(jsonb_build_object('account_id', account_id, 'code', code, 'name', name, 'balance', closing) order by code)
        from bal where category = 'accounts_receivable' and closing <> 0), '[]'::jsonb),
    'overdue_invoices', (
      select jsonb_build_object('count', count(*), 'amount', coalesce(sum(balance_due), 0))
        from public.fin_documents
       where doc_type = 'sales_invoice' and status in ('open', 'partial') and due_date < (select today from span)),
    'open_invoices', (
      select jsonb_build_object('count', count(*), 'amount', coalesce(sum(balance_due), 0))
        from public.fin_documents where doc_type = 'sales_invoice' and status in ('open', 'partial')),
    'overdue_bills', (
      select jsonb_build_object('count', count(*), 'amount', coalesce(sum(balance_due), 0))
        from public.fin_documents
       where doc_type in ('purchase_invoice', 'expense') and status in ('open', 'partial') and due_date < (select today from span)),
    'open_bills', (
      select jsonb_build_object('count', count(*), 'amount', coalesce(sum(balance_due), 0))
        from public.fin_documents where doc_type in ('purchase_invoice', 'expense') and status in ('open', 'partial')),
    'monthly', coalesce((
      select jsonb_agg(to_jsonb(m) order by m.month)
        from public.fin_monthly_pl(
               (date_trunc('month', (select d_to from span)) - interval '11 months')::date,
               (select d_to from span)) m), '[]'::jsonb),
    'channels', coalesce((
      select jsonb_agg(to_jsonb(c) order by c.gross desc)
        from public.fin_sales_by_channel((select d_from from span), (select d_to from span)) c
       where c.orders > 0), '[]'::jsonb),
    'top_expenses', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.amount desc)
        from (
          select a.id as account_id, a.code, a.name, sum(l.debit - l.credit) as amount
            from public.fin_journal_lines l
            join public.fin_accounts a on a.id = l.account_id and a.category in ('expense', 'other_expense')
           where not l.is_void and l.date between (select d_from from span) and (select d_to from span)
           group by a.id, a.code, a.name
          having sum(l.debit - l.credit) > 0
           order by 4 desc
           limit 8
        ) x), '[]'::jsonb),
    'uncosted_orders', (select count(*) from public.fin_order_postings where state = 'posted' and uncosted_lines > 0),
    'sync', (select value from public.fin_state where key = 'channel_sync'),
    'lock_date', (select lock_date from public.fin_settings),
    'books_start_date', (select books_start_date from public.fin_settings)
  )
$function$;

CREATE OR REPLACE FUNCTION public.fin_document_stats(p_types text[])
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  with t as (select (now() at time zone 'Asia/Makassar')::date as today)
  select jsonb_build_object(
    'open_count', count(*) filter (where d.status in ('open', 'partial')),
    'open_amount', coalesce(sum(d.balance_due) filter (where d.status in ('open', 'partial')), 0),
    'overdue_count', count(*) filter (where d.status in ('open', 'partial') and d.due_date < t.today),
    'overdue_amount', coalesce(sum(d.balance_due) filter (where d.status in ('open', 'partial') and d.due_date < t.today), 0),
    'month_count', count(*) filter (where d.status <> 'void' and d.date >= date_trunc('month', t.today)),
    'month_total', coalesce(sum(d.total) filter (where d.status <> 'void' and d.date >= date_trunc('month', t.today)), 0),
    'paid_30d', coalesce((
      select sum(pa.amount)
        from public.fin_payment_allocations pa
        join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted'
        join public.fin_documents pd on pd.id = pa.document_id
       where pd.doc_type = any (p_types) and pm.date >= (select today - 30 from t)), 0))
    from t
    left join public.fin_documents d on d.doc_type = any (p_types)
   group by t.today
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
  v_today   date := (now() at time zone 'Asia/Makassar')::date;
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
           array[coalesce(tg.name, ch.name)] as tags, op.channel_key as channel
      from public.fin_order_postings op
      join public.fin_channels ch on ch.channel = op.channel_key
      left join public.fin_tags tg on tg.id = ch.tag_id
      left join public.orders o on o.channel = op.channel and o.id = op.order_id
     where (v_tag is null or ch.tag_id = v_tag)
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

-- Order dates are part of each posting's fingerprint: the next sync books every
-- changed order again, in place.
delete from public.fin_state where key = 'channel_sync';
