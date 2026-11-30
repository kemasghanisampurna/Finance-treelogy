-- Mekari Jurnal's bank-statement balances and foreign amounts (Cash & bank page,
-- read 2026-11-30). Applied once to the live database after migration 28.

-- Hana Bank - CNY received CNY 3,000.00 (Rp 8,170,710 at 2,723.57) on 10 Nov 2026.
update public.fin_journal_lines l
   set fx_amount = 3000.00
  from public.fin_accounts a, public.fin_journal_entries e
 where a.id = l.account_id and e.id = l.entry_id
   and a.code = '11.02.06' and e.date = '2026-11-10' and l.debit = 8170710.00 and l.fx_amount is null;

-- Statement balances Jurnal holds, all as of 31 Aug 2026 (in each account's currency).
insert into public.fin_reconciliations (account_id, statement_date, statement_balance, note)
select a.id, '2026-08-31', v.balance, 'Statement balance from Mekari Jurnal'
  from (values ('11.01.02', 33554980.00), ('11.01.04', 389355.00), ('11.02.01', 83611924.00),
               ('11.02.02', 127545256.57), ('11.02.03', 9340764.48), ('11.02.04', 41238297.19)) as v (code, balance)
  join public.fin_accounts a on a.code = v.code
on conflict (account_id, statement_date) do nothing;
