-- =============================================================================
-- Treelogy Finance · 20 · Channel orders read as the invoices Jurnal held
-- -----------------------------------------------------------------------------
-- * Reference no. is the order code the business writes and omnichannel sent to
--   Jurnal as reference_no: SP-, TP-, TT-, WA-/WX-/SHF- (by Shopify gateway), or
--   the typed-in code of a manual sale (omnichannel src/mekari/prefix.js).
-- * An order on a channel whose receivable is a real receivable (consignment,
--   wholesale, La Brisa, WhatsApp, walk-in) stays unpaid until its payout is
--   recorded, as Jurnal left those invoices open; marketplace and website orders
--   are paid on deposit into their pooling account.
-- * The order page carries what Jurnal's invoice page shows: e-mail, billing and
--   shipping address, term, reference, tag, product names and units.
-- =============================================================================

create or replace function public.fin__order_code(p_channel text, p_id text, p_payload jsonb)
returns text language sql immutable set search_path = '' as $$
  select case p_channel
           when 'manual' then p_id
           when 'shopify' then
             case when exists (select 1 from jsonb_array_elements_text(coalesce(p_payload -> 'gateways', '[]'::jsonb)) g where g ~* 'xendit') then 'WA'
                  when exists (select 1 from jsonb_array_elements_text(coalesce(p_payload -> 'gateways', '[]'::jsonb)) g where g ~* 'shopify[[:space:]_-]*payments') then 'WX'
                  else 'SHF' end || '-' || regexp_replace(p_id, '^#', '')
           when 'shopee' then 'SP-' || p_id
           when 'tokopedia' then 'TP-' || p_id
           when 'tiktok_shop' then 'TT-' || p_id
           else 'SHF-' || regexp_replace(p_id, '^#', '')
         end
$$;

-- Still owed: a posted order on a receivable channel with no posted payout.
create or replace function public.fin__order_open(op public.fin_order_postings)
returns boolean language sql stable set search_path = '' as $$
  select op.state = 'posted' and op.gross > 0
     and exists (select 1 from public.fin_channels c
                   join public.fin_accounts ra on ra.id = c.receivable_account_id and ra.category = 'accounts_receivable'
                  where c.channel = op.channel_key)
     and not exists (select 1 from public.fin_settlements st where st.id = op.settlement_id and st.status = 'posted')
$$;

create or replace function public.fin_channel_order(p_channel text, p_order_id text)
returns jsonb language plpgsql stable security definer set search_path = '' as $function$
declare
  v_result jsonb;
