-- =============================================================================
-- Treelogy Finance · 30 · Sales Discount for Shopify only
-- -----------------------------------------------------------------------------
-- Migration 28 booked every order line's discount to Sales Discount (41.02.01).
-- Only Shopify's is Treelogy's own cost: a discount code or price cut on
-- Treelogy's store. On Shopee, Tokopedia, TikTok Shop and the typed-in channels
-- the sale goes back to being booked net of its discount, with no Sales
-- Discount line, exactly as before migration 28. Receivables do not change.
-- Every order that migration 28 split is booked again in place.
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
  -- The list price, and the discount on each line (unit_discount).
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
  -- Only a Shopify discount (a code or price cut on Treelogy's own store) is
  -- Treelogy's cost, booked apart to Sales Discount. A marketplace's discount is
  -- not ours: that sale is booked net, as it always was.
  if p_channel <> 'shopify' then
    v_disc := 0;
  end if;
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
  -- A Shopify discount is booked as a cost to Sales Discount (41.02.01), not netted
  -- off Sales; prices include VAT when PKP, so the discount is taken ex-VAT then.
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

do $$
declare
  r record;
  v_n integer := 0;
begin
  for r in
    select p.channel, p.order_id
      from public.fin_order_postings p
     where p.state = 'posted' and p.channel <> 'shopify' and p.discount <> 0
     order by p.order_date, p.channel, p.order_id
  loop
    perform public.fin__post_order(r.channel, r.order_id, true);
    v_n := v_n + 1;
  end loop;
  raise notice 'Booked % non-Shopify orders net again.', v_n;
end;
$$;
