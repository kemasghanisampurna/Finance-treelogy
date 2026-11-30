-- =============================================================================
-- Treelogy Finance · 15 · One sales list, as in Mekari Jurnal
-- -----------------------------------------------------------------------------
-- In Jurnal every channel order was a "Sales Invoice" (Shopify WA-14429, the
-- buyer as customer, due 14 days later, Paid, tagged with its channel), next to
-- the invoices typed in for B2B customers. Finance books each order the moment
-- it is paid, against the channel's receivable, so an order is already settled
-- by the buyer: here it is listed as a paid invoice, a reversed one as void.
--
-- Members cannot read public.orders (the payload holds buyer addresses and phone
-- numbers), so this function is SECURITY DEFINER and gives out the buyer's name
-- only, like fin_channel_orders.
--
-- p: {status?: unpaid|overdue|paid|void, q?, tag_id?, channel?, limit?, offset?}
-- Additive: one new function.
-- =============================================================================
create function public.fin_sales_invoices(p jsonb) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_status  text := coalesce(nullif(public.fin__text(p, 'status'), ''), '');
  v_q       text := nullif(lower(btrim(public.fin__text(p, 'q'))), '');
  v_tag     uuid := public.fin__uuid(p, 'tag_id');
  v_channel text := nullif(public.fin__text(p, 'channel'), '');
  v_limit   integer := least(greatest(coalesce(nullif(public.fin__text(p, 'limit'), '')::integer, 50), 1), 500);
  v_offset  integer := greatest(coalesce(nullif(public.fin__text(p, 'offset'), '')::integer, 0), 0);
  v_today   date := (now() at time zone 'Asia/Jakarta')::date;
  v_result  jsonb;
begin
  if not (public.fin__is_system() or public.fin_is_member()) then
    raise exception 'Akses ditolak.' using errcode = '42501';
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
           ch.name as ref, op.order_date as date, op.order_date + ch.term_days as due_date,
           coalesce(nullif(o.payload ->> 'customer', ''), nullif(o.buyer, ''), ch.name) as customer,
           case when op.state = 'reversed' then 'void' else 'paid' end as status,
           0::numeric as balance_due, op.gross as total, o.created_at,
           array[ch.name] as tags, op.channel_key as channel
      from public.fin_order_postings op
      join public.fin_channels ch on ch.channel = op.channel_key
      left join public.orders o on o.channel = op.channel and o.id = op.order_id
     where v_tag is null
       and (v_channel is null or op.channel_key = v_channel)
       and (v_q is null or lower(op.order_id) like '%' || v_q || '%' or lower(ch.name) like '%' || v_q || '%'
            or lower(coalesce(nullif(o.payload ->> 'customer', ''), o.buyer, '')) like '%' || v_q || '%')
  ),
  combined as (select * from docs union all select * from orders),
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
      (select count(*) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial')) as unpaid_count,
      (select coalesce(sum(d.balance_due), 0) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial')) as unpaid_amount,
      (select count(*) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial') and d.due_date < v_today) as overdue_count,
      (select coalesce(sum(d.balance_due), 0) from public.fin_documents d where d.doc_type = 'sales_invoice' and d.status in ('open', 'partial') and d.due_date < v_today) as overdue_amount,
      (select count(*) from public.fin_payment_allocations pa
         join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted' and pm.date >= v_today - 30
         join public.fin_documents d on d.id = pa.document_id and d.doc_type = 'sales_invoice')
      + (select count(*) from public.fin_order_postings op where op.state = 'posted' and op.order_date >= v_today - 30) as received_count,
      (select coalesce(sum(pa.amount), 0) from public.fin_payment_allocations pa
         join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted' and pm.date >= v_today - 30
         join public.fin_documents d on d.id = pa.document_id and d.doc_type = 'sales_invoice')
      + (select coalesce(sum(op.gross), 0) from public.fin_order_postings op where op.state = 'posted' and op.order_date >= v_today - 30) as received_amount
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
$$;

revoke all on function public.fin_sales_invoices(jsonb) from public, anon;
grant execute on function public.fin_sales_invoices(jsonb) to authenticated, service_role;
