-- =============================================================================
-- Treelogy Finance · 05 · Reports
-- -----------------------------------------------------------------------------
-- Ledger reports run with the caller's own rights (the member-read policies
-- apply). Only the reports that need public.orders are SECURITY DEFINER, and
-- those check membership themselves.
-- =============================================================================

-- Balances per account. Amounts are debit-positive; the caller flips the sign
-- for credit-normal accounts.
--   opening = balance before p_from (0 when p_from is null)
--   debit / credit = movement from p_from to p_to
--   closing = opening + debit − credit
-- This one function feeds the trial balance, the balance sheet (closing at a
-- date) and the income statement (movement in a range).
create function public.fin_account_balances(p_from date, p_to date)
returns table (
  account_id uuid, code text, name text, category text, category_name text, class text,
  normal_balance text, cash_flow text, sort integer, is_active boolean, is_system boolean,
  opening numeric, debit numeric, credit numeric, closing numeric
)
language sql stable set search_path = '' as $$
  select a.id, a.code, a.name, a.category, c.name, c.class, c.normal_balance, c.cash_flow, c.sort,
         a.is_active, a.is_system,
         coalesce(m.opening, 0), coalesce(m.debit, 0), coalesce(m.credit, 0),
         coalesce(m.opening, 0) + coalesce(m.debit, 0) - coalesce(m.credit, 0)
    from public.fin_accounts a
    join public.fin_account_categories c on c.key = a.category
    left join (
      select l.account_id,
             sum(l.debit - l.credit) filter (where p_from is not null and l.date < p_from) as opening,
             sum(l.debit) filter (where p_from is null or l.date >= p_from) as debit,
             sum(l.credit) filter (where p_from is null or l.date >= p_from) as credit
        from public.fin_journal_lines l
       where not l.is_void and (p_to is null or l.date <= p_to)
       group by l.account_id
    ) m on m.account_id = a.id
   order by c.sort, a.code
$$;

-- Income statement per month, for trend charts.
create function public.fin_monthly_pl(p_from date, p_to date)
returns table (
  month date, revenue numeric, cogs numeric, expense numeric,
  other_income numeric, other_expense numeric, net numeric
)
language sql stable set search_path = '' as $$
  with months as (
    select generate_series(date_trunc('month', p_from)::date, date_trunc('month', p_to)::date, interval '1 month')::date as month
  ),
  sums as (
    select date_trunc('month', l.date)::date as month,
           sum(l.credit - l.debit) filter (where a.category = 'revenue') as revenue,
           sum(l.debit - l.credit) filter (where a.category = 'cogs') as cogs,
           sum(l.debit - l.credit) filter (where a.category = 'expense') as expense,
           sum(l.credit - l.debit) filter (where a.category = 'other_income') as other_income,
           sum(l.debit - l.credit) filter (where a.category = 'other_expense') as other_expense
      from public.fin_journal_lines l
      join public.fin_accounts a on a.id = l.account_id
     where not l.is_void and l.date between p_from and p_to
       and a.category in ('revenue', 'cogs', 'expense', 'other_income', 'other_expense')
     group by 1
  )
  select m.month,
         coalesce(s.revenue, 0), coalesce(s.cogs, 0), coalesce(s.expense, 0),
         coalesce(s.other_income, 0), coalesce(s.other_expense, 0),
         coalesce(s.revenue, 0) - coalesce(s.cogs, 0) - coalesce(s.expense, 0)
           + coalesce(s.other_income, 0) - coalesce(s.other_expense, 0)
    from months m
    left join sums s on s.month = m.month
   order by m.month
$$;

