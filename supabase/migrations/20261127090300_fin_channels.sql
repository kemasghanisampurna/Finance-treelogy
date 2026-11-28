-- =============================================================================
-- Treelogy Finance · 04 · Omnichannel sales → ledger, and channel payouts
-- -----------------------------------------------------------------------------
-- The business rule is the one the Jurnal integration already applied:
--   * a sale is booked once the order is paid (stage to_ship … completed);
--   * its value is Σ (unit price − seller discount) × qty + shipping kept by
--     the seller — platform vouchers do not reduce it;
--   * commission and service fees are not part of the sale: they are booked
--     when the channel pays out (fin_save_settlement).
-- New here: cost of goods sold, and the payout itself.
-- =============================================================================

create function public.fin__channel_key(p_channel text, p_payload jsonb) returns text
language sql immutable set search_path = '' as $$
  select case
           when p_channel = 'manual' then 'manual:' || upper(coalesce(nullif(btrim(p_payload ->> 'source'), ''), '-'))
           else p_channel
         end
$$;

-- Every SKU that has ever been sold gets a product row, so the product list
-- (and the place to type its cost) is never missing one.
create function public.fin__ensure_products() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_count integer;
begin
  insert into public.fin_products (sku, name, kind, track_inventory)
  select l.sku, left(max(l.name), 200), 'goods', true
    from public.order_lines l
   where l.sku is not null and btrim(l.sku) <> ''
     and not exists (select 1 from public.fin_products p where p.sku = l.sku)
   group by l.sku
  on conflict (sku) do nothing;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Customer contact for a typed-in sale: found by name, created when new.
create function public.fin__customer(p_name text) returns uuid
language plpgsql security definer set search_path = '' as $$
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
    values (v_name, true, 'Dibuat otomatis dari pesanan omnichannel')
    returning id into v_id;
  elsif not (select is_customer from public.fin_contacts where id = v_id) then
    update public.fin_contacts set is_customer = true where id = v_id;
  end if;
  return v_id;
end;
$$;

-- Take a posted order back out of the ledger. In an open period the entry is
-- voided; in a closed one it is left alone and an equal and opposite entry is
-- booked on the first open day.
create function public.fin__unpost_order(p_channel text, p_order_id text, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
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
    'Pembalikan ' || v_e.memo || ' (' || p_reason || ')',
    'channel_order', null, v_e.source_ref || '#rev',
    (select jsonb_agg(jsonb_build_object(
              'account_id', l.account_id, 'debit', l.credit, 'credit', l.debit,
              'description', 'Pembalikan: ' || l.description, 'contact_id', l.contact_id, 'channel', l.channel)
            order by l.line_no)
       from public.fin_journal_lines l where l.entry_id = v_e.id));

  insert into public.fin_inventory_moves (date, product_id, qty, unit_cost, value, source, entry_id, note)
  select v_date, m.product_id, -m.qty, m.unit_cost, -m.value, 'channel_order', v_rev, 'Pembalikan ' || m.note
    from public.fin_inventory_moves m where m.entry_id = v_e.id;
end;
$$;

