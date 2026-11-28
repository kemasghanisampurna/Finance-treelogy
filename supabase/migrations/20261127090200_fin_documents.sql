-- =============================================================================
-- Treelogy Finance · 03 · Documents, payments, inventory
-- -----------------------------------------------------------------------------
-- Faktur penjualan, faktur pembelian, biaya, terima uang, kirim uang, transfer:
-- one table, one save function, one posting rule per type.
-- =============================================================================

create function public.fin__doc_label(p_type text) returns text
language sql immutable set search_path = '' as $$
  select case p_type
    when 'sales_invoice' then 'Faktur Penjualan'
    when 'purchase_invoice' then 'Faktur Pembelian'
    when 'expense' then 'Biaya'
    when 'receive_money' then 'Terima Uang'
    when 'spend_money' then 'Kirim Uang'
    when 'transfer' then 'Transfer Uang'
    else p_type
  end
$$;

-- Turns "n units of product X" into the stock that actually leaves the shelf:
-- the product itself, or each component of a bundle. Services and untracked
-- goods produce nothing.
-- p_items: [{product_id, qty}]
create function public.fin__explode(p_items jsonb)
returns table (
  product_id uuid, component_id uuid, qty numeric, unit_cost numeric,
  cogs_account_id uuid, inventory_account_id uuid
)
language sql stable security definer set search_path = '' as $$
  with items as (
    select public.fin__uuid(e.obj, 'product_id') as product_id,
           public.fin__num(e.obj, 'qty') as qty
      from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) as e (obj)
  ),
  links as (
    select (select account_id from public.fin_account_links where key = 'cogs') as cogs,
           (select account_id from public.fin_account_links where key = 'inventory') as inventory
  )
  select p.id, p.id, i.qty, p.unit_cost,
         coalesce(p.cogs_account_id, l.cogs), coalesce(p.inventory_account_id, l.inventory)
    from items i
    join public.fin_products p on p.id = i.product_id
   cross join links l
   where p.kind = 'goods' and p.track_inventory and i.qty <> 0
  union all
  select b.id, c.id, i.qty * pc.qty, c.unit_cost,
         coalesce(b.cogs_account_id, c.cogs_account_id, l.cogs), coalesce(c.inventory_account_id, l.inventory)
    from items i
    join public.fin_products b on b.id = i.product_id and b.kind = 'bundle'
    join public.fin_product_components pc on pc.bundle_id = b.id
    join public.fin_products c on c.id = pc.component_id and c.kind = 'goods' and c.track_inventory
   cross join links l
   where i.qty <> 0
$$;