-- Buku besar for one account, with a running balance, paginated.
create function public.fin_general_ledger(
  p_account_id uuid, p_from date, p_to date, p_limit integer default 100, p_offset integer default 0
) returns jsonb
language sql stable set search_path = '' as $$
  with acct as (
    select a.id, a.code, a.name, a.category, c.name as category_name, c.normal_balance, c.class
      from public.fin_accounts a
      join public.fin_account_categories c on c.key = a.category
     where a.id = p_account_id
  ),
  opening as (
    select coalesce(sum(l.debit - l.credit), 0) as amount
      from public.fin_journal_lines l
     where l.account_id = p_account_id and not l.is_void and p_from is not null and l.date < p_from
  ),
  rows as (
    select l.id, l.date, l.entry_id, e.entry_no, e.memo, e.source, e.source_id, l.description,
           l.debit, l.credit, l.channel, l.reconciliation_id, ct.name as contact_name,
           (select amount from opening)
             + sum(l.debit - l.credit) over (order by l.date, e.entry_no, l.line_no, l.id) as balance,
           row_number() over (order by l.date, e.entry_no, l.line_no, l.id) as rn
      from public.fin_journal_lines l
      join public.fin_journal_entries e on e.id = l.entry_id
      left join public.fin_contacts ct on ct.id = l.contact_id
     where l.account_id = p_account_id and not l.is_void
       and (p_from is null or l.date >= p_from)
       and (p_to is null or l.date <= p_to)
  )
  select jsonb_build_object(
    'account', (select to_jsonb(acct) from acct),
    'opening', (select amount from opening),
    'debit', coalesce((select sum(debit) from rows), 0),
    'credit', coalesce((select sum(credit) from rows), 0),
    'closing', (select amount from opening) + coalesce((select sum(debit - credit) from rows), 0),
    'count', (select count(*) from rows),
    'rows', coalesce((
      select jsonb_agg(to_jsonb(r) - 'rn' order by r.rn)
        from rows r
       where r.rn > greatest(coalesce(p_offset, 0), 0)
         and r.rn <= greatest(coalesce(p_offset, 0), 0) + least(greatest(coalesce(p_limit, 100), 1), 1000)
    ), '[]'::jsonb))
$$;

-- Journal entries with their lines, newest first.
-- p: {from, to, source?, search?, status?, limit?, offset?}
create function public.fin_journal_list(p jsonb) returns jsonb
language sql stable set search_path = '' as $$
  with f as (
    select e.*
      from public.fin_journal_entries e
     where (public.fin__date(p, 'from') is null or e.date >= public.fin__date(p, 'from'))
       and (public.fin__date(p, 'to') is null or e.date <= public.fin__date(p, 'to'))
       and (public.fin__text(p, 'source') = '' or e.source = public.fin__text(p, 'source'))
       and (public.fin__text(p, 'status') = '' or e.status = public.fin__text(p, 'status'))
       and (public.fin__text(p, 'search') = ''
            or e.entry_no ilike '%' || public.fin__text(p, 'search') || '%'
            or e.memo ilike '%' || public.fin__text(p, 'search') || '%')
  ),
  page as (
    select * from f
     order by date desc, entry_no desc
     limit least(greatest(coalesce(nullif(public.fin__text(p, 'limit'), '')::integer, 50), 1), 500)
    offset greatest(coalesce(nullif(public.fin__text(p, 'offset'), '')::integer, 0), 0)
  )
  select jsonb_build_object(
    'total', (select count(*) from f),
    'sum', (select coalesce(sum(total), 0) from f where status = 'posted'),
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', e.id, 'entry_no', e.entry_no, 'date', e.date, 'memo', e.memo, 'source', e.source,
               'source_id', e.source_id, 'source_ref', e.source_ref, 'status', e.status, 'total', e.total,
               'lines', (
                 select jsonb_agg(jsonb_build_object(
                          'account_id', l.account_id, 'code', a.code, 'name', a.name,
                          'debit', l.debit, 'credit', l.credit, 'description', l.description,
                          'contact_name', ct.name) order by l.line_no)
                   from public.fin_journal_lines l
                   join public.fin_accounts a on a.id = l.account_id
                   left join public.fin_contacts ct on ct.id = l.contact_id
                  where l.entry_id = e.id)
             ) order by e.date desc, e.entry_no desc)
        from page e), '[]'::jsonb))
$$;

-- One entry with lines and where it came from.
create function public.fin_journal_entry(p_id uuid) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'id', e.id, 'entry_no', e.entry_no, 'date', e.date, 'memo', e.memo, 'source', e.source,
    'source_id', e.source_id, 'source_ref', e.source_ref, 'status', e.status, 'total', e.total,
    'created_at', e.created_at, 'void_reason', e.void_reason, 'voided_at', e.voided_at,
    'created_by_name', (select coalesce(nullif(m.full_name, ''), m.email) from public.fin_members m where m.user_id = e.created_by),
    'document', (select jsonb_build_object('id', d.id, 'doc_type', d.doc_type, 'doc_no', d.doc_no)
                   from public.fin_documents d where d.journal_entry_id = e.id limit 1),
    'lines', (
      select jsonb_agg(jsonb_build_object(
               'line_no', l.line_no, 'account_id', l.account_id, 'code', a.code, 'name', a.name,
               'debit', l.debit, 'credit', l.credit, 'description', l.description,
               'contact_id', l.contact_id, 'contact_name', ct.name, 'channel', l.channel) order by l.line_no)
        from public.fin_journal_lines l
        join public.fin_accounts a on a.id = l.account_id
        left join public.fin_contacts ct on ct.id = l.contact_id
       where l.entry_id = e.id))
    from public.fin_journal_entries e
   where e.id = p_id
