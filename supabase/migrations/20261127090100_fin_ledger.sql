-- =============================================================================
-- Treelogy Finance · 02 · Ledger engine and master data
-- =============================================================================

-- ---------------------------------------------------------------------------
-- Small helpers
-- ---------------------------------------------------------------------------
create function public.fin__uuid(p jsonb, p_key text) returns uuid
language sql immutable set search_path = '' as $$
  select nullif(btrim(p ->> p_key), '')::uuid
$$;

create function public.fin__text(p jsonb, p_key text) returns text
language sql immutable set search_path = '' as $$
  select coalesce(btrim(p ->> p_key), '')
$$;

create function public.fin__num(p jsonb, p_key text) returns numeric
language sql immutable set search_path = '' as $$
  select coalesce(nullif(btrim(p ->> p_key), '')::numeric, 0)
$$;

create function public.fin__date(p jsonb, p_key text) returns date
language sql immutable set search_path = '' as $$
  select nullif(btrim(p ->> p_key), '')::date
$$;

create function public.fin__bool(p jsonb, p_key text, p_default boolean) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(nullif(btrim(p ->> p_key), '')::boolean, p_default)
$$;

-- Account an automatic posting should use for a named role.
create function public.fin__link(p_key text) returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  select account_id into v_id from public.fin_account_links where key = p_key;
  if v_id is null then
    raise exception 'Pemetaan akun "%" belum diatur (Pengaturan → Pemetaan Akun).', p_key;
  end if;
  return v_id;
end;
$$;

-- Today in the business time zone.
create function public.fin__today() returns date
language sql stable set search_path = '' as $$
  select (now() at time zone 'Asia/Jakarta')::date
$$;

-- ---------------------------------------------------------------------------
-- Period lock
-- ---------------------------------------------------------------------------
create function public.fin__check_open(p_date date) returns void
language plpgsql stable security definer set search_path = '' as $$
declare
  v_lock date;
begin
  if p_date is null then
    raise exception 'Tanggal transaksi wajib diisi.';
  end if;
  select lock_date into v_lock from public.fin_settings;
  if v_lock is not null and p_date <= v_lock then
    raise exception 'Periode sampai % sudah ditutup. Gunakan tanggal setelahnya, atau buka kembali periode di Pengaturan → Tutup Buku.',
      to_char(v_lock, 'DD/MM/YYYY');
  end if;
end;
$$;

-- First date that can still take a posting on or after p_date.
create function public.fin__open_date(p_date date) returns date
language sql stable security definer set search_path = '' as $$
  select greatest(p_date, coalesce((select lock_date + 1 from public.fin_settings), p_date))
$$;

-- ---------------------------------------------------------------------------
-- The one place journal lines are written
-- ---------------------------------------------------------------------------
-- p_lines: [{account_id, debit, credit, description, contact_id, channel}]
-- A line's side is its net amount, so callers may pass negatives or zeros.
-- Passing p_entry_id rewrites that entry in place (same id and number).
create function public.fin__write_entry(
  p_entry_id   uuid,
  p_date       date,
  p_memo       text,
  p_source     text,
  p_source_id  uuid,
  p_source_ref text,
  p_lines      jsonb,
  p_check_lock boolean default true
) returns uuid
language plpgsql security definer set search_path = '' as $$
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
    raise exception 'Setiap baris jurnal harus memiliki akun.';
  end if;
  if v_count < 2 then
    raise exception 'Jurnal harus memiliki minimal dua baris bernilai.';
  end if;
  if v_debit <> v_credit then
    raise exception 'Jurnal tidak seimbang: total debit % ≠ total kredit %.', v_debit, v_credit;
  end if;

  if exists (
    select 1
      from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) as e (obj)
      left join public.fin_accounts a on a.id = public.fin__uuid(e.obj, 'account_id')
     where public.fin__uuid(e.obj, 'account_id') is not null and a.id is null
  ) then
    raise exception 'Jurnal memakai akun yang tidak ditemukan.';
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
      raise exception 'Jurnal tidak ditemukan.';
    end if;
    if p_check_lock then
      perform public.fin__check_open(v_old_date);
    end if;
    if exists (select 1 from public.fin_journal_lines where entry_id = v_id and reconciliation_id is not null) then
      raise exception 'Transaksi ini sudah direkonsiliasi dengan rekening koran. Batalkan rekonsiliasinya terlebih dahulu.';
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
$$;