-- ---------------------------------------------------------------------------
-- Save (create or edit) a document and post it
-- ---------------------------------------------------------------------------
-- p: {id?, doc_type, date, due_date?, contact_id?, cash_account_id?, to_account_id?,
--     price_includes_tax?, reference?, memo?, amount? (transfer),
--     lines: [{product_id?, account_id?, description?, qty, unit_price, discount_pct?, tax_id?}]}
create function public.fin_save_document(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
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
begin
  perform public.fin__require('owner', 'admin', 'accountant');

  if v_type not in ('sales_invoice', 'purchase_invoice', 'expense', 'receive_money', 'spend_money', 'transfer') then
    raise exception 'Jenis transaksi tidak dikenal.';
  end if;
  v_is_sale := v_type in ('sales_invoice', 'receive_money');

  if not v_new then
    select * into v_old from public.fin_documents where id = v_id for update;
    if not found then
      raise exception 'Transaksi tidak ditemukan.';
    end if;
    if v_old.status = 'void' then
      raise exception 'Transaksi yang sudah dibatalkan tidak dapat diubah.';
    end if;
    if v_old.doc_type <> v_type then
      raise exception 'Jenis transaksi tidak dapat diubah.';
    end if;
    perform public.fin__check_open(v_old.date);
    v_paid := v_old.amount_paid;
  end if;
  perform public.fin__check_open(v_date);

  -- Rules per type -----------------------------------------------------------
  if v_type = 'sales_invoice' and v_contact is null then
    raise exception 'Pilih pelanggan untuk faktur penjualan.';
  end if;
  if v_type = 'purchase_invoice' and v_contact is null then
    raise exception 'Pilih supplier untuk faktur pembelian.';
  end if;
  if v_type in ('receive_money', 'spend_money', 'transfer') and v_cash is null then
    raise exception 'Pilih akun kas/bank.';
  end if;
  if v_type = 'expense' and v_cash is null and v_contact is null then
    raise exception 'Biaya yang dibayar nanti memerlukan penerima (kontak) agar tercatat sebagai hutang.';
  end if;
  if v_type = 'transfer' then
    if v_to is null or v_to = v_cash then
      raise exception 'Pilih akun tujuan transfer yang berbeda dari akun asal.';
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
        raise exception 'Akun pembayaran harus berkategori Kas & Bank atau Kartu Kredit yang aktif.';
      end if;
    end if;
  end loop;

  if v_contact is not null then
    select name into v_cname from public.fin_contacts where id = v_contact;
    if v_cname is null then
      raise exception 'Kontak tidak ditemukan.';
    end if;
  end if;

  if not v_new and v_paid > 0 and v_old.cash_account_id is null and v_type in ('sales_invoice', 'purchase_invoice', 'expense') then
    if v_contact is distinct from v_old.contact_id then
      raise exception 'Kontak tidak dapat diganti karena transaksi ini sudah menerima pembayaran.';
    end if;
    if v_type = 'expense' and v_cash is not null then
      raise exception 'Biaya ini sudah memiliki pembayaran, cara bayarnya tidak dapat diubah.';
    end if;
  end if;

  -- Header -------------------------------------------------------------------
  if v_new then
    v_no := public.fin__next_no(v_type);
    insert into public.fin_documents (doc_type, doc_no, date, created_by)
    values (v_type, v_no, v_date, (select auth.uid()))
    returning id into v_id;
  else
    v_no := v_old.doc_no;
  end if;

  -- Lines --------------------------------------------------------------------
  delete from public.fin_document_lines where document_id = v_id;

  if v_type = 'transfer' then
    v_subtotal := round(public.fin__num(p, 'amount'), 2);
  else
    for r in
      select e.obj, e.ord
        from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) with ordinality as e (obj, ord)
       order by e.ord
    loop
      v_account := public.fin__uuid(r.obj, 'account_id');
      v_price := public.fin__num(r.obj, 'unit_price');
      v_qty := public.fin__num(r.obj, 'qty');
      v_disc := public.fin__num(r.obj, 'discount_pct');
      v_tax_id := public.fin__uuid(r.obj, 'tax_id');
      v_product := null;
      if public.fin__uuid(r.obj, 'product_id') is not null then
        select * into v_product from public.fin_products where id = public.fin__uuid(r.obj, 'product_id');
        if v_product.id is null then
          raise exception 'Baris %: produk tidak ditemukan.', r.ord;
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
        raise exception 'Baris %: kuantitas dan harga tidak boleh negatif.', r.ord;
      end if;
      if v_disc < 0 or v_disc > 100 then
        raise exception 'Baris %: diskon harus antara 0 dan 100%%.', r.ord;
      end if;

      if v_account is null and v_product.id is not null then
        if v_type = 'sales_invoice' then
          v_account := coalesce(v_product.sales_account_id, public.fin__link('sales'));
        elsif v_type = 'purchase_invoice' and v_product.kind = 'goods' and v_product.track_inventory then
          v_account := coalesce(v_product.inventory_account_id, public.fin__link('inventory'));
        end if;
      end if;
      if v_account is null then
        raise exception 'Baris %: pilih akun.', r.ord;
      end if;
      if v_type = 'purchase_invoice' and v_product.kind = 'bundle' then
        raise exception 'Baris %: bundel tidak dapat dibeli. Catat pembelian komponennya.', r.ord;
      end if;

      v_gross := round(v_qty * v_price * (1 - v_disc / 100), 2);
      v_rate := 0;
      if v_tax_id is not null then
        select rate into v_rate from public.fin_taxes where id = v_tax_id;
        if v_rate is null then
          raise exception 'Baris %: pajak tidak ditemukan.', r.ord;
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
                                             unit_price, discount_pct, tax_id, amount, tax_amount)
      values (v_id, v_count, v_product.id, v_account,
              coalesce(nullif(public.fin__text(r.obj, 'description'), ''), v_product.name, ''),
              v_qty, v_price, v_disc, v_tax_id, v_amount, v_ltax);
      v_subtotal := v_subtotal + v_amount;
      v_tax := v_tax + v_ltax;
    end loop;
    if v_count = 0 then
      raise exception 'Tambahkan minimal satu baris transaksi.';
    end if;
  end if;

  v_total := v_subtotal + v_tax;
  if v_total <= 0 then
    raise exception 'Total transaksi harus lebih dari nol.';
  end if;
  if v_paid > v_total then
    raise exception 'Total baru (%) lebih kecil dari pembayaran yang sudah diterima (%).', v_total, v_paid;
  end if;

  -- Journal ------------------------------------------------------------------
  v_memo := public.fin__doc_label(v_type) || ' ' || v_no
            || coalesce(' · ' || v_cname, '')
            || coalesce(' · ' || nullif(public.fin__text(p, 'memo'), ''), '');

  if v_type = 'transfer' then
    v_lines := jsonb_build_array(
      jsonb_build_object('account_id', v_to, 'debit', v_total, 'description', 'Transfer masuk'),
      jsonb_build_object('account_id', v_cash, 'credit', v_total, 'description', 'Transfer keluar'));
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

    -- The other side: receivable, payable or cash.
    if v_type = 'sales_invoice' then
      v_control := coalesce(v_old.control_account_id, public.fin__link('ar'));
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_control, 'debit', v_total, 'description', 'Piutang ' || v_no, 'contact_id', v_contact));
    elsif v_type = 'purchase_invoice' or (v_type = 'expense' and v_cash is null) then
      v_control := coalesce(v_old.control_account_id, public.fin__link('ap'));
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_control, 'credit', v_total, 'description', 'Hutang ' || v_no, 'contact_id', v_contact));
    elsif v_type = 'receive_money' then
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_cash, 'debit', v_total, 'description', 'Terima uang ' || v_no, 'contact_id', v_contact));
    else
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'account_id', v_cash, 'credit', v_total, 'description', public.fin__doc_label(v_type) || ' ' || v_no,
        'contact_id', v_contact));
    end if;

    -- Cost of goods sold.
    if v_type = 'sales_invoice' then
      v_lines := v_lines || coalesce((
        select jsonb_agg(x.line)
          from (
            select jsonb_build_object('account_id', e.cogs_account_id, 'debit', sum(round(e.qty * e.unit_cost, 2)),
                                      'description', 'Harga pokok ' || v_no) as line
              from public.fin__explode((
                     select jsonb_agg(jsonb_build_object('product_id', l.product_id, 'qty', l.qty))
                       from public.fin_document_lines l
                      where l.document_id = v_id and l.product_id is not null)) e
             group by e.cogs_account_id
            union all
            select jsonb_build_object('account_id', e.inventory_account_id, 'credit', sum(round(e.qty * e.unit_cost, 2)),
                                      'description', 'Persediaan keluar ' || v_no)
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
         journal_entry_id = v_entry,
         updated_at = now()
   where id = v_id;

  perform public.fin__log(case when v_new then 'create' else 'update' end, v_type, v_id::text,
    case when v_new then 'Buat ' else 'Ubah ' end || public.fin__doc_label(v_type) || ' ' || v_no,
    jsonb_build_object('total', v_total, 'contact', v_cname,
                       'total_before', case when v_new then null else v_old.total end));
  return v_id;
end;
$$;

create function public.fin_void_document(p_id uuid, p_reason text default '') returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_doc public.fin_documents%rowtype;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select * into v_doc from public.fin_documents where id = p_id for update;
  if not found then
    raise exception 'Transaksi tidak ditemukan.';
  end if;
  if v_doc.status = 'void' then
    return;
  end if;
  if exists (
    select 1 from public.fin_payment_allocations pa
      join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted'
     where pa.document_id = p_id
  ) then
    raise exception 'Transaksi ini sudah memiliki pembayaran. Batalkan pembayarannya terlebih dahulu.';
  end if;
  perform public.fin__void_entry(v_doc.journal_entry_id, p_reason);
  update public.fin_documents
     set status = 'void', amount_paid = 0, voided_at = now(), void_reason = coalesce(p_reason, ''), updated_at = now()
   where id = p_id;
  perform public.fin__log('void', v_doc.doc_type, p_id::text,
    'Batalkan ' || public.fin__doc_label(v_doc.doc_type) || ' ' || v_doc.doc_no,
    jsonb_build_object('reason', p_reason, 'total', v_doc.total));
end;
$$;

-- ---------------------------------------------------------------------------
-- Payments against open invoices, bills and pay-later expenses
-- ---------------------------------------------------------------------------
-- p: {direction: 'in'|'out', date, cash_account_id, reference?, memo?,
--     allocations: [{document_id, amount}]}
create function public.fin_save_payment(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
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
  r         record;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_dir not in ('in', 'out') then
    raise exception 'Arah pembayaran tidak dikenal.';
  end if;
  perform public.fin__check_open(v_date);
  select category into v_cat from public.fin_accounts where id = v_cash and is_active;
  if v_cat is null or v_cat not in ('cash_bank', 'credit_card') then
    raise exception 'Pilih akun kas/bank yang aktif.';
  end if;

  v_no := public.fin__next_no(case when v_dir = 'in' then 'payment_in' else 'payment_out' end);
  insert into public.fin_payments (pay_no, direction, date, cash_account_id, amount, reference, memo, created_by)
  values (v_no, v_dir, v_date, v_cash, 1, public.fin__text(p, 'reference'), public.fin__text(p, 'memo'), (select auth.uid()))
  returning id into v_id;

  for r in
    select public.fin__uuid(e.obj, 'document_id') as document_id,
           round(public.fin__num(e.obj, 'amount'), 2) as amount
      from jsonb_array_elements(coalesce(p -> 'allocations', '[]'::jsonb)) as e (obj)
  loop
    if r.amount = 0 then
      continue;
    end if;
    if r.amount < 0 then
      raise exception 'Nilai pembayaran tidak boleh negatif.';
    end if;
    select * into v_doc from public.fin_documents where id = r.document_id for update;
    if not found then
      raise exception 'Tagihan tidak ditemukan.';
    end if;
    if v_dir = 'in' and v_doc.doc_type <> 'sales_invoice' then
      raise exception '% bukan faktur penjualan.', v_doc.doc_no;
    end if;
    if v_dir = 'out' and not (v_doc.doc_type = 'purchase_invoice' or (v_doc.doc_type = 'expense' and v_doc.cash_account_id is null)) then
      raise exception '% bukan tagihan yang dapat dibayar.', v_doc.doc_no;
    end if;
    if v_doc.status not in ('open', 'partial') then
      raise exception '% sudah lunas atau dibatalkan.', v_doc.doc_no;
    end if;
    if r.amount > v_doc.balance_due then
      raise exception 'Pembayaran untuk % (%) melebihi sisa tagihan (%).', v_doc.doc_no, r.amount, v_doc.balance_due;
    end if;
    if v_contact is null then
      v_contact := v_doc.contact_id;
    elsif v_contact is distinct from v_doc.contact_id then
      raise exception 'Satu pembayaran hanya untuk tagihan dari kontak yang sama.';
    end if;

    insert into public.fin_payment_allocations (payment_id, document_id, amount) values (v_id, v_doc.id, r.amount);
    update public.fin_documents
       set amount_paid = amount_paid + r.amount,
           status = case when amount_paid + r.amount >= total then 'paid' else 'partial' end,
           updated_at = now()
     where id = v_doc.id;

    v_total := v_total + r.amount;
    v_lines := v_lines || jsonb_build_array(jsonb_build_object(
      'account_id', v_doc.control_account_id,
      case when v_dir = 'in' then 'credit' else 'debit' end, r.amount,
      'description', 'Pembayaran ' || v_doc.doc_no,
      'contact_id', v_doc.contact_id));
  end loop;

  if v_total <= 0 then
    raise exception 'Isi nilai pembayaran untuk minimal satu tagihan.';
  end if;

  v_lines := v_lines || jsonb_build_array(jsonb_build_object(
    'account_id', v_cash,
    case when v_dir = 'in' then 'debit' else 'credit' end, v_total,
    'description', case when v_dir = 'in' then 'Terima pembayaran ' else 'Bayar tagihan ' end || v_no,
    'contact_id', v_contact));

  v_entry := public.fin__write_entry(null, v_date,
    case when v_dir = 'in' then 'Terima Pembayaran ' else 'Pembayaran Pembelian ' end || v_no
      || coalesce(' · ' || (select name from public.fin_contacts where id = v_contact), ''),
    'payment', v_id, null, v_lines);

  update public.fin_payments
     set amount = v_total, contact_id = v_contact, journal_entry_id = v_entry
   where id = v_id;

  perform public.fin__log('create', 'payment', v_id::text,
    case when v_dir = 'in' then 'Terima pembayaran ' else 'Bayar tagihan ' end || v_no,
    jsonb_build_object('amount', v_total));
  return v_id;
end;
$$;

create function public.fin_void_payment(p_id uuid, p_reason text default '') returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_pay public.fin_payments%rowtype;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select * into v_pay from public.fin_payments where id = p_id for update;
  if not found then
    raise exception 'Pembayaran tidak ditemukan.';
  end if;
  if v_pay.status = 'void' then
    return;
  end if;
  perform public.fin__void_entry(v_pay.journal_entry_id, p_reason);

  update public.fin_documents d
     set amount_paid = d.amount_paid - pa.amount,
         status = case when d.amount_paid - pa.amount <= 0 then 'open' else 'partial' end,
         updated_at = now()
    from public.fin_payment_allocations pa
   where pa.payment_id = p_id and d.id = pa.document_id;

  update public.fin_payments
     set status = 'void', voided_at = now(), void_reason = coalesce(p_reason, '')
   where id = p_id;
  perform public.fin__log('void', 'payment', p_id::text, 'Batalkan pembayaran ' || v_pay.pay_no,
    jsonb_build_object('reason', p_reason, 'amount', v_pay.amount));
end;
$$;

-- ---------------------------------------------------------------------------
-- Stock adjustment / opening stock
-- ---------------------------------------------------------------------------
-- p: {date, memo?, mode: 'adjustment' | 'opening',
--     lines: [{product_id, qty (may be negative), unit_cost?}]}
-- adjustment posts Persediaan against Penyesuaian Persediaan.
-- opening only records quantities: their value arrives with the opening
-- balance of the inventory account, so posting it here would count it twice.
create function public.fin_adjust_inventory(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_date  date := public.fin__date(p, 'date');
  v_mode  text := coalesce(nullif(public.fin__text(p, 'mode'), ''), 'adjustment');
  v_memo  text := public.fin__text(p, 'memo');
  v_entry uuid;
  v_lines jsonb;
  v_count integer;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_mode not in ('adjustment', 'opening') then
    raise exception 'Mode penyesuaian tidak dikenal.';
  end if;
  perform public.fin__check_open(v_date);

  create temporary table fin__adj on commit drop as
  select pr.id as product_id, pr.sku,
         public.fin__num(e.obj, 'qty') as qty,
         coalesce(nullif(public.fin__num(e.obj, 'unit_cost'), 0), pr.unit_cost) as unit_cost,
         coalesce(pr.inventory_account_id, public.fin__link('inventory')) as inventory_account_id
    from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) as e (obj)
    join public.fin_products pr on pr.id = public.fin__uuid(e.obj, 'product_id')
   where pr.kind = 'goods' and pr.track_inventory and public.fin__num(e.obj, 'qty') <> 0;

  select count(*) into v_count from fin__adj;
  if v_count = 0 then
    drop table fin__adj;
    raise exception 'Isi kuantitas untuk minimal satu produk yang stoknya dilacak.';
  end if;

  if v_mode = 'adjustment' then
    select jsonb_agg(x.line) into v_lines
      from (
        select jsonb_build_object('account_id', inventory_account_id,
                                  'debit', sum(round(qty * unit_cost, 2)),
                                  'description', 'Penyesuaian persediaan') as line
          from fin__adj group by inventory_account_id
        union all
        select jsonb_build_object('account_id', public.fin__link('inventory_adjustment'),
                                  'credit', sum(round(qty * unit_cost, 2)),
                                  'description', 'Penyesuaian persediaan')
          from fin__adj
      ) x;
    if (select coalesce(sum(round(qty * unit_cost, 2)), 0) from fin__adj) <> 0 then
      v_entry := public.fin__write_entry(null, v_date,
        'Penyesuaian Persediaan' || coalesce(' · ' || nullif(v_memo, ''), ''),
        'inventory_adjustment', null, null, v_lines);
    end if;
  end if;

  insert into public.fin_inventory_moves (date, product_id, qty, unit_cost, value, source, entry_id, note)
  select v_date, product_id, qty, unit_cost, round(qty * unit_cost, 2),
         case when v_mode = 'opening' then 'opening' else 'adjustment' end, v_entry, v_memo
    from fin__adj;

  drop table fin__adj;
  perform public.fin__log('create', 'inventory_adjustment', coalesce(v_entry::text, ''),
    case when v_mode = 'opening' then 'Catat stok awal' else 'Penyesuaian persediaan' end
      || ' (' || v_count || ' produk)', p);
  return v_entry;
end;
$$;