$$;

-- Laporan arus kas, direct method: every entry that moves a cash/bank account
-- is explained by its other lines, grouped by the activity their account
-- category belongs to. Transfers between cash accounts cancel out.
create function public.fin_cash_flow(p_from date, p_to date)
returns table (
  section text, category text, category_name text, account_id uuid, code text, name text, amount numeric
)
language sql stable set search_path = '' as $$
  with cash_entries as (
    select distinct l.entry_id
      from public.fin_journal_lines l
      join public.fin_accounts a on a.id = l.account_id and a.category = 'cash_bank'
     where not l.is_void and l.date between p_from and p_to
  )
  select c.cash_flow, a.category, c.name, a.id, a.code, a.name, sum(l.credit - l.debit)
    from public.fin_journal_lines l
    join cash_entries ce on ce.entry_id = l.entry_id
    join public.fin_accounts a on a.id = l.account_id
    join public.fin_account_categories c on c.key = a.category
   where not l.is_void and a.category <> 'cash_bank'
   group by c.cash_flow, a.category, c.name, c.sort, a.id, a.code, a.name
  having sum(l.credit - l.debit) <> 0
   order by case c.cash_flow when 'operating' then 1 when 'investing' then 2 else 3 end, c.sort, a.code
$$;

-- ---------------------------------------------------------------------------
-- Receivables / payables aging
-- ---------------------------------------------------------------------------
-- Open items as they stood on p_as_of: invoices and bills net of the payments
-- made by then, plus channel sales not yet paid out by then.
create function public.fin__open_items(p_kind text, p_as_of date)
returns table (
  contact_id uuid, contact_name text, source text, ref_id text, ref_no text, label text,
  date date, due_date date, total numeric, balance numeric, days_overdue integer
)
language sql stable set search_path = '' as $$
  select x.contact_id, coalesce(ct.name, '(Tanpa kontak)'), x.source, x.ref_id, x.ref_no, x.label,
         x.date, x.due_date, x.total, x.balance, greatest(p_as_of - x.due_date, 0)
    from (
      select d.contact_id, 'document' as source, d.id::text as ref_id, d.doc_no as ref_no,
             public.fin__doc_label(d.doc_type) as label,
             d.date, coalesce(d.due_date, d.date) as due_date, d.total,
             d.total - coalesce((
               select sum(pa.amount)
                 from public.fin_payment_allocations pa
                 join public.fin_payments pm on pm.id = pa.payment_id
                where pa.document_id = d.id and pm.status = 'posted' and pm.date <= p_as_of), 0) as balance
        from public.fin_documents d
       where d.status <> 'void' and d.date <= p_as_of and d.cash_account_id is null
         and case when p_kind = 'receivable' then d.doc_type = 'sales_invoice'
                  else d.doc_type in ('purchase_invoice', 'expense') end
      union all
      select op.contact_id, 'channel', op.channel || ':' || op.order_id, op.order_id, c.name,
             op.posted_date, op.posted_date + c.term_days, op.gross, op.gross
        from public.fin_order_postings op
        join public.fin_channels c on c.channel = op.channel_key
        left join public.fin_settlements st on st.id = op.settlement_id and st.status = 'posted'
       where p_kind = 'receivable'
         and op.state = 'posted' and op.gross > 0 and op.posted_date <= p_as_of
         and (st.id is null or st.date > p_as_of)
    ) x
    left join public.fin_contacts ct on ct.id = x.contact_id
   where x.balance > 0
$$;

