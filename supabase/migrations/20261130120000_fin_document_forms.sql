-- =============================================================================
-- Treelogy Finance · 25 · Transaction forms with everything Jurnal's have
-- -----------------------------------------------------------------------------
-- Jurnal's sales/purchase invoice, expense and cash forms carry more than an
-- account and an amount (see claudedocs/jurnal-forms.md). A document now keeps:
--   * the contact's e-mail and billing address as written on it, and for a sale
--     the shipping info (address, date, carrier, tracking no., shipping fee);
--   * its own transaction number when one is typed, its term, message, tags and,
--     for an expense, how it was paid;
--   * an invoice discount (% or amount) on a sale, booked to Sales Discount;
--   * withholding (% or amount, on an account) and a deposit (on a cash/bank
--     account) settled with the document, so only the rest stays owed.
-- Terms and payment methods become lists of their own, seeded as Jurnal's.
-- A contact may carry its own receivable/payable account (Jurnal's account
-- mapping), used by its invoices.
-- =============================================================================

create table public.fin_terms (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (length(btrim(name)) between 1 and 60),
  days       integer not null default 0 check (days between 0 and 3650),
  is_active  boolean not null default true,
  sort       integer not null default 0,
  created_at timestamptz not null default now()
);
create unique index fin_terms_name_idx on public.fin_terms (lower(name));

create table public.fin_payment_methods (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (length(btrim(name)) between 1 and 60),
  is_active  boolean not null default true,
  sort       integer not null default 0,
  created_at timestamptz not null default now()
);
create unique index fin_payment_methods_name_idx on public.fin_payment_methods (lower(name));

insert into public.fin_terms (name, days, sort) values
  ('Net 7', 7, 1), ('Net 14', 14, 2), ('Net 15', 15, 3), ('Net 30', 30, 4), ('Net 60', 60, 5),
  ('Cash on Delivery', 0, 6), ('Custom', 0, 7);
insert into public.fin_payment_methods (name, sort) values
  ('Cash', 1), ('Check', 2), ('Bank Transfer', 3), ('Credit Card', 4), ('QRIS', 5);

alter table public.fin_terms enable row level security;
alter table public.fin_payment_methods enable row level security;
revoke all on table public.fin_terms, public.fin_payment_methods from anon, authenticated;
grant select on table public.fin_terms, public.fin_payment_methods to authenticated;
create policy fin_terms_member_read on public.fin_terms for select to authenticated using ((select public.fin_is_member()));
create policy fin_payment_methods_member_read on public.fin_payment_methods for select to authenticated using ((select public.fin_is_member()));

alter table public.fin_documents
  add column contact_email          text not null default '',
  add column billing_address        text not null default '',
  add column has_shipping           boolean not null default false,
  add column shipping_address       text not null default '',
  add column shipping_date          date,
  add column ship_via               text not null default '',
  add column tracking_no            text not null default '',
  add column shipping_fee           numeric(18, 2) not null default 0 check (shipping_fee >= 0),
  add column discount_type          text not null default 'pct' check (discount_type in ('pct', 'amount')),
  add column discount_value         numeric(18, 4) not null default 0 check (discount_value >= 0),
  add column discount_amount        numeric(18, 2) not null default 0 check (discount_amount >= 0),
  add column withholding_type       text not null default 'amount' check (withholding_type in ('pct', 'amount')),
  add column withholding_value      numeric(18, 4) not null default 0 check (withholding_value >= 0),
  add column withholding_amount     numeric(18, 2) not null default 0 check (withholding_amount >= 0),
  add column withholding_account_id uuid references public.fin_accounts (id),
  add column deposit_amount         numeric(18, 2) not null default 0 check (deposit_amount >= 0),
  add column deposit_account_id     uuid references public.fin_accounts (id),
  add column payment_method         text not null default '';

alter table public.fin_contacts
  add column receivable_account_id uuid references public.fin_accounts (id),
  add column payable_account_id    uuid references public.fin_accounts (id),
  add column default_term          text not null default '';

-- The receivable or payable account a contact's invoices use, when it has its own.
create or replace function public.fin__contact_account(p_contact uuid, p_kind text)
returns uuid language sql stable set search_path = '' as $$
  select case p_kind when 'ar' then c.receivable_account_id else c.payable_account_id end
    from public.fin_contacts c where c.id = p_contact
$$;
revoke all on function public.fin__contact_account(uuid, text) from public, anon, authenticated;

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
                                             unit_price, discount_pct, tax_id, amount, tax_amount, unit)
      values (v_id, v_count, v_product.id, v_account,
              coalesce(nullif(public.fin__text(r.obj, 'description'), ''), v_product.name, ''),
              v_qty, v_price, v_disc, v_tax_id, v_amount, v_ltax,
              left(coalesce(nullif(public.fin__text(r.obj, 'unit'), ''), v_product.unit, ''), 20));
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
    v_ship_fee := round(greatest(public.fin__num(p, 'shipping_fee'), 0), 2);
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
