-- =============================================================================
-- Treelogy Finance · 23 · Jurnal history, corrected
-- -----------------------------------------------------------------------------
-- * A Jurnal receipt for an order Finance books is read by the order's channel
--   in Finance, not by where Jurnal put the money: two consignment receipts and
--   two WhatsApp receipts went into a pooling account in Jurnal and are payouts,
--   and a payout clears the receivable Finance booked the order on (Jurnal's
--   invoices sometimes used 12.01.00 or 15.00.05). The November receipts are
--   undone here and brought again by fin_staging.import_jurnal with the
--   corrected reading (migration 22's import_txn).
-- * Aging counts what was paid other than by a payment, such as a purchase
--   order's down payment applied on the invoice.
-- =============================================================================

CREATE OR REPLACE FUNCTION public.fin__open_items(p_kind text, p_as_of date)
 RETURNS TABLE(contact_id uuid, contact_name text, source text, ref_id text, ref_no text, label text, date date, due_date date, total numeric, balance numeric, days_overdue integer)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select x.contact_id, coalesce(ct.name, '(No contact)'), x.source, x.ref_id, x.ref_no, x.label,
         x.date, x.due_date, x.total, x.balance, greatest(p_as_of - x.due_date, 0)
    from (
      select d.contact_id, 'document' as source, d.id::text as ref_id, d.doc_no as ref_no,
             public.fin__doc_label(d.doc_type) as label,
             d.date, coalesce(d.due_date, d.date) as due_date, d.total,
             d.total - coalesce((
               select sum(pa.amount)
                 from public.fin_payment_allocations pa
                 join public.fin_payments pm on pm.id = pa.payment_id
                where pa.document_id = d.id and pm.status = 'posted' and pm.date <= p_as_of), 0)
             -- Paid other than by a payment (a purchase order's down payment applied on the
             -- invoice, as Jurnal does): counted from the document's own date.
             - greatest(d.amount_paid - coalesce((
               select sum(pa.amount)
                 from public.fin_payment_allocations pa
                 join public.fin_payments pm on pm.id = pa.payment_id
                where pa.document_id = d.id and pm.status = 'posted'), 0), 0) as balance
        from public.fin_documents d
       where d.status <> 'void' and d.date <= p_as_of and d.cash_account_id is null
         and case when p_kind = 'receivable' then d.doc_type = 'sales_invoice'
                  else d.doc_type in ('purchase_invoice', 'expense') end
      union all
      select op.contact_id, 'channel', op.channel || ':' || op.order_id, op.order_id, c.name,
             op.posted_date, op.posted_date + c.term_days, op.gross, op.gross
        from public.fin_order_postings op
        join public.fin_channels c on c.channel = op.channel_key
        join public.fin_accounts ra on ra.id = c.receivable_account_id and ra.category = 'accounts_receivable'
        left join public.fin_settlements st on st.id = op.settlement_id and st.status = 'posted'
       where p_kind = 'receivable'
         and op.state = 'posted' and op.gross > 0 and op.posted_date <= p_as_of
         and (st.id is null or st.date > p_as_of)
    ) x
    left join public.fin_contacts ct on ct.id = x.contact_id
   where x.balance > 0
$function$;

do $$
declare
  r record;
begin
  for r in
    select * from fin_staging.jurnal_map
     where txn_type = 'Receive Payment'
       and (action = 'payout' or (action = 'skipped' and txn_date >= (select books_start_date from public.fin_settings)))
  loop
    if r.settlement_id is not null then
      update public.fin_order_postings set settlement_id = null where settlement_id = r.settlement_id;
      update public.fin_settlements set journal_entry_id = null where id = r.settlement_id;
      delete from public.fin_journal_entries where id = r.entry_id;
      delete from public.fin_settlements where id = r.settlement_id;
    end if;
    delete from fin_staging.jurnal_map where txn_type = r.txn_type and txn_no = r.txn_no;
  end loop;
end;
$$;

-- Receive payments carry on Jurnal's own series. Jurnal's last was #20051 (November's
-- receipts are booked with their orders, not imported); its one stray #99887 of
-- September is not where the series continues.
update public.fin_sequences set next_no = 20052
 where key = 'payment_in' and next_no = 99888;
