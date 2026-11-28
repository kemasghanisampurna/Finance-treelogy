-- =============================================================================
-- Treelogy Finance · 10 · Sync: re-read only what can still change
-- -----------------------------------------------------------------------------
-- The first version re-read everything updated within five minutes of the
-- NEWEST order on every call. After a bulk refresh touched thousands of orders
-- in one go, every later sync walked all of them again.
--
-- What actually needs a second look is narrower: an ingest transaction stamps
-- updated_at when it starts and may commit after a sync has already read past
-- that moment. So a row is only "settled" once its updated_at is more than
-- five minutes old by the wall clock. The stored state now has two positions:
--   settled  where the next pass starts (nothing before it can change unseen)
--   cursor   how far the current pass has got, when one call was not enough
-- A quiet system re-reads nothing.
-- =============================================================================
create or replace function public.fin_sync_channel_sales(p_limit integer default 250) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_state    jsonb;
  v_horizon  timestamptz := now() - interval '5 minutes';
  v_ts       timestamptz;
  v_channel  text := '';
  v_id       text := '';
  v_settled  jsonb;
  v_caught   boolean;
  v_limit    integer := least(greatest(coalesce(p_limit, 250), 1), 2000);
  v_n        integer := 0;
  v_counts   jsonb := jsonb_build_object('posted', 0, 'updated', 0, 'reversed', 0, 'unchanged', 0, 'skipped', 0);
  v_result   text;
  v_remain   bigint := 0;
  v_from     jsonb;
  r          record;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if not pg_try_advisory_xact_lock(hashtext('fin_sync_channel_sales')) then
    return jsonb_build_object('busy', true, 'processed', 0, 'remaining', 1);
  end if;

  perform public.fin__ensure_products();

  select value into v_state from public.fin_state where key = 'channel_sync';
  v_settled := v_state -> 'settled';
  -- Mid-pass: carry on from the cursor. Otherwise start a pass at the settled position.
  v_from := coalesce(nullif(v_state -> 'cursor', 'null'::jsonb), v_settled);
  if v_from is not null and v_from ->> 'ts' is not null then
    v_ts := (v_from ->> 'ts')::timestamptz;
    v_channel := coalesce(v_from ->> 'channel', '');
    v_id := coalesce(v_from ->> 'id', '');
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
    if r.updated_at <= v_horizon then
      v_settled := jsonb_build_object('ts', r.updated_at, 'channel', r.channel, 'id', r.id);
    end if;
  end loop;

  v_caught := v_n < v_limit;
  if v_caught then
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
    select count(*) into v_remain from public.orders o
     where (o.updated_at, o.channel, o.id) > (v_ts, v_channel, v_id);
  end if;

  insert into public.fin_state (key, value, updated_at)
  values ('channel_sync', jsonb_build_object(
            'settled', v_settled,
            'cursor', case when v_caught then null
                           else jsonb_build_object('ts', v_ts, 'channel', v_channel, 'id', v_id) end,
            'caught_up', v_caught, 'last_run', now()), now())
  on conflict (key) do update set value = excluded.value, updated_at = now();

  return v_counts || jsonb_build_object('processed', v_n, 'remaining', v_remain, 'caught_up', v_caught);
end;
$$;

revoke all on function public.fin_sync_channel_sales(integer) from public, anon;
grant execute on function public.fin_sync_channel_sales(integer) to authenticated, service_role;
