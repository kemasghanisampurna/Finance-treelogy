-- =============================================================================
-- Treelogy Finance · 26 · Currencies and attachments, as Jurnal has them
-- -----------------------------------------------------------------------------
-- * Currency list (Other lists → Currency list): rupiah is the base; USD, EUR and
--   CNY at Jurnal's rates of 30 Nov 2026 (Kurs Pajak), editable. A transaction
--   may be in any listed currency: its amounts are typed and shown in that
--   currency and booked in rupiah at its exchange rate. Paying a foreign invoice
--   at another day's rate books the difference as a realised exchange gain/loss.
-- * Attachments: files (Excel, Word, PDF, JPG, PNG, ZIP; 10 MB each, 5 per
--   transaction) kept in a private storage bucket that only members can read
--   and only writers can add to; the API stores and serves them.
-- =============================================================================

create table public.fin_currencies (
  code       text primary key check (code ~ '^[A-Z]{3}$'),
  name       text not null default '',
  symbol     text not null default '',
  rate       numeric(18, 6) not null check (rate > 0),
  rate_date  date not null default (now() at time zone 'Asia/Makassar')::date,
  is_base    boolean not null default false,
  is_active  boolean not null default true,
  sort       integer not null default 0
);
insert into public.fin_currencies (code, name, symbol, rate, rate_date, is_base, sort) values
  ('IDR', 'Indonesian Rupiah', 'Rp', 1, '2026-11-30', true, 0),
  ('USD', 'US Dollar', '(US)$', 18263, '2026-11-30', false, 1),
  ('EUR', 'Euro', '€', 20054.16, '2026-11-30', false, 2),
  ('CNY', 'Chinese Yuan', '(CN)¥', 2736.45, '2026-11-30', false, 3);
alter table public.fin_currencies enable row level security;
revoke all on table public.fin_currencies from anon, authenticated;
grant select on table public.fin_currencies to authenticated;
create policy fin_currencies_member_read on public.fin_currencies for select to authenticated using ((select public.fin_is_member()));

alter table public.fin_documents
  add column currency      text not null default 'IDR' references public.fin_currencies (code),
  add column exchange_rate numeric(18, 6) not null default 1 check (exchange_rate > 0);
alter table public.fin_document_lines
  add column fx_unit_price numeric(18, 4);

create or replace function public.fin_save_currency(p jsonb)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_code text := upper(btrim(coalesce(public.fin__text(p, 'code'), '')));
  v_rate numeric := public.fin__num(p, 'rate');
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_code !~ '^[A-Z]{3}$' then
    raise exception 'A currency code is three letters, e.g. SGD.';
  end if;
  if v_code = 'IDR' then
    raise exception 'Rupiah is the base currency; its rate is always 1.';
  end if;
  if v_rate <= 0 then
    raise exception 'Enter the rate: how many rupiah one % is worth.', v_code;
  end if;
  insert into public.fin_currencies (code, name, symbol, rate, rate_date, sort)
  values (v_code, coalesce(public.fin__text(p, 'name'), ''), coalesce(nullif(public.fin__text(p, 'symbol'), ''), v_code), v_rate,
          coalesce(public.fin__date(p, 'rate_date'), public.fin__today()), 100)
  on conflict (code) do update
     set name = excluded.name, symbol = excluded.symbol, rate = excluded.rate, rate_date = excluded.rate_date,
         is_active = public.fin__bool(p, 'is_active', true);
  perform public.fin__log('update', 'currency', v_code, 'Currency ' || v_code || ' = Rp ' || v_rate, p);
  return v_code;
