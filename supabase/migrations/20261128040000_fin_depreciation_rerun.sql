-- =============================================================================
-- Treelogy Finance · 13 · Depreciation: a month can be run more than once
-- -----------------------------------------------------------------------------
-- The month's journal entry carried a natural key ('depreciation:YYYY-MM').
-- Registering another asset later and running the same month again, to catch
-- that asset up, then collided with the entry already booked for the month.
--
-- The key was never what kept the run idempotent: fin_depreciations has
-- (asset_id, period) as its primary key, and the run only picks assets with no
-- row for the period. So the entry no longer carries a key; each run of a
-- month books one entry for the assets that were still due.
-- =============================================================================
create or replace function public.fin_run_depreciation(p_period date) returns jsonb
language plpgsql security definer set search_path = '' as $$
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
    raise exception 'Penyusutan belum dapat dijalankan untuk bulan yang akan datang.';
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
                                'description', 'Penyusutan ' || asset_no || ' ' || name) as line from fin__dep
      union all
      select jsonb_build_object('account_id', accum_account_id, 'credit', amount,
                                'description', 'Akumulasi penyusutan ' || asset_no || ' ' || name) from fin__dep
    ) x;

  v_entry := public.fin__write_entry(null, v_date, 'Penyusutan aset tetap ' || to_char(v_period, 'MM/YYYY'),
                                     'depreciation', null, null, v_lines);
  insert into public.fin_depreciations (asset_id, period, amount, entry_id)
  select asset_id, v_period, amount, v_entry from fin__dep;
  drop table fin__dep;

  perform public.fin__log('create', 'depreciation', v_entry::text,
    'Penyusutan ' || to_char(v_period, 'MM/YYYY') || ' untuk ' || v_count || ' aset',
    jsonb_build_object('amount', v_total));
  return jsonb_build_object('assets', v_count, 'amount', v_total, 'entry_id', v_entry);
end;
$$;

create or replace function public.fin_void_depreciation(p_period date) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_period date := date_trunc('month', p_period)::date;
  v_entry  uuid;
begin
  perform public.fin__require('owner', 'admin');
  if exists (select 1 from public.fin_depreciations where period > v_period) then
    raise exception 'Batalkan dulu penyusutan bulan-bulan setelahnya.';
  end if;
  for v_entry in select distinct entry_id from public.fin_depreciations where period = v_period loop
    perform public.fin__void_entry(v_entry, 'Penyusutan dibatalkan');
  end loop;
  delete from public.fin_depreciations where period = v_period;
  perform public.fin__log('void', 'depreciation', '', 'Batalkan penyusutan ' || to_char(v_period, 'MM/YYYY'), null);
end;
$$;

-- Entries already booked keep working: clear their key so a later run of the
-- same month is not blocked by them.
update public.fin_journal_entries set source_ref = null where source = 'depreciation' and source_ref is not null;

revoke all on function public.fin_run_depreciation(date), public.fin_void_depreciation(date) from public, anon;
grant execute on function public.fin_run_depreciation(date), public.fin_void_depreciation(date) to authenticated, service_role;
