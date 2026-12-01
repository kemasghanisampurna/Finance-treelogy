-- =============================================================================
-- Treelogy Finance · 28 · Treelogy's own discounts are a cost: Sales Discount
-- -----------------------------------------------------------------------------
-- An omnichannel order line carries the list price and the discount Treelogy
-- itself gave on it (unit_discount: TikTok seller_discount, Shopee's own price
-- cut, a Shopify discount code, a discount typed in omnichannel; marketplace
-- vouchers are not in it and do not reduce the sale). That discount was netted
-- off Sales. It is now booked on its own, as Jurnal's invoice discount is:
--
--   Dr Receivable        list - discount + shipping   (unchanged)
--   Dr Sales Discount    discount  (41.02.01, account mapping "sales_discount")
--   Cr Sales             list price
--   Cr Shipping / Output VAT as before
--
-- Net sales and every receivable stay exactly as they were. The posting keeps
-- the discount (fin_order_postings.discount), the order page shows it, and every
-- order already booked with a discount is booked again in place.
-- =============================================================================

alter table public.fin_order_postings
  add column if not exists discount numeric(18, 2) not null default 0;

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
  v_list     numeric := 0;
  v_disc     numeric := 0;
  v_disc_x   numeric := 0;
  v_disc_acct uuid;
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
  -- The list price, and what Treelogy itself took off it (the seller's discount:
  -- TikTok seller_discount, Shopee's own price cut, a Shopify discount code, a
  -- discount typed in omnichannel). Platform vouchers are not in unit_discount.
  select coalesce(sum(l.unit_price * l.qty), 0),
         coalesce(sum(l.unit_discount * l.qty), 0),
         coalesce(string_agg(coalesce(l.sku, '?') || ':' || l.qty || ':' || l.unit_price || ':' || l.unit_discount,
                             ',' order by l.line_no), '')
    into v_list, v_disc, v_sig
    from public.order_lines l
   where l.channel = p_channel and l.order_id = p_order_id;
  v_ship := coalesce(nullif(v_o.payload -> 'finance' ->> 'shipping', '')::numeric, 0);
  if not v_c.earns_revenue then
    v_list := 0;
    v_disc := 0;
    v_ship := 0;
  end if;
  v_list := round(greatest(v_list, 0), 2);
  v_disc := round(least(greatest(v_disc, 0), v_list), 2);
  v_goods := v_list - v_disc;
  v_ship := round(greatest(v_ship, 0), 2);
  v_gross := v_goods + v_ship;

  v_fp := md5(concat_ws('|', v_c.channel, v_odate, v_goods, v_ship, v_sig, v_s.is_pkp, v_s.channel_tax_id,
                        coalesce(v_o.payload ->> 'customer', ''),
                        v_c.receivable_account_id, v_c.revenue_account_id, v_c.cogs_account_id)
                || case when v_disc > 0 then '|disc:' || coalesce(public.fin__link('sales_discount')::text, '') else '' end);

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
  -- The discount is booked as a cost to Sales Discount (41.02.01), not netted off
  -- Sales; prices include VAT when PKP, so the discount is taken ex-VAT then.
  v_disc_x := case when v_rate is not null and v_disc > 0 then round(v_disc * 100 / (100 + v_rate), 2) else v_disc end;
  if v_disc_x > 0 then
    v_disc_acct := public.fin__link('sales_discount');
    if v_disc_acct is null then
      v_disc_x := 0;
    end if;
  end if;

  v_label := v_c.name || ' ' || v_o.id;
  if v_gross > 0 or v_disc_x > 0 then
    v_lines := jsonb_build_array(
      jsonb_build_object('account_id', v_c.receivable_account_id, 'debit', v_gross,
                         'description', 'Receivable ' || v_label, 'contact_id', v_contact, 'channel', v_c.channel),
      jsonb_build_object('account_id', v_disc_acct, 'debit', v_disc_x,
                         'description', 'Discount ' || v_label, 'contact_id', v_contact, 'channel', v_c.channel),
      jsonb_build_object('account_id', v_c.revenue_account_id, 'credit', v_goods - v_tax + v_disc_x,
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

  if jsonb_array_length(v_lines) > 0 and (v_gross > 0 or v_disc_x > 0 or v_cogs > 0) then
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
     gross, shipping, tax, discount, cogs, uncosted_lines, fingerprint, updated_at)
  values
    (p_channel, p_order_id, v_c.channel, 'posted', v_entry, v_rev, v_date, v_odate, v_contact,
     v_gross, v_ship, v_tax, v_disc_x, v_cogs, coalesce(v_uncosted, 0), v_fp, now())
  on conflict (channel, order_id) do update
     set channel_key = excluded.channel_key, state = 'posted', entry_id = excluded.entry_id,
         revision = excluded.revision, posted_date = excluded.posted_date, order_date = excluded.order_date,
         contact_id = excluded.contact_id, gross = excluded.gross, shipping = excluded.shipping,
         tax = excluded.tax, discount = excluded.discount, cogs = excluded.cogs, uncosted_lines = excluded.uncosted_lines,
         fingerprint = excluded.fingerprint, updated_at = now();

  return case when v_has_p then 'updated' else 'posted' end;
end;
$function$;

create or replace function public.fin_channel_order(p_channel text, p_order_id text)
returns jsonb language plpgsql stable security definer set search_path = '' as $function$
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
           'code', public.fin__order_code(o.channel, o.id, o.payload),
           'tag', (select coalesce(t.name, c.name) from public.fin_channels c left join public.fin_tags t on t.id = c.tag_id
                    where c.channel = public.fin__channel_key(o.channel, o.payload)),
           'email', nullif(o.payload ->> 'buyerEmail', ''),
           'phone', nullif(o.payload ->> 'buyerPhone', ''),
           'bill_to', nullif(coalesce(nullif(o.payload ->> 'billTo', ''), o.payload ->> 'shipTo'), ''),
           'ship_to', nullif(o.payload ->> 'shipTo', ''),
           'note', nullif(o.payload ->> 'note', ''),
           'open', coalesce((select public.fin__order_open(op) from public.fin_order_postings op
                              where op.channel = o.channel and op.order_id = o.id), false),
           -- As omnichannel wrote it: the platform's label for an online order, the source's
           -- name for a typed-in one, then the order code and any note.
           'memo', concat_ws(' · ', nullif(concat_ws(' ', case o.channel when 'shopify' then 'Shopify' when 'shopee' then 'Shopee'
                                                                         when 'tokopedia' then 'Tokopedia' when 'tiktok_shop' then 'TikTok Shop'
                                                                         else (select c.name from public.fin_channels c
                                                                                where c.channel = public.fin__channel_key(o.channel, o.payload)) end,
                                                       public.fin__order_code(o.channel, o.id, o.payload)), ''),
                             nullif(btrim(o.payload ->> 'note'), '')),
           'updated_at', (select op.updated_at from public.fin_order_postings op
                           where op.channel = o.channel and op.order_id = o.id),
           -- How the invoice was paid, as Jurnal's Payment tab shows it: on deposit into
           -- the channel's pooling account the day of the order, or by the recorded payout.
           'payments', coalesce((
             select jsonb_agg(x order by x ->> 'date')
               from (
                 select jsonb_build_object('kind', 'deposit', 'date', op.posted_date, 'number', null,
                          'entry_id', op.entry_id, 'deposit_to', ra.name, 'deposit_code', ra.code,
                          'status', 'paid', 'amount', op.gross) as x
                   from public.fin_order_postings op
                   join public.fin_channels c on c.channel = op.channel_key
                   join public.fin_accounts ra on ra.id = c.receivable_account_id and ra.category <> 'accounts_receivable'
                  where op.channel = o.channel and op.order_id = o.id and op.state = 'posted' and op.gross > 0
                 union all
                 select jsonb_build_object('kind', 'payout', 'date', st.date, 'number', st.settle_no, 'settlement_id', st.id,
                          'entry_id', st.journal_entry_id, 'deposit_to', ca.name, 'deposit_code', ca.code,
                          'status', 'paid', 'amount', op.gross)
                   from public.fin_order_postings op
                   join public.fin_settlements st on st.id = op.settlement_id and st.status = 'posted'
                   join public.fin_accounts ca on ca.id = st.cash_account_id
                   join public.fin_channels c on c.channel = op.channel_key
                   join public.fin_accounts ra on ra.id = c.receivable_account_id and ra.category = 'accounts_receivable'
                  where op.channel = o.channel and op.order_id = o.id and op.state = 'posted'
               ) p), '[]'::jsonb),
           'shipping', coalesce(nullif(o.payload -> 'finance' ->> 'shipping', '')::numeric, 0),
           'tracking', o.tracking, 'carrier', o.carrier,
           -- Where Treelogy's own discount is booked (Sales Discount, 41.02.01).
           'discount_account', (select jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name)
                                  from public.fin_accounts a where a.id = public.fin__link('sales_discount')),
           'posting', (select to_jsonb(op) from public.fin_order_postings op
                        where op.channel = o.channel and op.order_id = o.id),
           'lines', coalesce((
             select jsonb_agg(jsonb_build_object(
                      'line_no', l.line_no, 'sku', l.sku, 'raw_sku', l.raw_sku, 'name', l.name,
                      'product_name', pr.name, 'unit', pr.unit, 'qty', l.qty,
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

-- Book every posted order that carries a Treelogy discount again, in place.
do $$
declare
  r record;
  v_n integer := 0;
begin
  for r in
    select p.channel, p.order_id
      from public.fin_order_postings p
     where p.state = 'posted'
       and exists (select 1 from public.order_lines l
                    where l.channel = p.channel and l.order_id = p.order_id and l.unit_discount <> 0)
     order by p.order_date, p.channel, p.order_id
  loop
    perform public.fin__post_order(r.channel, r.order_id, true);
    v_n := v_n + 1;
  end loop;
  raise notice 'Booked % discounted orders again.', v_n;
end;
$$;