end;
$$;
revoke all on function public.fin_save_currency(jsonb) from public, anon;
grant execute on function public.fin_save_currency(jsonb) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Attachments.
-- Supabase's storage schema; absent in the local test database.
do $storage$
begin
  if to_regclass('storage.buckets') is null then
    return;
  end if;
  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('fin-attachments', 'fin-attachments', false, 10485760, array[
    'application/pdf', 'image/jpeg', 'image/png', 'application/zip', 'application/x-zip-compressed',
    'application/vnd.ms-excel', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'application/msword', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', 'text/csv'])
  on conflict (id) do nothing;
  execute $p$create policy fin_attachments_read on storage.objects for select to authenticated
    using (bucket_id = 'fin-attachments' and (select public.fin_is_member()))$p$;
  execute $p$create policy fin_attachments_add on storage.objects for insert to authenticated
    with check (bucket_id = 'fin-attachments' and (select public.fin_role()) in ('owner', 'admin', 'accountant'))$p$;
  execute $p$create policy fin_attachments_remove on storage.objects for delete to authenticated
    using (bucket_id = 'fin-attachments' and (select public.fin_role()) in ('owner', 'admin', 'accountant'))$p$;
end;
$storage$;

create table public.fin_attachments (
  id          uuid primary key default gen_random_uuid(),
  owner_type  text not null check (owner_type in ('document', 'journal', 'payment', 'asset', 'contact', 'product')),
  owner_id    uuid not null,
  path        text not null unique,
  file_name   text not null check (length(btrim(file_name)) between 1 and 200),
  mime_type   text not null default 'application/octet-stream',
  size_bytes  bigint not null check (size_bytes between 1 and 10485760),
  created_by  uuid,
  created_at  timestamptz not null default now()
);
create index fin_attachments_owner_idx on public.fin_attachments (owner_type, owner_id);
alter table public.fin_attachments enable row level security;
revoke all on table public.fin_attachments from anon, authenticated;
grant select on table public.fin_attachments to authenticated;
create policy fin_attachments_member_read on public.fin_attachments for select to authenticated using ((select public.fin_is_member()));

create or replace function public.fin_add_attachment(p jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_type text := public.fin__text(p, 'owner_type');
  v_owner uuid := public.fin__uuid(p, 'owner_id');
  v_id uuid;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if (select count(*) from public.fin_attachments where owner_type = v_type and owner_id = v_owner) >= 5 then
    raise exception 'A transaction can have at most 5 attachments.';
  end if;
  insert into public.fin_attachments (owner_type, owner_id, path, file_name, mime_type, size_bytes, created_by)
  values (v_type, v_owner, public.fin__text(p, 'path'), left(btrim(public.fin__text(p, 'file_name')), 200),
          coalesce(nullif(public.fin__text(p, 'mime_type'), ''), 'application/octet-stream'),
          public.fin__num(p, 'size_bytes')::bigint, (select auth.uid()))
  returning id into v_id;
  perform public.fin__log('create', 'attachment', v_id::text, 'Attach ' || public.fin__text(p, 'file_name'), null);
  return v_id;
end;
$$;

-- Removes the record and returns the stored path, for the API to delete the file.
create or replace function public.fin_delete_attachment(p_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_path text;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  delete from public.fin_attachments where id = p_id returning path into v_path;
  if v_path is null then
    raise exception 'Attachment not found.';
  end if;
  perform public.fin__log('delete', 'attachment', p_id::text, 'Remove attachment', null);
  return v_path;
end;
$$;
revoke all on function public.fin_add_attachment(jsonb), public.fin_delete_attachment(uuid) from public, anon;
grant execute on function public.fin_add_attachment(jsonb), public.fin_delete_attachment(uuid) to authenticated, service_role;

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
  v_custom_no text := nullif(btrim(public.fin__text(p, 'doc_no')), '');
  v_ship     boolean := public.fin__bool(p, 'shipping', false);
  v_ship_fee numeric := 0;
  v_disc_type text := coalesce(nullif(public.fin__text(p, 'discount_type'), ''), 'pct');
  v_disc_val numeric := greatest(public.fin__num(p, 'discount_value'), 0);
  v_disc_amt numeric := 0;
  v_wh_type  text := coalesce(nullif(public.fin__text(p, 'withholding_type'), ''), 'amount');
  v_wh_val   numeric := greatest(public.fin__num(p, 'withholding_value'), 0);
  v_wh_amt   numeric := 0;
  v_wh_acct  uuid := public.fin__uuid(p, 'withholding_account_id');
  v_dep_amt  numeric := greatest(public.fin__num(p, 'deposit_amount'), 0);
  v_dep_acct uuid := public.fin__uuid(p, 'deposit_account_id');
  v_settled  numeric := 0;
  v_open     numeric;
  v_tags     uuid[];
  v_currency text := upper(coalesce(nullif(btrim(public.fin__text(p, 'currency')), ''), 'IDR'));
  v_fx       numeric := 1;
  v_fx_price numeric;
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
    v_paid := v_old.amount_paid - v_old.withholding_amount - v_old.deposit_amount;
  end if;
  perform public.fin__check_open(v_date);

  -- Currency: amounts arrive in the document's currency and are booked in rupiah at
  -- its exchange rate, as Jurnal does ("(US)$ 1 = Rp18.263,00").
  if v_currency <> 'IDR' then
    if not exists (select 1 from public.fin_currencies where code = v_currency and is_active) then
      raise exception 'Currency % is not in the currency list.', v_currency;
    end if;
    v_fx := coalesce(nullif(public.fin__num(p, 'exchange_rate'), 0),
                     (select rate from public.fin_currencies where code = v_currency));
    if v_fx is null or v_fx <= 0 then
      raise exception 'Enter the exchange rate for %.', v_currency;
    end if;
    v_disc_val := case when v_disc_type = 'amount' then round(v_disc_val * v_fx, 2) else v_disc_val end;
    v_wh_val := case when v_wh_type = 'amount' then round(v_wh_val * v_fx, 2) else v_wh_val end;
    v_dep_amt := round(v_dep_amt * v_fx, 2);
  end if;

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

  if not v_new and v_paid > 0 and (v_old.currency <> v_currency or v_old.exchange_rate <> v_fx) then
    raise exception 'The currency and exchange rate cannot change once payments are recorded.';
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
  if v_custom_no is not null then
    if length(v_custom_no) > 60 then
      raise exception 'The transaction number is too long (60 characters at most).';
    end if;
    if exists (select 1 from public.fin_documents where doc_type = v_type and doc_no = v_custom_no and id is distinct from v_id) then
      raise exception 'Transaction number % is already used.', v_custom_no;
    end if;
  end if;
  if v_new then
    v_no := coalesce(v_custom_no, public.fin__next_no(v_type));
    insert into public.fin_documents (doc_type, doc_no, date, created_by)
    values (v_type, v_no, v_date, (select auth.uid()))
    returning id into v_id;
  else
    v_no := coalesce(v_custom_no, v_old.doc_no);
  end if;

  -- Lines --------------------------------------------------------------------
  delete from public.fin_document_lines where document_id = v_id;

  if v_type = 'transfer' then
    v_subtotal := round(public.fin__num(p, 'amount') * v_fx, 2);
  else
    for r in
      select e.obj, e.ord
        from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) with ordinality as e (obj, ord)
       order by e.ord
    loop
      v_account := public.fin__uuid(r.obj, 'account_id');
      v_fx_price := public.fin__num(r.obj, 'unit_price');
      v_price := round(v_fx_price * v_fx, 2);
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
                                             unit_price, discount_pct, tax_id, amount, tax_amount, unit, fx_unit_price)
      values (v_id, v_count, v_product.id, v_account,
              coalesce(nullif(public.fin__text(r.obj, 'description'), ''), v_product.name, ''),
              v_qty, v_price, v_disc, v_tax_id, v_amount, v_ltax,
              left(coalesce(nullif(public.fin__text(r.obj, 'unit'), ''), v_product.unit, ''), 20), v_fx_price);
      v_subtotal := v_subtotal + v_amount;
      v_tax := v_tax + v_ltax;
    end loop;
    if v_count = 0 then
      raise exception 'Add at least one transaction line.';
    end if;
  end if;

  -- What the document comes to, as Jurnal's footer adds it up: subtotal, minus the
  -- invoice discount, plus tax and the shipping fee; then what is settled on it at
  -- once (withholding, a deposit) before anything is still owed.
  if v_type = 'sales_invoice' and v_disc_val > 0 then
    v_disc_amt := round(case when v_disc_type = 'pct' then v_subtotal * least(v_disc_val, 100) / 100 else v_disc_val end, 2);
    if v_disc_amt > v_subtotal then
      raise exception 'The discount (%) is larger than the subtotal (%).', v_disc_amt, v_subtotal;
    end if;
  else
    v_disc_type := 'pct';
    v_disc_val := 0;
  end if;
  if v_type = 'sales_invoice' and v_ship then
    v_ship_fee := round(greatest(public.fin__num(p, 'shipping_fee'), 0) * v_fx, 2);
  end if;
  v_total := v_subtotal - v_disc_amt + v_tax + v_ship_fee;
  if v_total <= 0 then
    raise exception 'The transaction total must be greater than zero.';
  end if;

  if v_type in ('sales_invoice', 'purchase_invoice', 'expense', 'spend_money') and v_wh_val > 0 then
    v_wh_amt := round(case when v_wh_type = 'pct' then v_total * least(v_wh_val, 100) / 100 else v_wh_val end, 2);
    if v_wh_acct is null then
      raise exception 'Choose the account the withholding is recorded on.';
    end if;
  else
    v_wh_type := 'amount';
    v_wh_val := 0;
    v_wh_acct := null;
  end if;
  if v_type in ('sales_invoice', 'purchase_invoice') and v_dep_amt > 0 then
    if v_dep_acct is null then
      raise exception 'Choose the cash/bank account the deposit %.', case when v_type = 'sales_invoice' then 'went into' else 'was paid from' end;
    end if;
    select category into v_cat from public.fin_accounts where id = v_dep_acct and is_active;
    if v_cat is null or v_cat not in ('cash_bank', 'credit_card') then
      raise exception 'The deposit account must be an active Cash & bank or Credit card account.';
    end if;
  else
    v_dep_amt := 0;
    v_dep_acct := null;
  end if;
  v_settled := v_wh_amt + v_dep_amt;
  if v_settled > v_total then
    raise exception 'Withholding and deposit (%) are more than the total (%).', v_settled, v_total;
  end if;
  if v_paid + v_settled > v_total then
    raise exception 'The new total (%) is less than what is already paid on it (%).', v_total, v_paid + v_settled;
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

    -- Invoice discount and shipping fee.
    if v_disc_amt > 0 then
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', public.fin__link('sales_discount'), 'debit', v_disc_amt, 'description', 'Discount ' || v_no, 'contact_id', v_contact));
    end if;
    if v_ship_fee > 0 then
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', public.fin__link('sales_shipping'), 'credit', v_ship_fee, 'description', 'Shipping fee ' || v_no, 'contact_id', v_contact));
    end if;

    -- The other side: receivable, payable or cash, less what is settled at once.
    v_open := v_total - v_settled;
    if v_type = 'sales_invoice' then
      v_control := coalesce(v_old.control_account_id, public.fin__contact_account(v_contact, 'ar'), public.fin__link('ar'));
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_control, 'debit', v_open, 'description', 'Receivable ' || v_no, 'contact_id', v_contact));
    elsif v_type = 'purchase_invoice' or (v_type = 'expense' and v_cash is null) then
      v_control := coalesce(v_old.control_account_id, public.fin__contact_account(v_contact, 'ap'), public.fin__link('ap'));
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_control, 'credit', v_open, 'description', 'Payable ' || v_no, 'contact_id', v_contact));
    elsif v_type = 'receive_money' then
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_cash, 'debit', v_total, 'description', 'Receive money ' || v_no, 'contact_id', v_contact));
    else
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_cash, 'credit', v_open, 'description', public.fin__doc_label(v_type) || ' ' || v_no,
        'contact_id', v_contact));
    end if;
    -- Withholding: the customer's tax prepaid for us (a claim on the tax office), or
    -- tax we withheld from a vendor and owe the tax office.
    if v_wh_amt > 0 then
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_wh_acct, case when v_is_sale then 'debit' else 'credit' end, v_wh_amt,
        'description', 'Withholding ' || v_no, 'contact_id', v_contact));
    end if;
    -- Deposit: money that changed hands with the invoice.
    if v_dep_amt > 0 then
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_dep_acct, case when v_is_sale then 'debit' else 'credit' end, v_dep_amt,
        'description', 'Deposit ' || v_no, 'contact_id', v_contact));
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
      v_paid := v_paid + v_settled;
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
         doc_no = v_no,
         message = left(coalesce(public.fin__text(p, 'message'), ''), 1000),
         term_name = left(coalesce(public.fin__text(p, 'term_name'), ''), 60),
         contact_email = left(coalesce(public.fin__text(p, 'email'), ''), 200),
         billing_address = left(coalesce(public.fin__text(p, 'billing_address'), ''), 500),
         has_shipping = v_ship,
         shipping_address = case when v_ship then left(coalesce(public.fin__text(p, 'shipping_address'), ''), 500) else '' end,
         shipping_date = case when v_ship then public.fin__date(p, 'shipping_date') end,
         ship_via = case when v_ship then left(coalesce(public.fin__text(p, 'ship_via'), ''), 100) else '' end,
         tracking_no = case when v_ship then left(coalesce(public.fin__text(p, 'tracking_no'), ''), 100) else '' end,
         shipping_fee = v_ship_fee,
         discount_type = v_disc_type,
         discount_value = v_disc_val,
         discount_amount = v_disc_amt,
         withholding_type = v_wh_type,
         withholding_value = v_wh_val,
         withholding_amount = v_wh_amt,
         withholding_account_id = v_wh_acct,
         deposit_amount = v_dep_amt,
         deposit_account_id = v_dep_acct,
         payment_method = left(coalesce(public.fin__text(p, 'payment_method'), ''), 60),
         currency = v_currency,
         exchange_rate = v_fx,
         journal_entry_id = v_entry,
         updated_at = now()
   where id = v_id;

  -- Tags, when the form sends them.
  if p ? 'tag_ids' then
    select coalesce(array_agg(distinct t.id), '{}') into v_tags
      from jsonb_array_elements_text(coalesce(p -> 'tag_ids', '[]'::jsonb)) x
      join public.fin_tags t on t.id = x.value::uuid;
    delete from public.fin_document_tags where document_id = v_id and tag_id <> all (v_tags);
    insert into public.fin_document_tags (document_id, tag_id) select v_id, unnest(v_tags) on conflict do nothing;
  end if;

  perform public.fin__log(case when v_new then 'create' else 'update' end, v_type, v_id::text,
    case when v_new then 'Create ' else 'Edit ' end || public.fin__doc_label(v_type) || ' ' || v_no,
    jsonb_build_object('total', v_total, 'contact', v_cname,
                       'total_before', case when v_new then null else v_old.total end));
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
  v_cash_amt numeric := 0;
  v_part    numeric;
  v_fx_diff numeric := 0;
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
           round(public.fin__num(e.obj, 'amount'), 2) as amount,
           public.fin__num(e.obj, 'fx_amount') as fx_amount,
           public.fin__num(e.obj, 'fx_rate') as fx_rate
      from jsonb_array_elements(coalesce(p -> 'allocations', '[]'::jsonb)) as e (obj)
  loop
    -- A foreign-currency invoice is paid in its own currency at the day's rate: the
    -- receivable/payable clears at the invoice's rate, the cash moves at today's, and
    -- the difference is a realised exchange gain or loss (Jurnal's account mapping).
    v_part := null;
    if r.fx_amount > 0 then
      select * into v_doc from public.fin_documents where id = r.document_id;
      if v_doc.currency is not null and v_doc.currency <> 'IDR' then
        r.amount := round(r.fx_amount * v_doc.exchange_rate, 2);
        v_part := round(r.fx_amount * coalesce(nullif(r.fx_rate, 0), v_doc.exchange_rate), 2);
        -- The last part pays exactly what is left, whatever the rounding.
        if r.amount > v_doc.balance_due and r.amount - v_doc.balance_due < 1 then
          r.amount := v_doc.balance_due;
        end if;
      end if;
    end if;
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
    v_cash_amt := v_cash_amt + coalesce(v_part, r.amount);
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_id', v_doc.control_account_id,
      case when v_dir = 'in' then 'credit' else 'debit' end, r.amount,
      'description', 'Payment ' || v_doc.doc_no,
      'contact_id', v_doc.contact_id));
  end loop;

  if v_total <= 0 then
    raise exception 'Enter a payment amount for at least one invoice.';
  end if;

  v_fx_diff := v_cash_amt - v_total;
  if v_fx_diff <> 0 then
    -- Money in above the receivable, or out below the payable, is a gain (credit).
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_id', public.fin__link('fx_realised'),
      case when (v_dir = 'in') = (v_fx_diff > 0) then 'credit' else 'debit' end, abs(v_fx_diff),
      'description', 'Realised exchange difference ' || v_no, 'contact_id', v_contact));
  end if;
  v_lines := v_lines || jsonb_build_array(jsonb_build_object(
    'account_id', v_cash,
    case when v_dir = 'in' then 'debit' else 'credit' end, v_cash_amt,
    'description', case when v_dir = 'in' then 'Receive payment ' else 'Pay bill ' end || v_no,
    'contact_id', v_contact));

  v_entry := public.fin__write_entry(null, v_date,
    case when v_dir = 'in' then 'Receive payment ' else 'Purchase payment ' end || v_no
      || coalesce(' · ' || (select name from public.fin_contacts where id = v_contact), ''),
    'payment', v_id, null, v_lines);

  update public.fin_payments
     set amount = v_cash_amt, contact_id = v_contact, journal_entry_id = v_entry
   where id = v_id;

  perform public.fin__log('create', 'payment', v_id::text,
    case when v_dir = 'in' then 'Receive payment ' else 'Pay bill ' end || v_no,
    jsonb_build_object('amount', v_total));
  return v_id;
end;
$function$;
