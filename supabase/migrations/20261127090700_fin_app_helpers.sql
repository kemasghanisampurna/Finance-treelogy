-- =============================================================================
-- Treelogy Finance · 08 · Small read helpers for the app's list pages
-- =============================================================================

-- Summary cards above a document list (faktur penjualan, pembelian, biaya).
create function public.fin_document_stats(p_types text[]) returns jsonb
language sql stable set search_path = '' as $$
  with t as (select (now() at time zone 'Asia/Jakarta')::date as today)
  select jsonb_build_object(
    'open_count', count(*) filter (where d.status in ('open', 'partial')),
    'open_amount', coalesce(sum(d.balance_due) filter (where d.status in ('open', 'partial')), 0),
    'overdue_count', count(*) filter (where d.status in ('open', 'partial') and d.due_date < t.today),
    'overdue_amount', coalesce(sum(d.balance_due) filter (where d.status in ('open', 'partial') and d.due_date < t.today), 0),
    'month_count', count(*) filter (where d.status <> 'void' and d.date >= date_trunc('month', t.today)),
    'month_total', coalesce(sum(d.total) filter (where d.status <> 'void' and d.date >= date_trunc('month', t.today)), 0),
    'paid_30d', coalesce((
      select sum(pa.amount)
        from public.fin_payment_allocations pa
        join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted'
        join public.fin_documents pd on pd.id = pa.document_id
       where pd.doc_type = any (p_types) and pm.date >= (select today - 30 from t)), 0))
    from t
    left join public.fin_documents d on d.doc_type = any (p_types)
   group by t.today
$$;

-- What each contact owes us and what we owe them, today.
create function public.fin_contact_balances()
returns table (contact_id uuid, receivable numeric, payable numeric)
language sql stable set search_path = '' as $$
  select x.contact_id, sum(x.receivable), sum(x.payable)
    from (
      select i.contact_id, i.balance as receivable, 0::numeric as payable
        from public.fin__open_items('receivable', (now() at time zone 'Asia/Jakarta')::date) i
      union all
      select i.contact_id, 0, i.balance
        from public.fin__open_items('payable', (now() at time zone 'Asia/Jakarta')::date) i
    ) x
   where x.contact_id is not null
   group by x.contact_id
$$;
