-- =============================================================================
-- Treelogy Finance · 28 · Expense totals as Jurnal counts them; account currency
-- -----------------------------------------------------------------------------
-- 1. Jurnal's "Expenses this month" and "last 30 days" cards add the journal
--    entries posted to expense accounts (Expenses, Other Expense, Cost of
--    Sales) to the expenses themselves; their counts are of expenses only.
--    "This month" stops at the month's end, so a mistyped future date (Jurnal
--    has expenses dated 2028) does not land in it.
-- 2. A cash/bank account keeps money in one currency, as in Jurnal (BNI - EUR,
--    BNI - USD, Hana Bank - CNY). Its balance in that currency is the sum of
--    each line's fx_amount, or of the rupiah amount where none was recorded
--    (Jurnal took the EUR and USD opening balances at rate 1).
-- =============================================================================

alter table public.fin_accounts
  add column currency text not null default 'IDR' references public.fin_currencies (code);

alter table public.fin_journal_lines
  add column fx_amount numeric(20, 2);
comment on column public.fin_journal_lines.fx_amount is
  'Signed amount (debit positive) in the account''s own currency, when it is not rupiah.';

update public.fin_accounts a
   set currency = v.currency
  from (values ('11.02.02', 'EUR'), ('11.02.03', 'USD'), ('11.02.06', 'CNY')) as v (code, currency)
 where a.code = v.code and a.category = 'cash_bank'
   and exists (select 1 from public.fin_currencies c where c.code = v.currency);

-- -----------------------------------------------------------------------------
create or replace function public.fin_document_stats(p_types text[])
returns jsonb
language sql
stable
set search_path to ''
as $function$
  with t as (select (now() at time zone 'Asia/Makassar')::date as today),
  -- Journal entries on expense accounts, which Jurnal's expense cards count too.
  je as (
    select e.date, l.debit - l.credit as amount
      from public.fin_journal_lines l
      join public.fin_journal_entries e on e.id = l.entry_id and e.status = 'posted' and e.source = 'manual'
      join public.fin_accounts a on a.id = l.account_id and a.category in ('expense', 'other_expense', 'cogs')
     where 'expense' = any (p_types)
  )
  select jsonb_build_object(
    'open_count', count(*) filter (where d.status in ('open', 'partial')),
    'open_amount', coalesce(sum(d.balance_due) filter (where d.status in ('open', 'partial')), 0),
    'overdue_count', count(*) filter (where d.status in ('open', 'partial') and d.due_date < t.today),
    'overdue_amount', coalesce(sum(d.balance_due) filter (where d.status in ('open', 'partial') and d.due_date < t.today), 0),
    'month_count', count(*) filter (where d.status <> 'void' and d.date >= date_trunc('month', t.today)
                                      and d.date < date_trunc('month', t.today) + interval '1 month'),
    'month_total', coalesce(sum(d.total) filter (where d.status <> 'void' and d.date >= date_trunc('month', t.today)
                                                   and d.date < date_trunc('month', t.today) + interval '1 month'), 0),
    'recent_count', count(*) filter (where d.status <> 'void' and d.date between t.today - 30 and t.today),
    'recent_total', coalesce(sum(d.total) filter (where d.status <> 'void' and d.date between t.today - 30 and t.today), 0),
    'journal_month', coalesce((select sum(je.amount) from je where je.date >= date_trunc('month', t.today)
                                 and je.date < date_trunc('month', t.today) + interval '1 month'), 0),
    'journal_recent', coalesce((select sum(je.amount) from je where je.date between t.today - 30 and t.today), 0),
    'paid_30d', coalesce((
      select sum(pa.amount)
        from public.fin_payment_allocations pa
        join public.fin_payments pm on pm.id = pa.payment_id and pm.status = 'posted'
        join public.fin_documents pd on pd.id = pa.document_id
       where pd.doc_type = any (p_types) and pm.date >= (select today - 30 from t)), 0))
    from t
    left join public.fin_documents d on d.doc_type = any (p_types)
   group by t.today
$function$;

-- -----------------------------------------------------------------------------
-- An account's currency is set when it is created and may change only while it
-- has no transactions, as in Jurnal.
create or replace function public.fin_save_account(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid := public.fin__uuid(p, 'id');
  v_code text := public.fin__text(p, 'code');
  v_name text := public.fin__text(p, 'name');
  v_category text := public.fin__text(p, 'category');
  v_active boolean := public.fin__bool(p, 'is_active', true);
  v_currency text := upper(coalesce(nullif(public.fin__text(p, 'currency'), ''), 'IDR'));
  v_old public.fin_accounts%rowtype;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_code = '' or v_name = '' then
    raise exception 'Kode dan nama akun wajib diisi.';
  end if;
  if not exists (select 1 from public.fin_account_categories where key = v_category) then
    raise exception 'Kategori akun tidak dikenal.';
  end if;
  if exists (select 1 from public.fin_accounts where code = v_code and id is distinct from v_id) then
    raise exception 'Kode akun % sudah dipakai.', v_code;
  end if;
  if v_currency <> 'IDR' and v_category <> 'cash_bank' then
    raise exception 'Only cash & bank accounts can hold a foreign currency.';
  end if;
  if not exists (select 1 from public.fin_currencies where code = v_currency) then
    raise exception 'Unknown currency %.', v_currency;
  end if;

  if v_id is null then
    insert into public.fin_accounts (code, name, category, description, is_active, bank_name, bank_account_no, bank_account_holder, currency)
    values (v_code, v_name, v_category, public.fin__text(p, 'description'), v_active,
            public.fin__text(p, 'bank_name'), public.fin__text(p, 'bank_account_no'), public.fin__text(p, 'bank_account_holder'), v_currency)
    returning id into v_id;
    perform public.fin__log('create', 'account', v_id::text, 'Akun baru ' || v_code || ' ' || v_name, p);
  else
    select * into v_old from public.fin_accounts where id = v_id for update;
    if not found then
      raise exception 'Akun tidak ditemukan.';
    end if;
    if v_old.category <> v_category and exists (select 1 from public.fin_journal_lines where account_id = v_id) then
      if (select class from public.fin_account_categories where key = v_old.category)
         <> (select class from public.fin_account_categories where key = v_category) then
        raise exception 'Akun yang sudah memiliki transaksi hanya dapat dipindah ke kategori sejenis (aset ke aset, beban ke beban, dst).';
      end if;
    end if;
    if v_old.currency <> v_currency and exists (select 1 from public.fin_journal_lines where account_id = v_id) then
      raise exception 'The currency of an account with transactions cannot be changed.';
    end if;
    if not v_active and (v_old.is_system or exists (select 1 from public.fin_account_links where account_id = v_id)) then
      raise exception 'Akun ini dipakai oleh posting otomatis dan tidak dapat dinonaktifkan. Ganti dulu di Pemetaan Akun.';
    end if;
    update public.fin_accounts
       set code = v_code, name = v_name, category = v_category,
           description = public.fin__text(p, 'description'), is_active = v_active,
           bank_name = public.fin__text(p, 'bank_name'),
           bank_account_no = public.fin__text(p, 'bank_account_no'),
           bank_account_holder = public.fin__text(p, 'bank_account_holder'),
           currency = v_currency,
           updated_at = now()
     where id = v_id;
    perform public.fin__log('update', 'account', v_id::text, 'Ubah akun ' || v_code || ' ' || v_name,
      jsonb_build_object('before', to_jsonb(v_old), 'after', p));
  end if;
  return v_id;
end;
$$;
