-- =============================================================================
-- Treelogy Finance · 06 · Users, fixed assets, bank reconciliation
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Who am I (the app shell reads this once per request)
-- ---------------------------------------------------------------------------
create function public.fin_me() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'user_id', (select auth.uid()),
    'member', (select jsonb_build_object(
                 'email', m.email, 'full_name', m.full_name, 'role', m.role,
                 'is_active', m.is_active, 'must_change_password', m.must_change_password)
                 from public.fin_members m where m.user_id = (select auth.uid())),
    'company', (select jsonb_build_object(
                  'company_name', s.company_name, 'lock_date', s.lock_date,
                  'books_start_date', s.books_start_date, 'is_pkp', s.is_pkp)
                  from public.fin_settings s
                 where public.fin_is_member()))
$$;

-- ---------------------------------------------------------------------------
-- User management
-- ---------------------------------------------------------------------------
-- Accounts are created by an owner/admin with a temporary password; the app
-- forces a change at first sign-in. No e-mail has to be delivered for a new
-- colleague to get in.
create function public.fin__check_password(p_password text) returns void
language plpgsql immutable set search_path = '' as $$
begin
  if p_password is null or length(p_password) < 10 then
    raise exception 'Kata sandi minimal 10 karakter.';
  end if;
  if p_password !~ '[A-Za-z]' or p_password !~ '[0-9]' then
    raise exception 'Kata sandi harus mengandung huruf dan angka.';
  end if;
end;
$$;

create function public.fin_admin_create_user(p_email text, p_full_name text, p_role text, p_password text)
returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_name  text := btrim(coalesce(p_full_name, ''));
  v_id    uuid;
  v_fresh boolean := false;
begin
  perform public.fin__require('owner', 'admin');
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'Alamat email tidak valid.';
  end if;
  if p_role not in ('owner', 'admin', 'accountant', 'viewer') then
    raise exception 'Peran tidak dikenal.';
  end if;
  if p_role in ('owner', 'admin') and not public.fin__is_system() and public.fin_role() <> 'owner' then
    raise exception 'Hanya pemilik yang dapat menambahkan pemilik atau admin.' using errcode = '42501';
  end if;
  if exists (select 1 from public.fin_members where lower(email) = v_email) then
    raise exception 'Pengguna % sudah terdaftar.', v_email;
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

  perform public.fin__log('create', 'member', v_id::text, 'Tambah pengguna ' || v_email || ' (' || p_role || ')', null);
  return v_id;
end;
$$;

create function public.fin_admin_update_member(p_user_id uuid, p_full_name text, p_role text, p_is_active boolean)
returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_old  public.fin_members%rowtype;
  v_mine text := public.fin_role();
begin
  perform public.fin__require('owner', 'admin');
  select * into v_old from public.fin_members where user_id = p_user_id for update;
  if not found then
    raise exception 'Pengguna tidak ditemukan.';
  end if;
  if p_role not in ('owner', 'admin', 'accountant', 'viewer') then
    raise exception 'Peran tidak dikenal.';
  end if;
  if not public.fin__is_system() and v_mine <> 'owner'
     and (v_old.role in ('owner', 'admin') or p_role in ('owner', 'admin')) then
    raise exception 'Hanya pemilik yang dapat mengubah pemilik atau admin.' using errcode = '42501';
  end if;
  if v_old.role = 'owner' and (p_role <> 'owner' or not p_is_active)
     and not exists (select 1 from public.fin_members
                      where role = 'owner' and is_active and user_id <> p_user_id) then
    raise exception 'Harus ada minimal satu pemilik yang aktif.';
  end if;
  update public.fin_members
     set full_name = btrim(coalesce(p_full_name, full_name)), role = p_role, is_active = p_is_active, updated_at = now()
   where user_id = p_user_id;
  perform public.fin__log('update', 'member', p_user_id::text, 'Ubah pengguna ' || v_old.email,
    jsonb_build_object('role_before', v_old.role, 'role_after', p_role,
                       'active_before', v_old.is_active, 'active_after', p_is_active));
end;
$$;