create function public.fin_aging_summary(p_kind text, p_as_of date)
returns table (
  contact_id uuid, contact_name text, items bigint, not_due numeric, d1_30 numeric, d31_60 numeric,
  d61_90 numeric, d90_plus numeric, total numeric
)
language sql stable set search_path = '' as $$
  select i.contact_id, i.contact_name, count(*),
         coalesce(sum(i.balance) filter (where i.days_overdue = 0), 0),
         coalesce(sum(i.balance) filter (where i.days_overdue between 1 and 30), 0),
         coalesce(sum(i.balance) filter (where i.days_overdue between 31 and 60), 0),
         coalesce(sum(i.balance) filter (where i.days_overdue between 61 and 90), 0),
         coalesce(sum(i.balance) filter (where i.days_overdue > 90), 0),
         sum(i.balance)
    from public.fin__open_items(p_kind, p_as_of) i
   group by i.contact_id, i.contact_name
   order by sum(i.balance) desc
$$;

create function public.fin_aging_detail(p_kind text, p_as_of date, p_contact_id uuid, p_limit integer default 500)
returns table (
  source text, ref_id text, ref_no text, label text, date date, due_date date,
  total numeric, balance numeric, days_overdue integer
)
language sql stable set search_path = '' as $$
  select i.source, i.ref_id, i.ref_no, i.label, i.date, i.due_date, i.total, i.balance, i.days_overdue
    from public.fin__open_items(p_kind, p_as_of) i
   where i.contact_id is not distinct from p_contact_id
   order by i.due_date, i.ref_no
   limit least(greatest(coalesce(p_limit, 500), 1), 5000)
$$;

-- ---------------------------------------------------------------------------
-- Sales analysis
-- ---------------------------------------------------------------------------
create function public.fin_sales_by_channel(p_from date, p_to date)
returns table (
  channel text, name text, sort integer, orders bigint, gross numeric, shipping numeric, tax numeric,
  cogs numeric, fees numeric, settled numeric, open_receivable numeric
)
language sql stable set search_path = '' as $$
  select c.channel, c.name, c.sort,
         coalesce(s.orders, 0), coalesce(s.gross, 0), coalesce(s.shipping, 0), coalesce(s.tax, 0),
         coalesce(s.cogs, 0), coalesce(f.fees, 0), coalesce(f.settled, 0), coalesce(s.open_gross, 0)
    from public.fin_channels c
    left join (
      select op.channel_key, count(*) as orders, sum(op.gross) as gross, sum(op.shipping) as shipping,
             sum(op.tax) as tax, sum(op.cogs) as cogs,
             sum(op.gross) filter (where op.settlement_id is null) as open_gross
        from public.fin_order_postings op
       where op.state = 'posted' and op.posted_date between p_from and p_to
       group by op.channel_key
    ) s on s.channel_key = c.channel
    left join (
      select st.channel, sum(st.fee_total) as fees, sum(st.gross_amount) as settled
        from public.fin_settlements st
       where st.status = 'posted' and st.date between p_from and p_to
       group by st.channel
    ) f on f.channel = c.channel
   order by c.sort
$$;

create function public.fin_sales_by_product(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_result jsonb;
begin
  if not (public.fin__is_system() or public.fin_is_member()) then
    raise exception 'Akses ditolak.' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.revenue desc, x.qty desc), '[]'::jsonb) into v_result
    from (
      select s.sku, max(s.name) as name, max(s.kind) as kind,
             sum(s.qty) as qty, sum(s.revenue) as revenue, sum(s.cost) as cost,
             sum(s.revenue) - sum(s.cost) as margin
        from (
          select coalesce(l.sku, l.raw_sku, '(tanpa SKU)') as sku,
                 coalesce(pr.name, l.name) as name, coalesce(pr.kind, '') as kind,
                 l.qty::numeric as qty,
                 case when c.earns_revenue then (l.unit_price - l.unit_discount) * l.qty else 0 end as revenue,
                 coalesce(public.fin__unit_cost(pr.id), 0) * l.qty as cost
            from public.fin_order_postings op
            join public.fin_channels c on c.channel = op.channel_key
            join public.order_lines l on l.channel = op.channel and l.order_id = op.order_id
            left join public.fin_products pr on pr.sku = l.sku
           where op.state = 'posted' and op.posted_date between p_from and p_to
          union all
          select coalesce(pr.sku, '(non-produk)'), coalesce(pr.name, dl.description), coalesce(pr.kind, ''),
                 dl.qty, dl.amount, coalesce(public.fin__unit_cost(pr.id), 0) * dl.qty
            from public.fin_document_lines dl
            join public.fin_documents d on d.id = dl.document_id
            left join public.fin_products pr on pr.id = dl.product_id
           where d.doc_type = 'sales_invoice' and d.status <> 'void' and d.date between p_from and p_to
        ) s
       group by s.sku
    ) x;
  return v_result;