-- Bring one order's ledger entry in line with the order as it stands now.
-- Returns what happened: posted | updated | reversed | unchanged | skipped.
create function public.fin__post_order(p_channel text, p_order_id text, p_force boolean default false) returns text
language plpgsql security definer set search_path = '' as $$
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
        case when v_o.id is null then 'pesanan dihapus'
             when v_o.stage in ('cancelled', 'returned') then 'pesanan ' || v_o.stage
             else 'tidak lagi dibukukan' end);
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
                         'description', 'Piutang ' || v_label, 'contact_id', v_contact, 'channel', v_c.channel),
      jsonb_build_object('account_id', v_c.revenue_account_id, 'credit', v_goods - v_tax,
                         'description', 'Penjualan ' || v_label, 'contact_id', v_contact, 'channel', v_c.channel),
      jsonb_build_object('account_id', public.fin__link('sales_shipping'), 'credit', v_ship,
                         'description', 'Ongkos kirim ' || v_label, 'contact_id', v_contact, 'channel', v_c.channel),
      jsonb_build_object('account_id', v_tax_acct, 'credit', v_tax,
                         'description', 'PPN Keluaran ' || v_label, 'channel', v_c.channel));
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
                                    'description', 'Harga pokok ' || v_label, 'channel', v_c.channel) as line
            from public.fin__explode(v_items) e
           group by coalesce(v_c.cogs_account_id, e.cogs_account_id)
          union all
          select jsonb_build_object('account_id', e.inventory_account_id,
                                    'credit', sum(round(e.qty * e.unit_cost, 2)),
                                    'description', 'Persediaan keluar ' || v_label, 'channel', v_c.channel)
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
        perform public.fin__unpost_order(p_channel, p_order_id, 'pesanan berubah');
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
      case when v_c.earns_revenue then 'Penjualan ' else 'Pengiriman ' end || v_label,
      'channel_order', null, v_ref, v_lines);
    delete from public.fin_inventory_moves where entry_id = v_entry;
    insert into public.fin_inventory_moves (date, product_id, qty, unit_cost, value, source, entry_id, note)
    select v_date, e.component_id, -sum(e.qty), max(e.unit_cost), -sum(round(e.qty * e.unit_cost, 2)),
           'channel_order', v_entry, v_label
      from public.fin__explode(v_items) e
     group by e.component_id;
  elsif v_in_place then
    -- Nothing left to book (a free order whose cost was removed).
    perform public.fin__void_entry(v_p.entry_id, 'nilai pesanan menjadi nol');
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
$$;

-- ---------------------------------------------------------------------------
-- Sync driver
-- ---------------------------------------------------------------------------
-- Walks public.orders in (updated_at, channel, id) order from a stored cursor,
-- a batch per call so it always fits the API statement timeout. Once caught
-- up, each call re-reads the last few minutes (an ingest that commits late
-- must not be missed) and reverses orders that have disappeared.
create function public.fin__reset_channel_sync() returns void
language sql security definer set search_path = '' as $$
  delete from public.fin_state where key = 'channel_sync'
$$;

create function public.fin_sync_channel_sales(p_limit integer default 250) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_state    jsonb;
  v_ts       timestamptz;
  v_channel  text := '';
  v_id       text := '';
  v_caught   boolean := false;
  v_limit    integer := least(greatest(coalesce(p_limit, 250), 1), 2000);
  v_n        integer := 0;
  v_counts   jsonb := jsonb_build_object('posted', 0, 'updated', 0, 'reversed', 0, 'unchanged', 0, 'skipped', 0);
  v_result   text;
  v_remain   bigint := 0;
  r          record;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if not pg_try_advisory_xact_lock(hashtext('fin_sync_channel_sales')) then
    return jsonb_build_object('busy', true, 'processed', 0, 'remaining', 1);
  end if;

  perform public.fin__ensure_products();

  select value into v_state from public.fin_state where key = 'channel_sync';
  if v_state is not null then
    v_ts := (v_state ->> 'ts')::timestamptz;
    v_channel := coalesce(v_state ->> 'channel', '');
    v_id := coalesce(v_state ->> 'id', '');
    v_caught := coalesce((v_state ->> 'caught_up')::boolean, false);
    if v_caught then
      v_ts := v_ts - interval '5 minutes';
      v_channel := '';
      v_id := '';
    end if;
  end if;

  for r in
    select o.updated_at, o.channel, o.id
      from public.orders o
     where v_ts is null or (o.updated_at, o.channel, o.id) > (v_ts, v_channel, v_id)
     order by o.updated_at, o.channel, o.id
     limit v_limit
  loop
    v_result := public.fin__post_order(r.channel, r.id);
    v_counts := jsonb_set(v_counts, array[v_result], to_jsonb((v_counts ->> v_result)::integer + 1));
    v_n := v_n + 1;
    v_ts := r.updated_at;
    v_channel := r.channel;
    v_id := r.id;
  end loop;

  if v_n < v_limit then
    v_caught := true;
    -- Orders that no longer exist upstream.
    for r in
      select p.channel, p.order_id
        from public.fin_order_postings p
       where p.state = 'posted'
         and not exists (select 1 from public.orders o where o.channel = p.channel and o.id = p.order_id)
       limit 200
    loop
      perform public.fin__post_order(r.channel, r.order_id);
      v_counts := jsonb_set(v_counts, '{reversed}', to_jsonb((v_counts ->> 'reversed')::integer + 1));
    end loop;
  else
    v_caught := false;
    select count(*) into v_remain from public.orders o
     where (o.updated_at, o.channel, o.id) > (v_ts, v_channel, v_id);
  end if;

  if v_ts is not null then
    insert into public.fin_state (key, value, updated_at)
    values ('channel_sync', jsonb_build_object('ts', v_ts, 'channel', v_channel, 'id', v_id,
                                               'caught_up', v_caught, 'last_run', now()), now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  end if;

  return v_counts || jsonb_build_object('processed', v_n, 'remaining', v_remain, 'caught_up', v_caught);
end;
$$;

-- Re-cost booked sales with the products' current unit cost (after HPP was
-- filled in or corrected). Open periods only; call until remaining = 0.
create function public.fin_recost_channel_sales(p_from date, p_started_at timestamptz, p_limit integer default 250)
returns jsonb
language plpgsql security definer set search_path = '' as $$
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
    perform public.fin__log('update', 'channel_sales', '', 'Hitung ulang HPP penjualan kanal sejak '
      || coalesce(to_char(p_from, 'DD/MM/YYYY'), 'awal'), null);
  end if;
  return jsonb_build_object('processed', v_n, 'remaining', v_remain);