create function public.fin_admin_reset_password(p_user_id uuid, p_password text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_old public.fin_members%rowtype;
begin
  perform public.fin__require('owner', 'admin');
  select * into v_old from public.fin_members where user_id = p_user_id for update;
  if not found then
    raise exception 'Pengguna tidak ditemukan.';
  end if;
  if not public.fin__is_system() and public.fin_role() <> 'owner' and v_old.role in ('owner', 'admin') then
    raise exception 'Hanya pemilik yang dapat mengatur ulang kata sandi pemilik atau admin.' using errcode = '42501';
  end if;
  perform public.fin__check_password(p_password);
  update auth.users
     set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf', 10)), updated_at = now()
   where id = p_user_id;
  update public.fin_members set must_change_password = true, updated_at = now() where user_id = p_user_id;
  perform public.fin__log('update', 'member', p_user_id::text, 'Atur ulang kata sandi ' || v_old.email, null);
end;
$$;

-- Called by the app right after the user has set their own password.
create function public.fin_ack_password_changed() returns void
language sql security definer set search_path = '' as $$
  update public.fin_members set must_change_password = false, updated_at = now()
   where user_id = (select auth.uid())
$$;

-- ---------------------------------------------------------------------------
-- Fixed assets and straight-line depreciation
-- ---------------------------------------------------------------------------
-- The register does not book the purchase itself: buy the asset with a faktur
-- pembelian or kirim uang against the asset account, then register it here so
-- depreciation can run.
create function public.fin_save_fixed_asset(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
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
    raise exception 'Nama aset dan tanggal perolehan wajib diisi.';
  end if;
  if v_cost <= 0 or coalesce(v_life, 0) <= 0 then
    raise exception 'Harga perolehan dan masa manfaat harus lebih dari nol.';
  end if;
  if v_residual < 0 or v_residual >= v_cost then
    raise exception 'Nilai residu harus lebih kecil dari harga perolehan.';
  end if;
  if public.fin__uuid(p, 'asset_account_id') is null or public.fin__uuid(p, 'accum_account_id') is null
     or public.fin__uuid(p, 'expense_account_id') is null then
    raise exception 'Pilih akun aset, akun akumulasi penyusutan, dan akun beban penyusutan.';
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
    perform public.fin__log('create', 'fixed_asset', v_id::text, 'Aset tetap baru ' || v_name, p);
  else
    select coalesce(sum(amount), 0) into v_done from public.fin_depreciations where asset_id = v_id;
    if v_done > v_cost - v_residual then
      raise exception 'Nilai yang dapat disusutkan (%) lebih kecil dari penyusutan yang sudah dibukukan (%).',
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
      raise exception 'Aset tidak ditemukan.';
    end if;
    perform public.fin__log('update', 'fixed_asset', v_id::text, 'Ubah aset tetap ' || v_name, p);
  end if;
  return v_id;
end;
$$;

create function public.fin_set_fixed_asset_status(p_id uuid, p_status text, p_date date default null) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_name text;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if p_status not in ('active', 'disposed') then
    raise exception 'Status aset tidak dikenal.';
  end if;
  update public.fin_fixed_assets
     set status = p_status,
         disposed_date = case when p_status = 'disposed' then coalesce(p_date, public.fin__today()) end
   where id = p_id
  returning name into v_name;
  if not found then
    raise exception 'Aset tidak ditemukan.';
  end if;
  perform public.fin__log('update', 'fixed_asset', p_id::text,
    case when p_status = 'disposed' then 'Lepas aset tetap ' else 'Aktifkan kembali aset tetap ' end || v_name, null);
end;
$$;

create function public.fin_delete_fixed_asset(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_name text;
begin
  perform public.fin__require('owner', 'admin');
  if exists (select 1 from public.fin_depreciations where asset_id = p_id) then
    raise exception 'Aset ini sudah memiliki penyusutan. Lepas (dispose) saja bila sudah tidak dipakai.';
  end if;
  delete from public.fin_fixed_assets where id = p_id returning name into v_name;
  if not found then
    raise exception 'Aset tidak ditemukan.';
  end if;
  perform public.fin__log('delete', 'fixed_asset', p_id::text, 'Hapus aset tetap ' || v_name, null);
end;
$$;

-- Post one month of depreciation for every active asset that is due.
-- One journal entry per month, dated the last day of that month.
create function public.fin_run_depreciation(p_period date) returns jsonb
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
                                     'depreciation', null, 'depreciation:' || to_char(v_period, 'YYYY-MM'), v_lines);
  insert into public.fin_depreciations (asset_id, period, amount, entry_id)
  select asset_id, v_period, amount, v_entry from fin__dep;
  drop table fin__dep;

  perform public.fin__log('create', 'depreciation', v_entry::text,
    'Penyusutan ' || to_char(v_period, 'MM/YYYY') || ' untuk ' || v_count || ' aset',
    jsonb_build_object('amount', v_total));
  return jsonb_build_object('assets', v_count, 'amount', v_total, 'entry_id', v_entry);
end;
$$;

-- Undo a month of depreciation (open periods only). Later months must be
-- undone first so the schedule never has a hole.
create function public.fin_void_depreciation(p_period date) returns void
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
    -- Free the natural key so the month can be run again.
    update public.fin_journal_entries set source_ref = source_ref || '#void-' || left(id::text, 8) where id = v_entry;
  end loop;
  delete from public.fin_depreciations where period = v_period;
  perform public.fin__log('void', 'depreciation', '', 'Batalkan penyusutan ' || to_char(v_period, 'MM/YYYY'), null);
end;
$$;

create function public.fin_fixed_asset_register()
returns table (
  id uuid, asset_no text, name text, status text, acquired_date date, depreciation_start date,
  cost numeric, residual_value numeric, useful_life_months integer, monthly numeric,
  accumulated numeric, book_value numeric, months_done bigint, last_period date,
  asset_account_id uuid, accum_account_id uuid, expense_account_id uuid, notes text, disposed_date date
)
language sql stable set search_path = '' as $$
  select a.id, a.asset_no, a.name, a.status, a.acquired_date, a.depreciation_start,
         a.cost, a.residual_value, a.useful_life_months,
         round((a.cost - a.residual_value) / a.useful_life_months, 2),
         coalesce(d.done, 0), a.cost - coalesce(d.done, 0), coalesce(d.months, 0), d.last_period,
         a.asset_account_id, a.accum_account_id, a.expense_account_id, a.notes, a.disposed_date
    from public.fin_fixed_assets a
    left join (
      select asset_id, sum(amount) as done, count(*) as months, max(period) as last_period
        from public.fin_depreciations group by asset_id
    ) d on d.asset_id = a.id
   order by a.asset_no
$$;

-- ---------------------------------------------------------------------------
-- Bank reconciliation
-- ---------------------------------------------------------------------------
-- Tick the ledger lines that appear on the bank statement; the reconciliation
-- can only be saved when they add up to the statement's closing balance.
create function public.fin_reconciliation_workspace(p_account_id uuid, p_statement_date date) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'reconciled_balance', coalesce((
      select sum(l.debit - l.credit) from public.fin_journal_lines l
       where l.account_id = p_account_id and not l.is_void and l.reconciliation_id is not null), 0),
    'book_balance', coalesce((
      select sum(l.debit - l.credit) from public.fin_journal_lines l
       where l.account_id = p_account_id and not l.is_void and l.date <= p_statement_date), 0),
    'last', (select jsonb_build_object('id', r.id, 'statement_date', r.statement_date, 'statement_balance', r.statement_balance)
               from public.fin_reconciliations r where r.account_id = p_account_id
              order by r.statement_date desc limit 1),
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', l.id, 'date', l.date, 'entry_id', l.entry_id, 'entry_no', e.entry_no, 'memo', e.memo,
               'description', l.description, 'debit', l.debit, 'credit', l.credit) order by l.date, e.entry_no, l.id)
        from public.fin_journal_lines l
        join public.fin_journal_entries e on e.id = l.entry_id
       where l.account_id = p_account_id and not l.is_void and l.reconciliation_id is null
         and l.date <= p_statement_date), '[]'::jsonb))