begin
  if not (public.fin__is_system() or public.fin_is_member()) then
    raise exception 'Access denied.' using errcode = '42501';
  end if;
  select jsonb_build_object(
           'channel', o.channel, 'id', o.id, 'created_at', o.created_at, 'stage', o.stage, 'status', o.status,
           'total', o.total, 'buyer', coalesce(nullif(o.payload ->> 'customer', ''), o.buyer),
           'channel_key', public.fin__channel_key(o.channel, o.payload),
           'code', public.fin__order_code(o.channel, o.id, o.payload),
           'tag', (select coalesce(t.name, c.name) from public.fin_channels c left join public.fin_tags t on t.id = c.tag_id
                    where c.channel = public.fin__channel_key(o.channel, o.payload)),
           'email', nullif(o.payload ->> 'buyerEmail', ''),
           'phone', nullif(o.payload ->> 'buyerPhone', ''),
           'bill_to', nullif(coalesce(nullif(o.payload ->> 'billTo', ''), o.payload ->> 'shipTo'), ''),
           'ship_to', nullif(o.payload ->> 'shipTo', ''),
           'note', nullif(o.payload ->> 'note', ''),
           'open', coalesce((select public.fin__order_open(op) from public.fin_order_postings op
                              where op.channel = o.channel and op.order_id = o.id), false),
           'shipping', coalesce(nullif(o.payload -> 'finance' ->> 'shipping', '')::numeric, 0),
           'tracking', o.tracking, 'carrier', o.carrier,
           'posting', (select to_jsonb(op) from public.fin_order_postings op
                        where op.channel = o.channel and op.order_id = o.id),
           'lines', coalesce((
             select jsonb_agg(jsonb_build_object(
                      'line_no', l.line_no, 'sku', l.sku, 'raw_sku', l.raw_sku, 'name', l.name,
                      'product_name', pr.name, 'unit', pr.unit, 'qty', l.qty,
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
$function$;

CREATE OR REPLACE FUNCTION public.fin_sales_invoices(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_status  text := coalesce(nullif(public.fin__text(p, 'status'), ''), '');
  v_q       text := nullif(lower(btrim(public.fin__text(p, 'q'))), '');
  v_tag     uuid := public.fin__uuid(p, 'tag_id');
  v_channel text := nullif(public.fin__text(p, 'channel'), '');
  v_limit   integer := least(greatest(coalesce(nullif(public.fin__text(p, 'limit'), '')::integer, 50), 1), 500);
  v_offset  integer := greatest(coalesce(nullif(public.fin__text(p, 'offset'), '')::integer, 0), 0);
  v_today   date := (now() at time zone 'Asia/Makassar')::date;
  v_result  jsonb;
begin
  if not (public.fin__is_system() or public.fin_is_member()) then
    raise exception 'Access denied.' using errcode = '42501';
  end if;

  with docs as (
    select 'invoice'::text as kind, d.id::text as id, d.doc_no as number,
           nullif(coalesce(nullif(d.reference, ''), d.memo), '') as ref,
           d.date, d.due_date, c.name as customer, d.status, d.balance_due, d.total, d.created_at,
           coalesce((select array_agg(t.name order by lower(t.name))
                       from public.fin_document_tags dt join public.fin_tags t on t.id = dt.tag_id
                      where dt.document_id = d.id), '{}') as tags,
           null::text as channel
      from public.fin_documents d
      left join public.fin_contacts c on c.id = d.contact_id
     where d.doc_type = 'sales_invoice'
       and v_channel is null
       and (v_tag is null or exists (select 1 from public.fin_document_tags dt where dt.document_id = d.id and dt.tag_id = v_tag))
       and (v_q is null or lower(d.doc_no) like '%' || v_q || '%' or lower(d.reference) like '%' || v_q || '%'
            or lower(d.memo) like '%' || v_q || '%' or lower(coalesce(c.name, '')) like '%' || v_q || '%')
  ),
  orders as (
    select 'order'::text as kind, op.channel || ':' || op.order_id as id, op.order_id as number,
           public.fin__order_code(op.channel, op.order_id, o.payload) as ref,
           op.order_date as date, op.order_date + ch.term_days as due_date,
           coalesce(nullif(o.payload ->> 'customer', ''), nullif(o.buyer, ''), ch.name) as customer,
           case when op.state = 'reversed' then 'void' when public.fin__order_open(op) then 'open' else 'paid' end as status,
           case when op.state = 'posted' and public.fin__order_open(op) then op.gross else 0 end as balance_due,
           op.gross as total, o.created_at,
           array[coalesce(tg.name, ch.name)] as tags, op.channel_key as channel
      from public.fin_order_postings op
      join public.fin_channels ch on ch.channel = op.channel_key
      left join public.fin_tags tg on tg.id = ch.tag_id
      left join public.orders o on o.channel = op.channel and o.id = op.order_id
     where (v_tag is null or ch.tag_id = v_tag)
       and (v_channel is null or op.channel_key = v_channel)
       and (v_q is null or lower(op.order_id) like '%' || v_q || '%' or lower(ch.name) like '%' || v_q || '%'
            or lower(public.fin__order_code(op.channel, op.order_id, o.payload)) like '%' || v_q || '%'
            or lower(coalesce(nullif(o.payload ->> 'customer', ''), o.buyer, '')) like '%' || v_q || '%')
  ),
  combined as (select * from docs union all select * from orders),
  open_orders as (
    select op.gross, op.order_date + ch.term_days as due_date
      from public.fin_order_postings op
      join public.fin_channels ch on ch.channel = op.channel_key
     where op.state = 'posted' and op.gross > 0 and public.fin__order_open(op)
  ),
  filtered as (
    select * from combined e
     where case v_status
             when '' then true
             when 'unpaid' then e.status in ('open', 'partial')
             when 'overdue' then e.status in ('open', 'partial') and e.due_date < v_today
             else e.status = v_status
           end
  ),
  -- The three cards Jurnal shows, over everything regardless of the filters.
  stats as (
    select
      (select count(*) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial'))
      + (select count(*) from open_orders) as unpaid_count,
      (select coalesce(sum(d.balance_due), 0) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial'))
      + (select coalesce(sum(gross), 0) from open_orders) as unpaid_amount,
      (select count(*) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial') and d.due_date < v_today)
      + (select count(*) from open_orders where due_date < v_today) as overdue_count,
      (select coalesce(sum(d.balance_due), 0) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial') and d.due_date < v_today)
      + (select coalesce(sum(gross), 0) from open_orders where due_date < v_today) as overdue_amount,
      (select count(*) from public.fin_payment_allocations pa
         join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted' and pm.date >= v_today - 30
         join public.fin_documents d on d.id = pa.document_id and d.doc_type = 'sales_invoice')
      + (select count(*) from public.fin_order_postings op where op.state = 'posted' and op.order_date >= v_today - 30
           and not public.fin__order_open(op)) as received_count,
      (select coalesce(sum(pa.amount), 0) from public.fin_payment_allocations pa
         join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted' and pm.date >= v_today - 30
         join public.fin_documents d on d.id = pa.document_id and d.doc_type = 'sales_invoice')
      + (select coalesce(sum(op.gross), 0) from public.fin_order_postings op where op.state = 'posted' and op.order_date >= v_today - 30
           and not public.fin__order_open(op)) as received_amount
  )
  select jsonb_build_object(
           'total', (select count(*) from filtered),
           'stats', (select to_jsonb(s) from stats s),
           'rows', coalesce((
             select jsonb_agg(jsonb_build_object(
                      'kind', x.kind, 'id', x.id, 'number', x.number, 'ref', x.ref, 'date', x.date,
                      'due_date', x.due_date, 'customer', x.customer, 'status', x.status,
                      'balance_due', x.balance_due, 'total', x.total, 'tags', to_jsonb(x.tags), 'channel', x.channel)
                      order by x.date desc, x.created_at desc, x.number desc)
               from (select * from filtered order by date desc, created_at desc, number desc
                      limit v_limit offset v_offset) x), '[]'::jsonb))
    into v_result;
  return v_result;
end;
$function$;
revoke all on function public.fin__order_code(text, text, jsonb), public.fin__order_open(public.fin_order_postings) from public, anon, authenticated;
grant execute on function public.fin__order_code(text, text, jsonb), public.fin__order_open(public.fin_order_postings) to service_role;
