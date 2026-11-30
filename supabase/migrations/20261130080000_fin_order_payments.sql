-- =============================================================================
-- Treelogy Finance · 21 · The order page's foot, as Jurnal's invoice
-- -----------------------------------------------------------------------------
-- Memo (channel and order code, as omnichannel wrote it), when it was last
-- booked, and the Payment tab: the deposit into the channel's pooling account on
-- the order date, or the recorded payout for a receivable channel.
-- =============================================================================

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
           -- As omnichannel wrote it: the platform's label for an online order, the source's
           -- name for a typed-in one, then the order code and any note.
           'memo', concat_ws(' · ', nullif(concat_ws(' ', case o.channel when 'shopify' then 'Shopify' when 'shopee' then 'Shopee'
                                                                         when 'tokopedia' then 'Tokopedia' when 'tiktok_shop' then 'TikTok Shop'
                                                                         else (select c.name from public.fin_channels c
                                                                                where c.channel = public.fin__channel_key(o.channel, o.payload)) end,
                                                       public.fin__order_code(o.channel, o.id, o.payload)), ''),
                             nullif(btrim(o.payload ->> 'note'), '')),
           'updated_at', (select op.updated_at from public.fin_order_postings op
                           where op.channel = o.channel and op.order_id = o.id),
           -- How the invoice was paid, as Jurnal's Payment tab shows it: on deposit into
           -- the channel's pooling account the day of the order, or by the recorded payout.
           'payments', coalesce((
             select jsonb_agg(x order by x ->> 'date')
               from (
                 select jsonb_build_object('kind', 'deposit', 'date', op.posted_date, 'number', null,
                          'entry_id', op.entry_id, 'deposit_to', ra.name, 'deposit_code', ra.code,
                          'status', 'paid', 'amount', op.gross) as x
                   from public.fin_order_postings op
                   join public.fin_channels c on c.channel = op.channel_key
                   join public.fin_accounts ra on ra.id = c.receivable_account_id and ra.category <> 'accounts_receivable'
                  where op.channel = o.channel and op.order_id = o.id and op.state = 'posted' and op.gross > 0
                 union all
                 select jsonb_build_object('kind', 'payout', 'date', st.date, 'number', st.settle_no, 'settlement_id', st.id,
                          'entry_id', st.journal_entry_id, 'deposit_to', ca.name, 'deposit_code', ca.code,
                          'status', 'paid', 'amount', op.gross)
                   from public.fin_order_postings op
                   join public.fin_settlements st on st.id = op.settlement_id and st.status = 'posted'
                   join public.fin_accounts ca on ca.id = st.cash_account_id
                   join public.fin_channels c on c.channel = op.channel_key
                   join public.fin_accounts ra on ra.id = c.receivable_account_id and ra.category = 'accounts_receivable'
                  where op.channel = o.channel and op.order_id = o.id and op.state = 'posted'
               ) p), '[]'::jsonb),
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
