-- =============================================================================
-- Treelogy Finance · 31 · Every kind of purchase Jurnal creates
-- -----------------------------------------------------------------------------
-- Jurnal's "Create new purchase" offers five documents; Finance had only the
-- invoice. The other four book nothing, as in Jurnal:
--
--   purchase_request  a staff member asks for goods: requester, e-mail, urgency,
--                     budget year, products and quantities (no prices).
--   purchase_quote    a vendor's offer: vendor, products, prices, expiry date.
--   purchase_order    what Treelogy orders from the vendor.
--   purchase_join     several open invoices of one vendor gathered into one bill
--                     with its own due date; it follows its invoices' payments.
--
-- A request becomes a quote or an order, a quote an order or an invoice, an order
-- an invoice: the new document records where it came from (source_id) and the
-- one it came from is Closed. Voiding the new document opens its source again.
-- Only the purchase invoice is booked; the others never touch the ledger.
-- =============================================================================

alter table public.fin_documents
  drop constraint fin_documents_doc_type_check,
  add constraint fin_documents_doc_type_check check (doc_type in (
    'sales_invoice', 'purchase_invoice', 'expense', 'receive_money', 'spend_money', 'transfer',
    'purchase_order', 'purchase_quote', 'purchase_request', 'purchase_join')),
  drop constraint fin_documents_status_check,
  add constraint fin_documents_status_check check (status in ('open', 'partial', 'paid', 'void', 'closed')),
  add column if not exists requester   text not null default '',
  add column if not exists urgency     text not null default '' check (urgency in ('', 'low', 'medium', 'high')),
  add column if not exists budget_year integer check (budget_year between 2000 and 2100),
  add column if not exists source_id   uuid references public.fin_documents (id) on delete set null,
  add column if not exists join_id     uuid references public.fin_documents (id) on delete set null;
create index if not exists fin_documents_source_idx on public.fin_documents (source_id) where source_id is not null;
create index if not exists fin_documents_join_idx on public.fin_documents (join_id) where join_id is not null;

-- A request line names a product and a quantity, not an account.
alter table public.fin_document_lines alter column account_id drop not null;

insert into public.fin_sequences (key, prefix, pad) values
  ('purchase_request', 'PR-', 5),
  ('purchase_quote', 'PQ-', 5),
  ('purchase_order', 'PO-', 5),
  ('purchase_join', 'JI-', 5)
on conflict (key) do nothing;

create or replace function public.fin__doc_label(p_type text)
returns text language sql immutable set search_path = '' as $$
  select case p_type
    when 'sales_invoice' then 'Sales invoice'
    when 'purchase_invoice' then 'Purchase invoice'
    when 'expense' then 'Expense'
    when 'receive_money' then 'Receive money'
    when 'spend_money' then 'Pay money'
    when 'transfer' then 'Transfer funds'
    when 'purchase_order' then 'Purchase order'
    when 'purchase_quote' then 'Purchase quote'
    when 'purchase_request' then 'Purchase request'
    when 'purchase_join' then 'Join invoice'
    else p_type
  end
$$;

-- What each document may be turned into.
create or replace function public.fin__next_kinds(p_type text)
returns text[] language sql immutable set search_path = '' as $$
  select case p_type
    when 'purchase_request' then array['purchase_quote', 'purchase_order']
    when 'purchase_quote' then array['purchase_order', 'purchase_invoice']
    when 'purchase_order' then array['purchase_invoice']
    else array[]::text[]
  end
$$;