end;
$$;

-- ---------------------------------------------------------------------------
-- Tax (PPN) summary
-- ---------------------------------------------------------------------------
create function public.fin_tax_summary(p_from date, p_to date)
returns table (tax_id uuid, name text, rate numeric, sales_base numeric, sales_tax numeric, purchase_base numeric, purchase_tax numeric)
language sql stable set search_path = '' as $$
  select t.id, t.name, t.rate,
         coalesce(d.sales_base, 0) + coalesce(ch.base, 0),
         coalesce(d.sales_tax, 0) + coalesce(ch.tax, 0),
         coalesce(d.purchase_base, 0), coalesce(d.purchase_tax, 0)
    from public.fin_taxes t
    left join (
      select dl.tax_id,
             sum(dl.amount) filter (where doc.doc_type in ('sales_invoice', 'receive_money')) as sales_base,
             sum(dl.tax_amount) filter (where doc.doc_type in ('sales_invoice', 'receive_money')) as sales_tax,
             sum(dl.amount) filter (where doc.doc_type in ('purchase_invoice', 'expense', 'spend_money')) as purchase_base,
             sum(dl.tax_amount) filter (where doc.doc_type in ('purchase_invoice', 'expense', 'spend_money')) as purchase_tax
        from public.fin_document_lines dl
        join public.fin_documents doc on doc.id = dl.document_id
       where doc.status <> 'void' and doc.date between p_from and p_to and dl.tax_id is not null
       group by dl.tax_id
    ) d on d.tax_id = t.id
    left join (
      select (select channel_tax_id from public.fin_settings) as tax_id,
             sum(op.gross - op.shipping - op.tax) as base, sum(op.tax) as tax
        from public.fin_order_postings op
       where op.state = 'posted' and op.tax > 0 and op.posted_date between p_from and p_to
    ) ch on ch.tax_id = t.id
   order by t.rate, t.name
$$;

-- ---------------------------------------------------------------------------
-- Inventory
-- ---------------------------------------------------------------------------
create function public.fin_inventory_summary(p_as_of date)
returns table (
  product_id uuid, sku text, name text, kind text, unit text, is_active boolean, track_inventory boolean,
  unit_cost numeric, sell_price numeric, qty numeric, value numeric
)
language sql stable set search_path = '' as $$
  select p.id, p.sku, p.name, p.kind, p.unit, p.is_active, p.track_inventory,
         public.fin__unit_cost(p.id), p.sell_price,
         coalesce(m.qty, 0), coalesce(m.value, 0)
    from public.fin_products p
    left join (
      select product_id, sum(qty) as qty, sum(value) as value
        from public.fin_inventory_moves
       where p_as_of is null or date <= p_as_of
       group by product_id
    ) m on m.product_id = p.id
   order by p.kind, p.sku
$$;

