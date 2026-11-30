-- =============================================================================
-- Treelogy Finance · 16 · Product category and minimum stock, as in Jurnal
-- -----------------------------------------------------------------------------
-- Jurnal's product list shows a category and a minimum stock, and counts the
-- products that are running low against it. Two columns with defaults, and
-- fin_save_product learns to keep them; a caller that does not send them (the
-- unit-cost editor, older forms) leaves them untouched.
-- =============================================================================
alter table public.fin_products
  add column category  text not null default '',
  add column min_stock numeric(14, 4) not null default 0 check (min_stock >= 0);

create or replace function public.fin_save_product(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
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
    raise exception 'SKU dan nama produk wajib diisi.';
  end if;
  if v_kind not in ('goods', 'service', 'bundle') then
    raise exception 'Jenis produk tidak dikenal.';
  end if;
  if exists (select 1 from public.fin_products where sku = v_sku and id is distinct from v_id) then
    raise exception 'SKU % sudah dipakai produk lain.', v_sku;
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
    perform public.fin__log('create', 'product', v_id::text, 'Produk baru ' || v_sku, null);
  else
    select unit_cost into v_old_cost from public.fin_products where id = v_id for update;
    if not found then
      raise exception 'Produk tidak ditemukan.';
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
    perform public.fin__log('update', 'product', v_id::text, 'Ubah produk ' || v_sku,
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
      raise exception 'Komponen bundel tidak boleh berupa bundel lain.';
    end if;
  end if;
  return v_id;
end;
$$;