$$;

-- p: {account_id, statement_date, statement_balance, note?, line_ids: [bigint]}
create function public.fin_save_reconciliation(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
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
    raise exception 'Rekonsiliasi hanya untuk akun kas/bank.';
  end if;
  if v_date is null then
    raise exception 'Tanggal rekening koran wajib diisi.';
  end if;
  if exists (select 1 from public.fin_reconciliations where account_id = v_account and statement_date >= v_date) then
    raise exception 'Sudah ada rekonsiliasi pada atau setelah tanggal tersebut untuk akun ini.';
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
    raise exception 'Sebagian baris yang dipilih tidak valid untuk rekonsiliasi ini. Muat ulang halaman.';
  end if;
  if v_prior + v_picked <> v_balance then
    raise exception 'Belum cocok: saldo terekonsiliasi % sedangkan saldo rekening koran % (selisih %).',
      v_prior + v_picked, v_balance, v_balance - v_prior - v_picked;
  end if;

  insert into public.fin_reconciliations (account_id, statement_date, statement_balance, note, created_by)
  values (v_account, v_date, v_balance, public.fin__text(p, 'note'), (select auth.uid()))
  returning id into v_id;
  update public.fin_journal_lines set reconciliation_id = v_id where id = any (v_ids);

  perform public.fin__log('create', 'reconciliation', v_id::text,
    'Rekonsiliasi akun ' || v_code || ' per ' || to_char(v_date, 'DD/MM/YYYY'),
    jsonb_build_object('statement_balance', v_balance, 'lines', v_found));
  return v_id;
end;
$$;

-- Only the most recent reconciliation of an account can be undone.
create function public.fin_delete_reconciliation(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_r public.fin_reconciliations%rowtype;
begin
  perform public.fin__require('owner', 'admin');
  select * into v_r from public.fin_reconciliations where id = p_id for update;
  if not found then
    raise exception 'Rekonsiliasi tidak ditemukan.';
  end if;
  if exists (select 1 from public.fin_reconciliations
              where account_id = v_r.account_id and statement_date > v_r.statement_date) then
    raise exception 'Hanya rekonsiliasi terakhir yang dapat dibatalkan.';
  end if;
  delete from public.fin_reconciliations where id = p_id;
  perform public.fin__log('delete', 'reconciliation', p_id::text,
    'Batalkan rekonsiliasi per ' || to_char(v_r.statement_date, 'DD/MM/YYYY'), null);
end;
$$;