-- Records that p_doc was made from p_source and closes the source. Called after a
-- document is saved with a source_id; a no-op without one.
create or replace function public.fin_link_source(p_doc uuid, p_source uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_doc public.fin_documents%rowtype;
  v_src public.fin_documents%rowtype;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if p_source is null or p_doc is null then
    return p_doc;
  end if;
  select * into v_doc from public.fin_documents where id = p_doc;
  select * into v_src from public.fin_documents where id = p_source for update;
  if v_src.id is null then
    raise exception 'The document this was created from no longer exists.';
  end if;
  if v_doc.source_id is not distinct from p_source then
    return p_doc;
  end if;
  if v_doc.source_id is not null then
    raise exception '% % was already made from another document.', public.fin__doc_label(v_doc.doc_type), v_doc.doc_no;
  end if;
  if not v_doc.doc_type = any (public.fin__next_kinds(v_src.doc_type)) then
    raise exception 'A % cannot be made from a %.', lower(public.fin__doc_label(v_doc.doc_type)), lower(public.fin__doc_label(v_src.doc_type));
  end if;
  if v_src.status <> 'open' then
    raise exception '% % is already %.', public.fin__doc_label(v_src.doc_type), v_src.doc_no,
      case v_src.status when 'closed' then 'closed' else v_src.status end;
  end if;
  if v_src.contact_id is not null and v_doc.contact_id is distinct from v_src.contact_id then
    raise exception 'The vendor must be the same as on % %.', public.fin__doc_label(v_src.doc_type), v_src.doc_no;
  end if;
  update public.fin_documents set source_id = p_source, updated_at = now() where id = p_doc;
  update public.fin_documents set status = 'closed', updated_at = now() where id = p_source;
  perform public.fin__log('update', v_src.doc_type, p_source::text,
    'Close ' || public.fin__doc_label(v_src.doc_type) || ' ' || v_src.doc_no || ' into '
    || public.fin__doc_label(v_doc.doc_type) || ' ' || v_doc.doc_no, null);
  return p_doc;
end;
$$;

-- ---------------------------------------------------------------------------
-- Request, quote and order: saved, never booked.
create or replace function public.fin_save_purchase_doc(p jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id       uuid := public.fin__uuid(p, 'id');
  v_type     text := public.fin__text(p, 'doc_type');
  v_new      boolean := public.fin__uuid(p, 'id') is null;
  v_old      public.fin_documents%rowtype;
  v_date     date := coalesce(public.fin__date(p, 'date'), public.fin__today());
  v_due      date := public.fin__date(p, 'due_date');
  v_contact  uuid := public.fin__uuid(p, 'contact_id');
  v_incl     boolean := public.fin__bool(p, 'price_includes_tax', false);
  v_custom   text := nullif(btrim(coalesce(public.fin__text(p, 'doc_no'), '')), '');
  v_no       text;
  v_req      text := left(btrim(coalesce(public.fin__text(p, 'requester'), '')), 120);
  v_email    text := left(btrim(coalesce(public.fin__text(p, 'email'), '')), 200);
  v_urgency  text := coalesce(public.fin__text(p, 'urgency'), '');
  v_budget   integer := nullif(public.fin__num(p, 'budget_year'), 0)::integer;
  v_priced   boolean;
  v_cname    text;
  v_count    integer := 0;
  v_subtotal numeric := 0;
  v_tax      numeric := 0;
  v_items    numeric := 0;
  r          record;
  v_product  public.fin_products%rowtype;
  v_account  uuid;
  v_qty      numeric;
  v_price    numeric;
  v_tax_id   uuid;
  v_rate     numeric;
  v_gross    numeric;
  v_amount   numeric;
  v_ltax     numeric;
  v_tags     uuid[];
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_type not in ('purchase_request', 'purchase_quote', 'purchase_order') then
    raise exception 'Unknown purchase document type.';
  end if;
  v_priced := v_type <> 'purchase_request';

  if not v_new then
    select * into v_old from public.fin_documents where id = v_id for update;
    if not found or v_old.doc_type <> v_type then
      raise exception 'Document not found.';
    end if;
    if v_old.status <> 'open' then
      raise exception 'A % document cannot be edited.', case v_old.status when 'closed' then 'closed' else v_old.status end;
    end if;
  end if;

  if v_type = 'purchase_request' then
    if v_req = '' then
      raise exception 'Enter the procurement staff who asks for it.';
    end if;
    if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
      raise exception 'Enter a valid email for the procurement staff.';
    end if;
    if v_urgency not in ('low', 'medium', 'high') then
      raise exception 'Choose the urgency level.';
    end if;
    v_contact := null;
  else
    if v_contact is null then
      raise exception 'Choose a vendor for the %.', lower(public.fin__doc_label(v_type));
    end if;
    v_req := '';
    v_urgency := '';
    v_budget := null;
  end if;
  if v_contact is not null then
    select name into v_cname from public.fin_contacts where id = v_contact;
    if v_cname is null then
      raise exception 'Contact not found.';
    end if;
  end if;
  if v_due is not null and v_due < v_date then
    raise exception 'The % cannot be before the transaction date.', case v_type when 'purchase_quote' then 'expiry date' else 'due date' end;
  end if;

  if v_custom is not null then
    if length(v_custom) > 60 then
      raise exception 'The transaction number is too long (60 characters at most).';
    end if;
    if exists (select 1 from public.fin_documents where doc_type = v_type and doc_no = v_custom and id is distinct from v_id) then
      raise exception 'Transaction number % is already used.', v_custom;
    end if;
  end if;
  if v_new then
    v_no := coalesce(v_custom, public.fin__next_no(v_type));
    insert into public.fin_documents (doc_type, doc_no, date, created_by)
    values (v_type, v_no, v_date, (select auth.uid()))
    returning id into v_id;
  else
    v_no := coalesce(v_custom, v_old.doc_no);
  end if;

  delete from public.fin_document_lines where document_id = v_id;
  for r in
    select e.obj, e.ord
      from jsonb_array_elements(coalesce(p -> 'lines', '[]'::jsonb)) with ordinality as e (obj, ord)
     order by e.ord
  loop
    v_account := public.fin__uuid(r.obj, 'account_id');
    v_qty := public.fin__num(r.obj, 'qty');
    v_price := case when v_priced then round(public.fin__num(r.obj, 'unit_price'), 2) else 0 end;
    v_tax_id := case when v_priced then public.fin__uuid(r.obj, 'tax_id') end;
    v_product := null;
    if public.fin__uuid(r.obj, 'product_id') is not null then
      select * into v_product from public.fin_products where id = public.fin__uuid(r.obj, 'product_id');
      if v_product.id is null then
        raise exception 'Line %: product not found.', r.ord;
      end if;
    end if;
    if v_account is null and v_product.id is null and v_price = 0 and coalesce(public.fin__text(r.obj, 'description'), '') = '' then
      continue;
    end if;
    if v_product.id is null and v_account is null and v_type <> 'purchase_request' then
      raise exception 'Line %: choose a product or an account.', r.ord;
    end if;
    if v_qty = 0 then
      v_qty := 1;
    end if;
    if v_qty < 0 or v_price < 0 then
      raise exception 'Line %: quantity and price cannot be negative.', r.ord;
    end if;
    if v_product.kind = 'bundle' then
      raise exception 'Line %: a bundle cannot be purchased. List its components.', r.ord;
    end if;

    v_gross := round(v_qty * v_price, 2);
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
            v_qty, v_price, 0, v_tax_id, v_amount, v_ltax,
            left(coalesce(nullif(public.fin__text(r.obj, 'unit'), ''), v_product.unit, ''), 20), v_price);
    v_subtotal := v_subtotal + v_amount;
    v_tax := v_tax + v_ltax;
    v_items := v_items + v_qty;
  end loop;
  if v_count = 0 then
    raise exception 'Add at least one line.';
  end if;

  update public.fin_documents
     set date = v_date,
         due_date = v_due,
         contact_id = v_contact,
         status = 'open',
         price_includes_tax = v_priced and v_incl,
         subtotal = v_subtotal,
         tax_total = v_tax,
         total = v_subtotal + v_tax,
         amount_paid = 0,
         reference = left(coalesce(public.fin__text(p, 'reference'), ''), 100),
         memo = left(coalesce(public.fin__text(p, 'memo'), ''), 500),
         message = left(coalesce(public.fin__text(p, 'message'), ''), 1000),
         term_name = case when v_type = 'purchase_order' then left(coalesce(public.fin__text(p, 'term_name'), ''), 60) else '' end,
         contact_email = v_email,
         billing_address = case when v_priced then left(coalesce(public.fin__text(p, 'billing_address'), ''), 500) else '' end,
         requester = v_req,
         urgency = v_urgency,
         budget_year = v_budget,
         doc_no = v_no,
         updated_at = now()
   where id = v_id;

  if p ? 'tag_ids' then
    select coalesce(array_agg(distinct t.id), '{}') into v_tags
      from jsonb_array_elements_text(coalesce(p -> 'tag_ids', '[]'::jsonb)) x
      join public.fin_tags t on t.id = x.value::uuid;
    delete from public.fin_document_tags where document_id = v_id and tag_id <> all (v_tags);
    insert into public.fin_document_tags (document_id, tag_id) select v_id, unnest(v_tags) on conflict do nothing;
  end if;

  perform public.fin__log(case when v_new then 'create' else 'update' end, v_type, v_id::text,
    case when v_new then 'Create ' else 'Edit ' end || public.fin__doc_label(v_type) || ' ' || v_no,
    jsonb_build_object('total', v_subtotal + v_tax, 'contact', v_cname, 'items', v_items));

  if v_new then
    perform public.fin_link_source(v_id, public.fin__uuid(p, 'source_id'));
  end if;
  return v_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Join invoice: one bill over several open invoices of one vendor. Its total and
-- what is paid are the sums of its invoices', kept current by a trigger.
create or replace function public.fin__refresh_join(p_join uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_total numeric;
  v_paid  numeric;
begin
  if p_join is null then
    return;
  end if;
  select coalesce(sum(total), 0), coalesce(sum(amount_paid), 0) into v_total, v_paid
    from public.fin_documents where join_id = p_join and status <> 'void';
  update public.fin_documents
     set subtotal = v_total, total = v_total, amount_paid = v_paid,
         status = case when status = 'void' then 'void'
                       when v_total > 0 and v_paid >= v_total then 'paid'
                       when v_paid > 0 then 'partial' else 'open' end,
         updated_at = now()
   where id = p_join and doc_type = 'purchase_join';
end;
$$;

create or replace function public.fin__join_follow() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and old.join_id is distinct from new.join_id then
    perform public.fin__refresh_join(old.join_id);
  end if;
  perform public.fin__refresh_join(new.join_id);
  return null;
end;
$$;
drop trigger if exists fin_documents_join_follow on public.fin_documents;
create trigger fin_documents_join_follow
  after update of amount_paid, total, status, join_id on public.fin_documents
  for each row when (new.join_id is not null or old.join_id is not null)
  execute function public.fin__join_follow();

create or replace function public.fin_save_join_invoice(p jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id      uuid := public.fin__uuid(p, 'id');
  v_new     boolean := public.fin__uuid(p, 'id') is null;
  v_old     public.fin_documents%rowtype;
  v_date    date := coalesce(public.fin__date(p, 'date'), public.fin__today());
  v_due     date := public.fin__date(p, 'due_date');
  v_contact uuid := public.fin__uuid(p, 'contact_id');
  v_custom  text := nullif(btrim(coalesce(public.fin__text(p, 'doc_no'), '')), '');
  v_no      text;
  v_cname   text;
  v_ids     uuid[];
  v_bad     text;
  v_tags    uuid[];
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if not v_new then
    select * into v_old from public.fin_documents where id = v_id for update;
    if not found or v_old.doc_type <> 'purchase_join' then
      raise exception 'Join invoice not found.';
    end if;
    if v_old.status = 'void' then
      raise exception 'A void join invoice cannot be edited.';
    end if;
  end if;
  if v_contact is null then
    raise exception 'Choose the vendor whose invoices are joined.';
  end if;
  select name into v_cname from public.fin_contacts where id = v_contact;
  if v_cname is null then
    raise exception 'Contact not found.';
  end if;
  if v_due is null then
    raise exception 'Enter the due date of the join invoice.';
  end if;
  if v_due < v_date then
    raise exception 'The due date cannot be before the transaction date.';
  end if;

  select coalesce(array_agg(distinct x.value::uuid), '{}') into v_ids
    from jsonb_array_elements_text(coalesce(p -> 'invoice_ids', '[]'::jsonb)) x;
  if cardinality(v_ids) < 2 then
    raise exception 'Choose at least two purchase invoices to join.';
  end if;
  select string_agg(coalesce(d.doc_no, i::text), ', ') into v_bad
    from unnest(v_ids) i
    left join public.fin_documents d on d.id = i
   where d.id is null or d.doc_type <> 'purchase_invoice' or d.contact_id is distinct from v_contact
      or (d.join_id is not null and d.join_id is distinct from v_id)
      or (d.status not in ('open', 'partial') and d.join_id is distinct from v_id);
  if v_bad is not null then
    raise exception 'Only open purchase invoices of % that are not in another join invoice can be joined: %.', v_cname, v_bad;
  end if;

  if v_custom is not null then
    if length(v_custom) > 60 then
      raise exception 'The transaction number is too long (60 characters at most).';
    end if;
    if exists (select 1 from public.fin_documents where doc_type = 'purchase_join' and doc_no = v_custom and id is distinct from v_id) then
      raise exception 'Transaction number % is already used.', v_custom;
    end if;
  end if;
  if v_new then
    v_no := coalesce(v_custom, public.fin__next_no('purchase_join'));
    insert into public.fin_documents (doc_type, doc_no, date, created_by)
    values ('purchase_join', v_no, v_date, (select auth.uid()))
    returning id into v_id;
  else
    v_no := coalesce(v_custom, v_old.doc_no);
  end if;

  update public.fin_documents set join_id = null where join_id = v_id and id <> all (v_ids);
  update public.fin_documents set join_id = v_id where id = any (v_ids) and join_id is distinct from v_id;

  update public.fin_documents
     set date = v_date, due_date = v_due, contact_id = v_contact, doc_no = v_no,
         contact_email = left(coalesce(public.fin__text(p, 'email'), ''), 200),
         billing_address = left(coalesce(public.fin__text(p, 'billing_address'), ''), 500),
         term_name = left(coalesce(public.fin__text(p, 'term_name'), ''), 60),
         message = left(coalesce(public.fin__text(p, 'message'), ''), 1000),
         memo = left(coalesce(public.fin__text(p, 'memo'), ''), 500),
         updated_at = now()
   where id = v_id;
  perform public.fin__refresh_join(v_id);

  if p ? 'tag_ids' then
    select coalesce(array_agg(distinct t.id), '{}') into v_tags
      from jsonb_array_elements_text(coalesce(p -> 'tag_ids', '[]'::jsonb)) x
      join public.fin_tags t on t.id = x.value::uuid;
    delete from public.fin_document_tags where document_id = v_id and tag_id <> all (v_tags);
    insert into public.fin_document_tags (document_id, tag_id) select v_id, unnest(v_tags) on conflict do nothing;
  end if;

  perform public.fin__log(case when v_new then 'create' else 'update' end, 'purchase_join', v_id::text,
    case when v_new then 'Create ' else 'Edit ' end || 'Join invoice ' || v_no || ' · ' || v_cname,
    jsonb_build_object('invoices', cardinality(v_ids)));
  return v_id;
end;
$$;

-- Voiding: a join invoice lets its invoices go; a document made from another
-- opens that one again.
create or replace function public.fin__void_follow() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'void' and old.status <> 'void' then
    if new.doc_type = 'purchase_join' then
      update public.fin_documents set join_id = null where join_id = new.id;
      update public.fin_documents set total = 0, subtotal = 0, amount_paid = 0 where id = new.id;
    end if;
    if new.source_id is not null then
      update public.fin_documents set status = 'open', updated_at = now()
       where id = new.source_id and status = 'closed'
         and not exists (select 1 from public.fin_documents o
                          where o.source_id = new.source_id and o.id <> new.id and o.status <> 'void');
    end if;
    -- A voided invoice leaves its join invoice.
    if new.join_id is not null then
      update public.fin_documents set join_id = null where id = new.id;
    end if;
  end if;
  return null;
end;
$$;
drop trigger if exists fin_documents_void_follow on public.fin_documents;
create trigger fin_documents_void_follow
  after update of status on public.fin_documents
  for each row when (new.status = 'void' and old.status is distinct from 'void')
  execute function public.fin__void_follow();

revoke all on function public.fin__next_kinds(text), public.fin__refresh_join(uuid), public.fin__join_follow(),
  public.fin__void_follow() from public, anon, authenticated;
grant execute on function public.fin__next_kinds(text) to authenticated, service_role;
revoke all on function public.fin_link_source(uuid, uuid), public.fin_save_purchase_doc(jsonb),
  public.fin_save_join_invoice(jsonb) from public, anon;
grant execute on function public.fin_link_source(uuid, uuid), public.fin_save_purchase_doc(jsonb),
  public.fin_save_join_invoice(jsonb) to authenticated, service_role;