end;
$$;

-- ---------------------------------------------------------------------------
-- Channel settings
-- ---------------------------------------------------------------------------
create function public.fin_save_channel(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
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
    raise exception 'Kanal penjualan tidak ditemukan.';
  end if;
  -- Account or switch changes apply to every order of the channel.
  perform public.fin__reset_channel_sync();
  perform public.fin__log('update', 'channel', v_channel, 'Ubah pengaturan kanal ' || v_channel, p);
end;
$$;

-- ---------------------------------------------------------------------------
-- Payouts (pencairan dana) and receipts for channel sales
-- ---------------------------------------------------------------------------
-- p: {id?, channel, date, cash_account_id, net_amount,
--     fees: [{account_id, description, amount}],
--     period_from?, period_to?, reference?, memo?,
--     orders?: [{channel, order_id}],   -- sales this payout covers
--     mark_through?: date}              -- or: every open sale up to this day
-- Books  Dr bank (net) + Dr fees  /  Cr channel receivable (gross).
create function public.fin_save_settlement(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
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
    raise exception 'Pilih kanal penjualan.';
  end if;
  if not v_new then
    select * into v_old from public.fin_settlements where id = v_id for update;
    if not found then
      raise exception 'Pencairan tidak ditemukan.';
    end if;
    if v_old.status = 'void' then
      raise exception 'Pencairan yang sudah dibatalkan tidak dapat diubah.';
    end if;
    perform public.fin__check_open(v_old.date);
  end if;
  perform public.fin__check_open(v_date);

  select category into v_cat from public.fin_accounts where id = v_cash and is_active;
  if v_cat is null or v_cat <> 'cash_bank' then
    raise exception 'Pilih rekening kas/bank yang menerima dana.';
  end if;
  if v_net < 0 then
    raise exception 'Dana diterima tidak boleh negatif.';
  end if;

  select coalesce(sum(round(public.fin__num(e.obj, 'amount'), 2)), 0) into v_fee
    from jsonb_array_elements(coalesce(p -> 'fees', '[]'::jsonb)) as e (obj)
   where public.fin__num(e.obj, 'amount') <> 0;
  if exists (
    select 1 from jsonb_array_elements(coalesce(p -> 'fees', '[]'::jsonb)) as e (obj)
     where public.fin__num(e.obj, 'amount') < 0
        or (public.fin__num(e.obj, 'amount') <> 0 and public.fin__uuid(e.obj, 'account_id') is null)
  ) then
    raise exception 'Setiap potongan harus memiliki akun dan nilai positif.';
  end if;
  v_gross := v_net + v_fee;
  if v_gross <= 0 then
    raise exception 'Isi dana yang diterima atau potongannya.';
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
                                'description', 'Pencairan ' || v_c.name || ' ' || v_no, 'channel', v_key) as line
      union all
      select jsonb_build_object('account_id', f.account_id, 'debit', f.amount,
                                'description', coalesce(nullif(f.description, ''), 'Potongan ' || v_c.name),
                                'channel', v_key)
        from public.fin_settlement_fees f where f.settlement_id = v_id
      union all
      select jsonb_build_object('account_id', v_c.receivable_account_id, 'credit', s.amount,
                                'description', 'Pelunasan piutang ' || v_c.name || ' ' || v_no,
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
                                'description', 'Pelunasan piutang ' || v_c.name || ' ' || v_no,
                                'contact_id', v_c.contact_id, 'channel', v_key)
    ) x;

  v_entry := public.fin__write_entry(v_old.journal_entry_id, v_date,
    'Pencairan ' || v_c.name || ' ' || v_no || coalesce(' · ' || nullif(public.fin__text(p, 'memo'), ''), ''),
    'settlement', v_id, null, v_lines);

  update public.fin_settlements
     set channel = v_key, date = v_date, cash_account_id = v_cash, gross_amount = v_gross, fee_total = v_fee,
         period_from = public.fin__date(p, 'period_from'), period_to = public.fin__date(p, 'period_to'),
         reference = public.fin__text(p, 'reference'), memo = public.fin__text(p, 'memo'),
         journal_entry_id = v_entry
   where id = v_id;

  perform public.fin__log(case when v_new then 'create' else 'update' end, 'settlement', v_id::text,
    case when v_new then 'Catat ' else 'Ubah ' end || 'pencairan ' || v_c.name || ' ' || v_no,
    jsonb_build_object('net', v_net, 'fees', v_fee, 'gross', v_gross));
  return v_id;