create function public.fin__void_entry(p_entry_id uuid, p_reason text, p_check_lock boolean default true)
returns void
language plpgsql security definer set search_path = '' as $$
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
    raise exception 'Transaksi ini sudah direkonsiliasi dengan rekening koran. Batalkan rekonsiliasinya terlebih dahulu.';
  end if;
  update public.fin_journal_entries
     set status = 'void', voided_at = now(), voided_by = (select auth.uid()),
         void_reason = coalesce(p_reason, ''), updated_at = now()
   where id = p_entry_id;
  update public.fin_journal_lines set is_void = true where entry_id = p_entry_id;
  delete from public.fin_inventory_moves where entry_id = p_entry_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Jurnal Umum (manual journal entries)
-- ---------------------------------------------------------------------------
create function public.fin_save_journal(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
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
      raise exception 'Jurnal tidak ditemukan.';
    end if;
    if v_source <> 'manual' then
      raise exception 'Jurnal ini dibuat otomatis dari transaksi lain. Ubah transaksi sumbernya.';
    end if;
    if v_status = 'void' then
      raise exception 'Jurnal yang sudah dibatalkan tidak dapat diubah.';
    end if;
  end if;
  v_id := public.fin__write_entry(v_id, public.fin__date(p, 'date'), public.fin__text(p, 'memo'),
                                  'manual', null, null, p -> 'lines');
  perform public.fin__log(case when v_new then 'create' else 'update' end, 'journal', v_id::text,
    'Jurnal umum ' || (select entry_no from public.fin_journal_entries where id = v_id), p);
  return v_id;
end;
$$;

create function public.fin_void_journal(p_id uuid, p_reason text default '') returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_source text;
  v_no text;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select source, entry_no into v_source, v_no from public.fin_journal_entries where id = p_id;
  if not found then
    raise exception 'Jurnal tidak ditemukan.';
  end if;
  if v_source not in ('manual', 'opening') then
    raise exception 'Jurnal ini dibuat otomatis dari transaksi lain. Batalkan transaksi sumbernya.';
  end if;
  perform public.fin__void_entry(p_id, p_reason);
  perform public.fin__log('void', 'journal', p_id::text, 'Batalkan jurnal ' || v_no,
    jsonb_build_object('reason', p_reason));
end;
$$;

-- Saldo awal: one entry, rewritten on every save. Whatever does not balance is
-- carried to the opening-balance equity account.
-- p: {date, lines: [{account_id, debit, credit}]}
create function public.fin_save_opening_balances(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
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
           'account_id', l.account_id, 'debit', l.debit, 'credit', l.credit, 'description', 'Saldo awal')), '[]'::jsonb),
         coalesce(sum(coalesce(l.debit, 0) - coalesce(l.credit, 0)), 0)
    into v_lines, v_diff
    from jsonb_to_recordset(coalesce(p -> 'lines', '[]'::jsonb)) as l (account_id uuid, debit numeric, credit numeric)
   where coalesce(l.debit, 0) <> coalesce(l.credit, 0);

  select id into v_id from public.fin_journal_entries where source = 'opening' order by created_at limit 1;

  if jsonb_array_length(v_lines) = 0 then
    if v_id is not null then
      perform public.fin__void_entry(v_id, 'Saldo awal dikosongkan');
    end if;
    perform public.fin__log('update', 'opening', coalesce(v_id::text, ''), 'Saldo awal dikosongkan', null);
    return v_id;
  end if;

  if v_diff <> 0 then
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_id', public.fin__link('opening_equity'),
      'debit', greatest(-v_diff, 0), 'credit', greatest(v_diff, 0),
      'description', 'Penyeimbang saldo awal'));
  end if;

  v_id := public.fin__write_entry(v_id, v_date, 'Saldo awal', 'opening', null, null, v_lines);
  perform public.fin__log('update', 'opening', v_id::text, 'Simpan saldo awal per ' || to_char(v_date, 'DD/MM/YYYY'), null);
  return v_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Chart of accounts