-- ---------------------------------------------------------------------------
-- Dashboard: everything the home page shows, in one round trip
-- ---------------------------------------------------------------------------
create function public.fin_dashboard(p_from date, p_to date) returns jsonb
language sql stable set search_path = '' as $$
  with span as (
    select p_from as d_from, p_to as d_to,
           (p_from - (p_to - p_from + 1))::date as prev_from, (p_from - 1)::date as prev_to,
           (now() at time zone 'Asia/Jakarta')::date as today
  ),
  bal as (
    select b.* from public.fin_account_balances(null, (select today from span)) b
  ),
  pl as (
    select
      coalesce(sum(l.credit - l.debit) filter (where a.category = 'revenue' and l.date between s.d_from and s.d_to), 0) as revenue,
      coalesce(sum(l.debit - l.credit) filter (where a.category = 'cogs' and l.date between s.d_from and s.d_to), 0) as cogs,
      coalesce(sum(l.debit - l.credit) filter (where a.category = 'expense' and l.date between s.d_from and s.d_to), 0) as expense,
      coalesce(sum(l.credit - l.debit) filter (where a.category = 'other_income' and l.date between s.d_from and s.d_to), 0)
        - coalesce(sum(l.debit - l.credit) filter (where a.category = 'other_expense' and l.date between s.d_from and s.d_to), 0) as other_net,
      coalesce(sum(l.credit - l.debit) filter (where a.category = 'revenue' and l.date between s.prev_from and s.prev_to), 0) as prev_revenue,
      coalesce(sum(l.debit - l.credit) filter (where a.category = 'cogs' and l.date between s.prev_from and s.prev_to), 0) as prev_cogs,
      coalesce(sum(l.debit - l.credit) filter (where a.category = 'expense' and l.date between s.prev_from and s.prev_to), 0) as prev_expense,
      coalesce(sum(l.credit - l.debit) filter (where a.category = 'other_income' and l.date between s.prev_from and s.prev_to), 0)
        - coalesce(sum(l.debit - l.credit) filter (where a.category = 'other_expense' and l.date between s.prev_from and s.prev_to), 0) as prev_other_net
      from span s
      left join public.fin_journal_lines l on not l.is_void and l.date between s.prev_from and s.d_to
      left join public.fin_accounts a on a.id = l.account_id
     group by s.d_from
  )
  select jsonb_build_object(
    'period', (select jsonb_build_object('from', d_from, 'to', d_to, 'prev_from', prev_from, 'prev_to', prev_to) from span),
    'pl', (select to_jsonb(pl) from pl),
    'cash_accounts', coalesce((
      select jsonb_agg(jsonb_build_object('account_id', account_id, 'code', code, 'name', name, 'balance', closing) order by code)
        from bal where category = 'cash_bank' and (is_active or closing <> 0)), '[]'::jsonb),
    'cash_total', coalesce((select sum(closing) from bal where category = 'cash_bank'), 0),
    'receivable_total', coalesce((select sum(closing) from bal where category = 'accounts_receivable'), 0),
    'payable_total', coalesce((select -sum(closing) from bal where category in ('accounts_payable', 'credit_card')), 0),
    'inventory_total', coalesce((select sum(closing) from bal where category = 'inventory'), 0),
    'receivables', coalesce((
      select jsonb_agg(jsonb_build_object('account_id', account_id, 'code', code, 'name', name, 'balance', closing) order by code)
        from bal where category = 'accounts_receivable' and closing <> 0), '[]'::jsonb),
    'overdue_invoices', (
      select jsonb_build_object('count', count(*), 'amount', coalesce(sum(balance_due), 0))
        from public.fin_documents
       where doc_type = 'sales_invoice' and status in ('open', 'partial') and due_date < (select today from span)),
    'open_invoices', (
      select jsonb_build_object('count', count(*), 'amount', coalesce(sum(balance_due), 0))
        from public.fin_documents where doc_type = 'sales_invoice' and status in ('open', 'partial')),
    'overdue_bills', (
      select jsonb_build_object('count', count(*), 'amount', coalesce(sum(balance_due), 0))
        from public.fin_documents
       where doc_type in ('purchase_invoice', 'expense') and status in ('open', 'partial') and due_date < (select today from span)),
    'open_bills', (
      select jsonb_build_object('count', count(*), 'amount', coalesce(sum(balance_due), 0))
        from public.fin_documents where doc_type in ('purchase_invoice', 'expense') and status in ('open', 'partial')),
    'monthly', coalesce((
      select jsonb_agg(to_jsonb(m) order by m.month)
        from public.fin_monthly_pl(
               (date_trunc('month', (select d_to from span)) - interval '11 months')::date,
               (select d_to from span)) m), '[]'::jsonb),
    'channels', coalesce((
      select jsonb_agg(to_jsonb(c) order by c.gross desc)
        from public.fin_sales_by_channel((select d_from from span), (select d_to from span)) c
       where c.orders > 0), '[]'::jsonb),
    'top_expenses', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.amount desc)
        from (
          select a.id as account_id, a.code, a.name, sum(l.debit - l.credit) as amount
            from public.fin_journal_lines l
            join public.fin_accounts a on a.id = l.account_id and a.category in ('expense', 'other_expense')
           where not l.is_void and l.date between (select d_from from span) and (select d_to from span)
           group by a.id, a.code, a.name
          having sum(l.debit - l.credit) > 0
           order by 4 desc
           limit 8
        ) x), '[]'::jsonb),
    'uncosted_orders', (select count(*) from public.fin_order_postings where state = 'posted' and uncosted_lines > 0),
    'sync', (select value from public.fin_state where key = 'channel_sync'),
    'lock_date', (select lock_date from public.fin_settings),
    'books_start_date', (select books_start_date from public.fin_settings)
  )
$$;