end;
$$;

create function public.fin_void_settlement(p_id uuid, p_reason text default '') returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_s public.fin_settlements%rowtype;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select * into v_s from public.fin_settlements where id = p_id for update;
  if not found then
    raise exception 'Pencairan tidak ditemukan.';
  end if;
  if v_s.status = 'void' then
    return;
  end if;
  perform public.fin__void_entry(v_s.journal_entry_id, p_reason);
  update public.fin_order_postings set settlement_id = null where settlement_id = p_id;
  update public.fin_settlements
     set status = 'void', voided_at = now(), void_reason = coalesce(p_reason, '')
   where id = p_id;
  perform public.fin__log('void', 'settlement', p_id::text, 'Batalkan pencairan ' || v_s.settle_no,
    jsonb_build_object('reason', p_reason, 'gross', v_s.gross_amount));
end;
$$;

-- ---------------------------------------------------------------------------
-- Reading channel orders (members cannot read public.orders directly: the
-- payload carries buyer addresses and phone numbers finance has no use for)
-- ---------------------------------------------------------------------------
-- p: {from, to, channel_key?, state?: posted|reversed|unposted|unsettled|uncosted,
--     search?, limit?, offset?}
create function public.fin_channel_orders(p jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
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
    raise exception 'Akses ditolak.' using errcode = '42501';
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
$$;

-- One order with its lines, for the detail drawer.
create function public.fin_channel_order(p_channel text, p_order_id text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_result jsonb;
begin
  if not (public.fin__is_system() or public.fin_is_member()) then
    raise exception 'Akses ditolak.' using errcode = '42501';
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
$$;

-- Open channel receivables by channel: what each marketplace still owes.
create function public.fin_channel_balances() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_result jsonb;
begin
  if not (public.fin__is_system() or public.fin_is_member()) then
    raise exception 'Akses ditolak.' using errcode = '42501';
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
$$;