-- ---------------------------------------------------------------------------
create function public.fin_save_account(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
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
    raise exception 'Kode dan nama akun wajib diisi.';
  end if;
  if not exists (select 1 from public.fin_account_categories where key = v_category) then
    raise exception 'Kategori akun tidak dikenal.';
  end if;
  if exists (select 1 from public.fin_accounts where code = v_code and id is distinct from v_id) then
    raise exception 'Kode akun % sudah dipakai.', v_code;
  end if;

  if v_id is null then
    insert into public.fin_accounts (code, name, category, description, is_active, bank_name, bank_account_no, bank_account_holder)
    values (v_code, v_name, v_category, public.fin__text(p, 'description'), v_active,
            public.fin__text(p, 'bank_name'), public.fin__text(p, 'bank_account_no'), public.fin__text(p, 'bank_account_holder'))
    returning id into v_id;
    perform public.fin__log('create', 'account', v_id::text, 'Akun baru ' || v_code || ' ' || v_name, p);
  else
    select * into v_old from public.fin_accounts where id = v_id for update;
    if not found then
      raise exception 'Akun tidak ditemukan.';
    end if;
    if v_old.category <> v_category and exists (select 1 from public.fin_journal_lines where account_id = v_id) then
      if (select class from public.fin_account_categories where key = v_old.category)
         <> (select class from public.fin_account_categories where key = v_category) then
        raise exception 'Akun yang sudah memiliki transaksi hanya dapat dipindah ke kategori sejenis (aset ke aset, beban ke beban, dst).';
      end if;
    end if;
    if not v_active and (v_old.is_system or exists (select 1 from public.fin_account_links where account_id = v_id)) then
      raise exception 'Akun ini dipakai oleh posting otomatis dan tidak dapat dinonaktifkan. Ganti dulu di Pemetaan Akun.';
    end if;
    update public.fin_accounts
       set code = v_code, name = v_name, category = v_category,
           description = public.fin__text(p, 'description'), is_active = v_active,
           bank_name = public.fin__text(p, 'bank_name'),
           bank_account_no = public.fin__text(p, 'bank_account_no'),
           bank_account_holder = public.fin__text(p, 'bank_account_holder'),
           updated_at = now()
     where id = v_id;
    perform public.fin__log('update', 'account', v_id::text, 'Ubah akun ' || v_code || ' ' || v_name,
      jsonb_build_object('before', to_jsonb(v_old), 'after', p));
  end if;
  return v_id;
end;
$$;

create function public.fin_delete_account(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_old public.fin_accounts%rowtype;
begin
  perform public.fin__require('owner', 'admin');
  select * into v_old from public.fin_accounts where id = p_id;
  if not found then
    raise exception 'Akun tidak ditemukan.';
  end if;
  if v_old.is_system then
    raise exception 'Akun sistem tidak dapat dihapus.';
  end if;
  begin
    delete from public.fin_accounts where id = p_id;
  exception when foreign_key_violation then
    raise exception 'Akun % masih dipakai transaksi atau pengaturan. Nonaktifkan saja bila tidak dipakai lagi.', v_old.code;
  end;
  perform public.fin__log('delete', 'account', p_id::text, 'Hapus akun ' || v_old.code || ' ' || v_old.name, to_jsonb(v_old));
end;
$$;

create function public.fin_set_account_link(p_key text, p_account_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_label text;
begin
  perform public.fin__require('owner', 'admin');
  if not exists (select 1 from public.fin_accounts where id = p_account_id and is_active) then
    raise exception 'Akun tidak ditemukan atau nonaktif.';
  end if;
  update public.fin_account_links set account_id = p_account_id where key = p_key returning label into v_label;
  if not found then
    raise exception 'Pemetaan akun "%" tidak dikenal.', p_key;
  end if;
  perform public.fin__log('update', 'account_link', p_key, 'Ubah pemetaan akun: ' || v_label,
    jsonb_build_object('account_id', p_account_id));
end;
$$;

-- ---------------------------------------------------------------------------
-- Taxes
-- ---------------------------------------------------------------------------
create function public.fin_save_tax(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := public.fin__uuid(p, 'id');
  v_name text := public.fin__text(p, 'name');
begin
  perform public.fin__require('owner', 'admin');
  if v_name = '' then
    raise exception 'Nama pajak wajib diisi.';
  end if;
  if exists (select 1 from public.fin_taxes where lower(name) = lower(v_name) and id is distinct from v_id) then
    raise exception 'Pajak "%" sudah ada.', v_name;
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
      raise exception 'Pajak tidak ditemukan.';
    end if;
  end if;
  perform public.fin__log('save', 'tax', v_id::text, 'Simpan pajak ' || v_name, p);
  return v_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Contacts
-- ---------------------------------------------------------------------------
create function public.fin_save_contact(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := public.fin__uuid(p, 'id');
  v_name text := public.fin__text(p, 'name');
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_name = '' then
    raise exception 'Nama kontak wajib diisi.';
  end if;
  if not (public.fin__bool(p, 'is_customer', false) or public.fin__bool(p, 'is_supplier', false)
          or public.fin__bool(p, 'is_employee', false) or public.fin__bool(p, 'is_other', false)) then
    raise exception 'Pilih minimal satu tipe kontak (pelanggan, supplier, karyawan, atau lainnya).';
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
    perform public.fin__log('create', 'contact', v_id::text, 'Kontak baru ' || v_name, null);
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
      raise exception 'Kontak tidak ditemukan.';
    end if;
    perform public.fin__log('update', 'contact', v_id::text, 'Ubah kontak ' || v_name, null);
  end if;
  return v_id;
end;
$$;

create function public.fin_delete_contact(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_name text;
  v_channel text;
begin
  perform public.fin__require('owner', 'admin');
  select name, channel into v_name, v_channel from public.fin_contacts where id = p_id;
  if not found then
    raise exception 'Kontak tidak ditemukan.';
  end if;
  if v_channel is not null then
    raise exception 'Kontak kanal penjualan tidak dapat dihapus.';
  end if;
  begin
    delete from public.fin_contacts where id = p_id;
  exception when foreign_key_violation then
    raise exception 'Kontak "%" sudah memiliki transaksi. Nonaktifkan saja bila tidak dipakai lagi.', v_name;
  end;
  perform public.fin__log('delete', 'contact', p_id::text, 'Hapus kontak ' || v_name, null);
end;
$$;

-- ---------------------------------------------------------------------------
-- Products
-- ---------------------------------------------------------------------------
-- p.components: [{component_id, qty}] (bundles only)
create function public.fin_save_product(p jsonb) returns uuid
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
                                     sales_account_id, cogs_account_id, inventory_account_id, is_active)
    values (v_sku, v_name, v_kind, coalesce(nullif(public.fin__text(p, 'unit'), ''), 'pcs'),
            public.fin__num(p, 'sell_price'), public.fin__num(p, 'buy_price'), public.fin__num(p, 'unit_cost'), v_track,
            public.fin__uuid(p, 'sales_account_id'), public.fin__uuid(p, 'cogs_account_id'),
            public.fin__uuid(p, 'inventory_account_id'), public.fin__bool(p, 'is_active', true))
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
           is_active = public.fin__bool(p, 'is_active', true), updated_at = now()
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

create function public.fin_delete_product(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_sku text;
begin
  perform public.fin__require('owner', 'admin');
  select sku into v_sku from public.fin_products where id = p_id;
  if not found then
    raise exception 'Produk tidak ditemukan.';
  end if;
  begin
    delete from public.fin_products where id = p_id;
  exception when foreign_key_violation then
    raise exception 'Produk % sudah memiliki transaksi atau menjadi komponen bundel. Nonaktifkan saja bila tidak dijual lagi.', v_sku;
  end;
  perform public.fin__log('delete', 'product', p_id::text, 'Hapus produk ' || v_sku, null);
end;
$$;

-- Cost of one unit of a product: its own standard cost, or for a bundle the
-- sum of its components.
create function public.fin__unit_cost(p_product_id uuid) returns numeric
language sql stable set search_path = '' as $$
  select case
           when p.kind = 'bundle' then coalesce((
             select sum(pc.qty * c.unit_cost)
               from public.fin_product_components pc
               join public.fin_products c on c.id = pc.component_id
              where pc.bundle_id = p.id), 0)
           when p.kind = 'goods' then p.unit_cost
           else 0
         end
    from public.fin_products p
   where p.id = p_product_id
$$;

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------
create function public.fin_save_settings(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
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
  perform public.fin__log('update', 'settings', '', 'Ubah pengaturan perusahaan',
    jsonb_build_object('before', to_jsonb(v_old), 'after', p));
end;
$$;

-- Tutup buku: everything on or before p_date becomes read-only. Null reopens.
create function public.fin_set_lock_date(p_date date) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_old date;
begin
  perform public.fin__require('owner', 'admin');
  select lock_date into v_old from public.fin_settings for update;
  if p_date is not null and p_date >= public.fin__today() then
    raise exception 'Tanggal tutup buku harus sebelum hari ini.';
  end if;
  update public.fin_settings set lock_date = p_date, updated_at = now(), updated_by = (select auth.uid());
  perform public.fin__log('update', 'lock_date', '',
    case when p_date is null then 'Buka kembali semua periode'
         else 'Tutup buku sampai ' || to_char(p_date, 'DD/MM/YYYY') end,
    jsonb_build_object('before', v_old, 'after', p_date));
end;
$$;
