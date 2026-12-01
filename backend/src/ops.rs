//! Every operation the API exposes, in one table.
//!
//! An operation is a name, one SQL statement and a little metadata. The
//! statement receives the request's arguments as a single `jsonb` parameter
//! (`$1`) and returns a single `jsonb` value; the database runs it as the
//! signed-in user (see `Db::call`), so authorisation is not decided here but
//! by row level security and the role checks inside the `fin_*` functions.
//!
//! Reads select only the columns the screen shows. Writes go through the
//! database functions that own the accounting rules.

use std::{collections::HashMap, sync::OnceLock};

use crate::cache::Tag;

/// One operation of the API.
pub struct Op {
    /// Name used in the URL (`/api/q/<name>` or `/api/x/<name>`).
    pub name: &'static str,

    /// The statement: receives the arguments as `$1` (jsonb) and returns one jsonb value.
    pub sql: &'static str,

    /// Changes data: POST only, CSRF-checked, never cached.
    pub write: bool,

    /// Non-empty: the result is master data, cached until one of these tags is bumped.
    pub cache: &'static [Tag],

    /// Tags bumped after this (write) operation succeeds.
    pub invalidates: &'static [Tag],
}

/// Declares a read that is always answered by the database.
///
/// # Arguments
///
/// * `name` - Operation name.
/// * `sql` - Its statement.
///
/// # Returns
///
/// The operation.
const fn read(name: &'static str, sql: &'static str) -> Op {
    Op {
        name,
        sql,
        write: false,
        cache: &[],
        invalidates: &[],
    }
}

/// Declares a read of master data that may be answered from memory.
///
/// # Arguments
///
/// * `name` - Operation name.
/// * `cache` - Tags the result depends on.
/// * `sql` - Its statement.
///
/// # Returns
///
/// The operation.
const fn cached(name: &'static str, cache: &'static [Tag], sql: &'static str) -> Op {
    Op {
        name,
        sql,
        write: false,
        cache,
        invalidates: &[],
    }
}

/// Declares an operation that changes data.
///
/// # Arguments
///
/// * `name` - Operation name.
/// * `invalidates` - Cache tags to bump after it succeeds.
/// * `sql` - Its statement.
///
/// # Returns
///
/// The operation.
const fn write(name: &'static str, invalidates: &'static [Tag], sql: &'static str) -> Op {
    Op {
        name,
        sql,
        write: true,
        cache: &[],
        invalidates,
    }
}

/// Wraps a call that returns nothing so the statement still yields jsonb.
///
/// The call's value is part of the result on purpose. A wrapper that only
/// tests it (`(f()) is null is not null`) is folded to a constant by the
/// planner, which then never runs the function, while the API still answers
/// "ok". Using the value makes the call impossible to optimise away.
macro_rules! done {
    ($call:literal) => {
        concat!("select jsonb_build_object('ok', true, 'result', (", $call, ")::text)")
    };
}

/// The complete list of operations.
pub static OPS: &[Op] = &[
    /* ------------------------------------------------------------- session */
    read("me", "select public.fin_me()"),
    write("password.ack", &[Tag::Members], done!("public.fin_ack_password_changed()")),

    /* ----------------------------------------------------------- dashboard */
    read("dashboard", "select public.fin_dashboard(($1->>'from')::date, ($1->>'to')::date)"),
    read("sync.state", "select (select value from public.fin_state where key = 'channel_sync')"),

    /* ------------------------------------------------------------ accounts */
    cached("accounts.options", &[Tag::Accounts], "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'id', id, 'code', code, 'name', name, 'category', category, 'is_active', is_active) order by code), '[]'::jsonb)
          from public.fin_accounts"),
    read("accounts.get", "
        select jsonb_build_object(
                 'id', a.id, 'code', a.code, 'name', a.name, 'category', a.category, 'description', a.description,
                 'is_active', a.is_active, 'is_system', a.is_system, 'bank_name', a.bank_name,
                 'bank_account_no', a.bank_account_no, 'bank_account_holder', a.bank_account_holder,
                 'currency', a.currency,
                 'has_entries', exists (select 1 from public.fin_journal_lines l where l.account_id = a.id),
                 'link_keys', coalesce((select jsonb_agg(k.label order by k.sort) from public.fin_account_links k where k.account_id = a.id), '[]'::jsonb))
          from public.fin_accounts a where a.id = ($1->>'id')::uuid"),
    read("balances", "
        select coalesce(jsonb_agg(to_jsonb(b) order by b.sort, b.code), '[]'::jsonb)
          from public.fin_account_balances(nullif($1->>'from', '')::date, nullif($1->>'to', '')::date) b"),
    read("ledger", "
        select public.fin_general_ledger(($1->>'account_id')::uuid, nullif($1->>'from', '')::date, nullif($1->>'to', '')::date,
                 coalesce(nullif($1->>'limit', '')::int, 100), coalesce(nullif($1->>'offset', '')::int, 0))"),
    write("account.save", &[Tag::Accounts, Tag::Links], "select to_jsonb(public.fin_save_account($1))"),
    write("account.delete", &[Tag::Accounts, Tag::Links], done!("public.fin_delete_account(($1->>'id')::uuid)")),
    cached("links.list", &[Tag::Links, Tag::Accounts], "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'key', k.key, 'label', k.label, 'hint', k.hint, 'account_id', k.account_id,
                 'account_code', a.code, 'account_name', a.name) order by k.sort), '[]'::jsonb)
          from public.fin_account_links k join public.fin_accounts a on a.id = k.account_id"),
    write("link.set", &[Tag::Links], done!("public.fin_set_account_link($1->>'key', ($1->>'account_id')::uuid)")),

    /* -------------------------------------------------------------- journal */
    read("journal.list", "select public.fin_journal_list($1)"),
    read("journal.get", "select public.fin_journal_entry(($1->>'id')::uuid)"),
    write("journal.save", &[], "select to_jsonb(public.fin_save_journal($1))"),
    write("journal.void", &[], done!("public.fin_void_journal(($1->>'id')::uuid, coalesce($1->>'reason', ''))")),
    read("opening.get", "
        select jsonb_build_object(
                 'date', e.date, 'entry_id', e.id,
                 'lines', coalesce((select jsonb_agg(jsonb_build_object(
                            'account_id', l.account_id, 'debit', l.debit, 'credit', l.credit) order by l.line_no)
                            from public.fin_journal_lines l where l.entry_id = e.id), '[]'::jsonb))
          from public.fin_journal_entries e
         where e.source = 'opening' and e.status = 'posted' order by e.created_at limit 1"),
    write("opening.save", &[], "select to_jsonb(public.fin_save_opening_balances($1))"),

    /* -------------------------------------------------------------- reports */
    read("reports.monthly_pl", "
        select coalesce(jsonb_agg(to_jsonb(m) order by m.month), '[]'::jsonb)
          from public.fin_monthly_pl(($1->>'from')::date, ($1->>'to')::date) m"),
    read("reports.cash_flow", "
        select jsonb_build_object(
                 'rows', coalesce((select jsonb_agg(to_jsonb(f)) from public.fin_cash_flow(($1->>'from')::date, ($1->>'to')::date) f), '[]'::jsonb),
                 'opening', coalesce((select sum(l.debit - l.credit) from public.fin_journal_lines l
                              join public.fin_accounts a on a.id = l.account_id and a.category = 'cash_bank'
                             where not l.is_void and l.date < ($1->>'from')::date), 0),
                 'closing', coalesce((select sum(l.debit - l.credit) from public.fin_journal_lines l
                              join public.fin_accounts a on a.id = l.account_id and a.category = 'cash_bank'
                             where not l.is_void and l.date <= ($1->>'to')::date), 0))"),
    read("reports.aging_summary", "
        select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb)
          from public.fin_aging_summary($1->>'kind', ($1->>'as_of')::date) s"),
    read("reports.aging_detail", "
        select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb)
          from public.fin_aging_detail($1->>'kind', ($1->>'as_of')::date, nullif($1->>'contact_id', '')::uuid, 1000) d"),
    read("reports.sales_by_channel", "
        select coalesce(jsonb_agg(to_jsonb(c) order by c.sort), '[]'::jsonb)
          from public.fin_sales_by_channel(($1->>'from')::date, ($1->>'to')::date) c"),
    read("reports.sales_by_product", "select public.fin_sales_by_product(($1->>'from')::date, ($1->>'to')::date)"),
    read("reports.tax_summary", "
        select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb)
          from public.fin_tax_summary(($1->>'from')::date, ($1->>'to')::date) t"),
    read("reports.inventory", "
        select coalesce(jsonb_agg(to_jsonb(i) order by i.kind, i.sku), '[]'::jsonb)
          from public.fin_inventory_summary(nullif($1->>'as_of', '')::date) i"),
    // Every account that moved or carries a balance, with its lines in the period.
    // Capped at 3000 lines: a month of channel orders is thousands of lines, and the
    // per-account ledger (/akun/<id>) pages through any account in full.
    read("reports.general_ledger", "
        with acc as (
          select b.account_id, b.code, b.name, b.normal_balance, b.opening, b.debit, b.credit, b.closing
            from public.fin_account_balances(($1->>'from')::date, ($1->>'to')::date) b
           where (b.opening <> 0 or b.debit <> 0 or b.credit <> 0)
             and (nullif($1->>'account_id', '') is null or b.account_id = ($1->>'account_id')::uuid)
        ),
        ln as (
          select l.id, l.account_id, l.date, e.id as entry_id, e.entry_no, e.source,
                 coalesce(nullif(l.description, ''), e.memo) as description, l.debit, l.credit
            from public.fin_journal_lines l
            join public.fin_journal_entries e on e.id = l.entry_id
           where not l.is_void
             and l.date >= ($1->>'from')::date and l.date <= ($1->>'to')::date
             and l.account_id in (select account_id from acc)
           order by l.date, l.id
           limit 3001
        )
        select jsonb_build_object(
                 'truncated', (select count(*) from ln) > 3000,
                 'accounts', coalesce((
                   select jsonb_agg(jsonb_build_object(
                            'account_id', a.account_id, 'code', a.code, 'name', a.name,
                            'normal_balance', a.normal_balance, 'opening', a.opening, 'debit', a.debit,
                            'credit', a.credit, 'closing', a.closing,
                            'lines', coalesce((
                              select jsonb_agg(jsonb_build_object(
                                       'date', x.date, 'entry_id', x.entry_id, 'entry_no', x.entry_no, 'source', x.source,
                                       'description', x.description, 'debit', x.debit, 'credit', x.credit) order by x.date, x.id)
                                from (select * from ln order by date, id limit 3000) x
                               where x.account_id = a.account_id), '[]'::jsonb)) order by a.code)
                     from acc a), '[]'::jsonb))"),
    // Equity accounts plus the profit that has not been closed into them.
    read("reports.equity_changes", "
        with b as (select * from public.fin_account_balances(($1->>'from')::date, ($1->>'to')::date))
        select jsonb_build_object(
                 'accounts', coalesce((
                   select jsonb_agg(jsonb_build_object(
                            'account_id', account_id, 'code', code, 'name', name, 'opening', -opening,
                            'increase', credit, 'decrease', debit, 'closing', -closing) order by code)
                     from b where class = 'equity' and (opening <> 0 or debit <> 0 or credit <> 0)), '[]'::jsonb),
                 'profit_opening', (select coalesce(-sum(opening), 0) from b where class in ('income', 'expense')),
                 'profit_period', (select coalesce(sum(credit - debit), 0) from b where class in ('income', 'expense')))"),
    // Invoices, bills or expenses in the period, per contact.
    read("reports.documents_by_contact", "
        select coalesce(jsonb_agg(to_jsonb(x) order by x.total desc, x.name), '[]'::jsonb)
          from (select d.contact_id, coalesce(c.name, '(tanpa kontak)') as name, count(*) as count,
                       sum(d.subtotal) as subtotal, sum(d.tax_total) as tax, sum(d.total) as total,
                       sum(d.amount_paid) as paid, sum(d.balance_due) as balance
                  from public.fin_documents d
                  left join public.fin_contacts c on c.id = d.contact_id
                 where d.doc_type = any (string_to_array($1->>'types', ','))
                   and d.status <> 'void'
                   and d.date >= ($1->>'from')::date and d.date <= ($1->>'to')::date
                 group by d.contact_id, c.name) x"),
    // Document lines in the period, per product (lines without one are grouped by account).
    read("reports.lines_by_product", "
        select coalesce(jsonb_agg(to_jsonb(x) order by x.amount desc), '[]'::jsonb)
          from (select coalesce(p.sku, a.code) as code, coalesce(p.name, a.name) as name, p.unit,
                       (p.id is not null) as is_product, count(distinct d.id) as documents,
                       sum(l.qty) as qty, sum(l.amount) as amount,
                       round(sum(l.amount) / nullif(sum(l.qty), 0), 2) as avg_price
                  from public.fin_document_lines l
                  join public.fin_documents d on d.id = l.document_id
                  join public.fin_accounts a on a.id = l.account_id
                  left join public.fin_products p on p.id = l.product_id
                 where d.doc_type = any (string_to_array($1->>'types', ','))
                   and d.status <> 'void'
                   and d.date >= ($1->>'from')::date and d.date <= ($1->>'to')::date
                 group by p.id, p.sku, p.name, p.unit, a.code, a.name) x"),
    // Expense lines in the period: totals per expense account and the lines themselves.
    read("reports.expense_details", "
        with f as (
          select d.id, d.doc_no, d.date, d.status, coalesce(c.name, '') as contact_name,
                 a.code as account_code, a.name as account_name, l.description, l.amount, l.tax_amount, l.line_no
            from public.fin_document_lines l
            join public.fin_documents d on d.id = l.document_id
            join public.fin_accounts a on a.id = l.account_id
            left join public.fin_contacts c on c.id = d.contact_id
           where d.doc_type = 'expense' and d.status <> 'void'
             and d.date >= ($1->>'from')::date and d.date <= ($1->>'to')::date
        )
        select jsonb_build_object(
                 'total', (select count(*) from f),
                 'by_account', coalesce((
                   select jsonb_agg(to_jsonb(y) order by y.amount desc)
                     from (select account_code, account_name, count(*) as lines, sum(amount) as amount, sum(tax_amount) as tax
                             from f group by account_code, account_name) y), '[]'::jsonb),
                 'rows', coalesce((
                   select jsonb_agg(to_jsonb(x) order by x.date desc, x.doc_no desc, x.line_no)
                     from (select * from f order by date desc, doc_no desc, line_no limit 2000) x), '[]'::jsonb))"),
    // Jurnal's cash & bank list: each account with its last bank statement balance.
    // Balances over all time, future-dated entries included, as Jurnal's "Balance in Jurnal";
    // a foreign-currency account also in its own currency (each line's fx_amount, or rupiah).
    read("cash.accounts", "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'account_id', b.account_id, 'code', b.code, 'name', b.name, 'category', b.category,
                 'is_active', b.is_active, 'balance', b.closing,
                 'currency', a.currency, 'symbol', c.symbol,
                 'fx_balance', case when a.currency <> 'IDR' then fx.amount end,
                 'statement_balance', r.statement_balance, 'statement_date', r.statement_date)
                 order by b.sort, b.code), '[]'::jsonb)
          from public.fin_account_balances(null, greatest((now() at time zone 'Asia/Makassar')::date,
                 coalesce((select max(e.date) from public.fin_journal_entries e), '2000-01-01'::date))) b
          join public.fin_accounts a on a.id = b.account_id
          left join public.fin_currencies c on c.code = a.currency
          left join lateral (
            select coalesce(sum(coalesce(l.fx_amount, l.debit - l.credit)), 0) as amount
              from public.fin_journal_lines l
              join public.fin_journal_entries e on e.id = l.entry_id and e.status = 'posted'
             where l.account_id = b.account_id and a.currency <> 'IDR') fx on true
          left join lateral (
            select x.statement_balance, x.statement_date from public.fin_reconciliations x
             where x.account_id = b.account_id order by x.statement_date desc limit 1) r on true
         where b.category in ('cash_bank', 'credit_card')"),
    // What falls due in the next 30 days (overdue included), for the cash & bank cards.
    read("cash.outlook", "
        with t as (select (now() at time zone 'Asia/Makassar')::date as today)
        select jsonb_build_object(
                 'receivable_count', count(d.id) filter (where d.doc_type = 'sales_invoice'),
                 'receivable', coalesce(sum(d.balance_due) filter (where d.doc_type = 'sales_invoice'), 0),
                 'payable_count', count(d.id) filter (where d.doc_type in ('purchase_invoice', 'expense')),
                 'payable', coalesce(sum(d.balance_due) filter (where d.doc_type in ('purchase_invoice', 'expense')), 0))
          from t
          left join public.fin_documents d
            on d.status in ('open', 'partial') and d.cash_account_id is null
           and coalesce(d.due_date, d.date) <= t.today + 30"),

    /* ------------------------------------------------------------- contacts */
    cached("contacts.options", &[Tag::Contacts], "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'id', id, 'name', name, 'company', company, 'is_customer', is_customer,
                 'is_supplier', is_supplier, 'is_active', is_active, 'email', email, 'address', address,
                 'default_term', default_term) order by lower(name)), '[]'::jsonb)
          from public.fin_contacts where channel is null"),
    // Jurnal's Terms and Payment methods lists, for the transaction forms.
    read("terms.list", "
        select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'days', days, 'is_active', is_active)
                                  order by sort, days, name), '[]'::jsonb)
          from public.fin_terms"),
    read("currencies.list", "
        select coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'symbol', symbol, 'rate', rate,
                                                     'rate_date', rate_date, 'is_base', is_base, 'is_active', is_active)
                                  order by sort, code), '[]'::jsonb)
          from public.fin_currencies"),
    write("currency.save", &[], "select to_jsonb(public.fin_save_currency($1))"),
    // Attachments of one transaction; the files themselves go through /api/files.
    read("attachments.list", "
        select coalesce(jsonb_agg(jsonb_build_object('id', id, 'file_name', file_name, 'mime_type', mime_type,
                                                     'size_bytes', size_bytes, 'created_at', created_at,
                                                     'stored_bytes', coalesce(stored_bytes, size_bytes),
                                                     'original_bytes', coalesce(original_bytes, size_bytes))
                                  order by created_at), '[]'::jsonb)
          from public.fin_attachments
         where owner_type = $1->>'owner_type' and owner_id = ($1->>'owner_id')::uuid"),
    // Jurnal's Attachments list: every file, with the transaction it belongs to.
    read("attachments.all", "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'id', a.id, 'file_name', a.file_name, 'mime_type', a.mime_type, 'size_bytes', a.size_bytes,
                 'created_at', a.created_at, 'owner_type', a.owner_type, 'owner_id', a.owner_id,
                 'doc_type', d.doc_type, 'label', coalesce(d.doc_no, e.entry_no, '')) order by a.created_at desc), '[]'::jsonb)
          from public.fin_attachments a
          left join public.fin_documents d on a.owner_type = 'document' and d.id = a.owner_id
          left join public.fin_journal_entries e on a.owner_type = 'journal' and e.id = a.owner_id"),
    read("attachment.get", "
        select jsonb_build_object('path', path, 'file_name', file_name, 'mime_type', mime_type, 'encoding', encoding)
          from public.fin_attachments where id = ($1->>'id')::uuid"),
    write("attachment.add", &[], "select to_jsonb(public.fin_add_attachment($1))"),
    write("attachment.remove", &[], "select to_jsonb(public.fin_delete_attachment(($1->>'id')::uuid))"),
    read("payment_methods.list", "
        select coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'is_active', is_active)
                                  order by sort, name), '[]'::jsonb)
          from public.fin_payment_methods"),
    read("contacts.list", "
        with f as (
          select c.id, c.name, c.company, c.is_customer, c.is_supplier, c.is_employee, c.is_other,
                 c.email, c.phone, c.is_active
            from public.fin_contacts c
           where c.channel is null
             and case coalesce($1->>'kind', '')
                   when 'customer' then c.is_customer when 'supplier' then c.is_supplier
                   when 'employee' then c.is_employee when 'other' then c.is_other else true end
             and (coalesce($1->>'q', '') = ''
                  or c.name ilike '%' || ($1->>'q') || '%' or c.company ilike '%' || ($1->>'q') || '%'
                  or c.phone ilike '%' || ($1->>'q') || '%' or c.email ilike '%' || ($1->>'q') || '%')
        ),
        b as (select contact_id, receivable, payable from public.fin_contact_balances())
        select jsonb_build_object(
                 'total', (select count(*) from f),
                 'receivable', coalesce((select sum(b.receivable) from b join f on f.id = b.contact_id), 0),
                 'payable', coalesce((select sum(b.payable) from b join f on f.id = b.contact_id), 0),
                 'rows', coalesce((
                   select jsonb_agg(to_jsonb(x))
                     from (select f.*, coalesce(b.receivable, 0) as receivable, coalesce(b.payable, 0) as payable
                             from f left join b on b.contact_id = f.id
                            order by lower(f.name)
                            limit least(coalesce(nullif($1->>'limit', '')::int, 50), 500)
                           offset coalesce(nullif($1->>'offset', '')::int, 0)) x), '[]'::jsonb))"),
    read("contacts.get", "
        select jsonb_build_object(
                 'id', c.id, 'name', c.name, 'company', c.company, 'is_customer', c.is_customer,
                 'is_supplier', c.is_supplier, 'is_employee', c.is_employee, 'is_other', c.is_other,
                 'email', c.email, 'phone', c.phone, 'address', c.address, 'npwp', c.npwp, 'notes', c.notes,
                 'channel', c.channel, 'is_active', c.is_active, 'created_at', c.created_at,
                 'receivable', coalesce((select b.receivable from public.fin_contact_balances() b where b.contact_id = c.id), 0),
                 'payable', coalesce((select b.payable from public.fin_contact_balances() b where b.contact_id = c.id), 0))
          from public.fin_contacts c where c.id = ($1->>'id')::uuid"),
    write("contact.save", &[Tag::Contacts], "select to_jsonb(public.fin_save_contact($1))"),
    write("contact.delete", &[Tag::Contacts], done!("public.fin_delete_contact(($1->>'id')::uuid)")),

    /* ------------------------------------------------------------- products */
    cached("products.options", &[Tag::Products], "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'id', id, 'sku', sku, 'name', name, 'kind', kind, 'unit', unit, 'sell_price', sell_price,
                 'buy_price', buy_price, 'unit_cost', unit_cost, 'track_inventory', track_inventory,
                 'is_active', is_active) order by sku), '[]'::jsonb)
          from public.fin_products"),
    read("products.get", "
        select jsonb_build_object(
                 'id', p.id, 'sku', p.sku, 'name', p.name, 'kind', p.kind, 'unit', p.unit,
                 'sell_price', p.sell_price, 'buy_price', p.buy_price, 'unit_cost', p.unit_cost,
                 'effective_cost', public.fin__unit_cost(p.id), 'track_inventory', p.track_inventory,
                 'sales_account_id', p.sales_account_id, 'cogs_account_id', p.cogs_account_id,
                 'inventory_account_id', p.inventory_account_id, 'is_active', p.is_active,
                 'category', p.category, 'min_stock', p.min_stock,
                 'qty', coalesce((select sum(m.qty) from public.fin_inventory_moves m where m.product_id = p.id), 0),
                 'components', coalesce((
                   select jsonb_agg(jsonb_build_object(
                            'component_id', pc.component_id, 'sku', c.sku, 'name', c.name,
                            'qty', pc.qty, 'unit_cost', c.unit_cost) order by c.sku)
                     from public.fin_product_components pc join public.fin_products c on c.id = pc.component_id
                    where pc.bundle_id = p.id), '[]'::jsonb),
                 'moves', coalesce((
                   select jsonb_agg(to_jsonb(x))
                     from (select m.date, m.qty, m.unit_cost, m.value, m.source, m.note, m.entry_id
                             from public.fin_inventory_moves m where m.product_id = p.id
                            order by m.date desc, m.id desc limit 50) x), '[]'::jsonb))
          from public.fin_products p where p.id = ($1->>'id')::uuid"),
    // Jurnal's product list: stock against the minimum, cost, and the last price paid.
    read("products.list", "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'product_id', p.id, 'sku', p.sku, 'name', p.name, 'kind', p.kind, 'unit', p.unit,
                 'is_active', p.is_active, 'track_inventory', p.track_inventory, 'category', p.category,
                 'min_stock', p.min_stock, 'unit_cost', public.fin__unit_cost(p.id), 'sell_price', p.sell_price,
                 'buy_price', p.buy_price, 'qty', coalesce(m.qty, 0), 'value', coalesce(m.value, 0),
                 'last_buy_price', (select l.unit_price from public.fin_document_lines l
                                      join public.fin_documents d on d.id = l.document_id
                                     where l.product_id = p.id and d.doc_type = 'purchase_invoice' and d.status <> 'void'
                                     order by d.date desc, d.created_at desc limit 1))
                 order by p.kind, p.sku), '[]'::jsonb)
          from public.fin_products p
          left join (select product_id, sum(qty) as qty, sum(value) as value
                       from public.fin_inventory_moves group by product_id) m on m.product_id = p.id"),
    write("product.save", &[Tag::Products], "select to_jsonb(public.fin_save_product($1))"),
    // Changes only the unit cost, keeping every other field (accounts, recipe) as stored.
    write("product.set_cost", &[Tag::Products], "
        select to_jsonb(public.fin_save_product(
                 to_jsonb(p) || jsonb_build_object(
                   'unit_cost', $1->'unit_cost',
                   'components', coalesce((
                     select jsonb_agg(jsonb_build_object('component_id', pc.component_id, 'qty', pc.qty))
                       from public.fin_product_components pc where pc.bundle_id = p.id), '[]'::jsonb))))
          from public.fin_products p where p.id = ($1->>'id')::uuid"),
    write("product.delete", &[Tag::Products], done!("public.fin_delete_product(($1->>'id')::uuid)")),
    write("inventory.adjust", &[], "select to_jsonb(public.fin_adjust_inventory($1))"),

    /* ----------------------------------------------------------------- tags */
    read("tags.list", "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'id', t.id, 'name', t.name, 'is_active', t.is_active,
                 'documents', (select count(*) from public.fin_document_tags dt where dt.tag_id = t.id)
                              + (select count(*) from public.fin_order_postings op
                                   join public.fin_channels ch on ch.channel = op.channel_key
                                  where ch.tag_id = t.id and op.state = 'posted'))
                 order by t.is_active desc, lower(t.name)), '[]'::jsonb)
          from public.fin_tags t"),
    write("tag.save", &[], "select to_jsonb(public.fin_save_tag($1))"),
    write("tag.delete", &[], done!("public.fin_delete_tag(($1->>'id')::uuid)")),
    write("document.tags", &[], done!(
        "public.fin_set_document_tags(($1->>'id')::uuid, coalesce(array(select jsonb_array_elements_text(coalesce($1->'tag_ids', '[]'::jsonb))::uuid), '{}'))")),
    // Income and expense booked by tagged documents, per tag. A document with two
    // tags counts in both: tags slice the books, they do not partition them.
    read("reports.pl_by_tag", "
        with x as (
          select dt.tag_id, d.id as document_id, c.key as category, l.credit - l.debit as amount
            from public.fin_document_tags dt
            join public.fin_documents d on d.id = dt.document_id and d.status <> 'void'
            join public.fin_journal_lines l on l.entry_id = d.journal_entry_id and not l.is_void
            join public.fin_accounts a on a.id = l.account_id
            join public.fin_account_categories c on c.key = a.category
           where c.class in ('income', 'expense')
             and l.date >= ($1->>'from')::date and l.date <= ($1->>'to')::date
          union all
          -- Channel orders carry their channel's tag, as Jurnal tags each channel's invoices.
          select ch.tag_id, l.entry_id, c.key, l.credit - l.debit
            from public.fin_journal_lines l
            join public.fin_journal_entries e on e.id = l.entry_id and e.source = 'channel_order'
            join public.fin_channels ch on ch.channel = l.channel and ch.tag_id is not null
            join public.fin_accounts a on a.id = l.account_id
            join public.fin_account_categories c on c.key = a.category
           where not l.is_void and c.class in ('income', 'expense')
             and l.date >= ($1->>'from')::date and l.date <= ($1->>'to')::date
        ),
        -- Every tagged document of the period counts, also one that only moves the balance
        -- sheet (seed bought into inventory): it carries the tag all the same.
        n as (
          select dt.tag_id, count(*) as documents
            from public.fin_document_tags dt
            join public.fin_documents d on d.id = dt.document_id and d.status <> 'void'
           where d.date >= ($1->>'from')::date and d.date <= ($1->>'to')::date
           group by dt.tag_id
          union all
          select ch.tag_id, count(*)
            from public.fin_order_postings op
            join public.fin_channels ch on ch.channel = op.channel_key and ch.tag_id is not null
           where op.state = 'posted'
             and op.posted_date >= ($1->>'from')::date and op.posted_date <= ($1->>'to')::date
           group by ch.tag_id
        )
        select coalesce(jsonb_agg(to_jsonb(y) order by y.name), '[]'::jsonb)
          from (select t.id, t.name, t.is_active,
                       coalesce((select sum(n.documents) from n where n.tag_id = t.id), 0) as documents,
                       coalesce(sum(x.amount) filter (where x.category in ('revenue', 'other_income')), 0) as income,
                       coalesce(-sum(x.amount) filter (where x.category = 'cogs'), 0) as cogs,
                       coalesce(-sum(x.amount) filter (where x.category in ('expense', 'other_expense')), 0) as expense,
                       coalesce(sum(x.amount), 0) as net
                  from public.fin_tags t left join x on x.tag_id = t.id
                 group by t.id, t.name, t.is_active
                having t.is_active or count(x.document_id) > 0
                    or exists (select 1 from n where n.tag_id = t.id)) y"),

    /* ---------------------------------------------------- taxes & settings */
    cached("taxes.list", &[Tag::Taxes, Tag::Accounts], "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'id', t.id, 'name', t.name, 'rate', t.rate, 'is_active', t.is_active,
                 'sales_account_id', t.sales_account_id, 'purchase_account_id', t.purchase_account_id,
                 'sales_account', s.code || ' ' || s.name, 'purchase_account', p.code || ' ' || p.name) order by t.rate, t.name), '[]'::jsonb)
          from public.fin_taxes t
          join public.fin_accounts s on s.id = t.sales_account_id
          join public.fin_accounts p on p.id = t.purchase_account_id"),
    write("tax.save", &[Tag::Taxes], "select to_jsonb(public.fin_save_tax($1))"),
    cached("settings.get", &[Tag::Settings], "
        select jsonb_build_object(
                 'company_name', s.company_name, 'legal_name', s.legal_name, 'npwp', s.npwp, 'address', s.address,
                 'phone', s.phone, 'email', s.email, 'books_start_date', s.books_start_date, 'lock_date', s.lock_date,
                 'fiscal_year_start_month', s.fiscal_year_start_month, 'is_pkp', s.is_pkp,
                 'channel_tax_id', s.channel_tax_id, 'channel_auto_post', s.channel_auto_post)
          from public.fin_settings s"),
    write("settings.save", &[Tag::Settings, Tag::Members], done!("public.fin_save_settings($1)")),
    write("lock.set", &[Tag::Settings, Tag::Members], done!("public.fin_set_lock_date(nullif($1->>'date', '')::date)")),

    /* ---------------------------------------------------------------- users */
    read("payments.list", "
        with f as (
          select pm.id, pm.pay_no, pm.direction, pm.date, pm.amount, pm.reference, pm.status,
                 c.name as contact_name, a.name as account_name, pm.journal_entry_id,
                 (select string_agg(d.doc_no, ', ' order by d.doc_no)
                    from public.fin_payment_allocations pa join public.fin_documents d on d.id = pa.document_id
                   where pa.payment_id = pm.id) as documents
            from public.fin_payments pm
            left join public.fin_contacts c on c.id = pm.contact_id
            join public.fin_accounts a on a.id = pm.cash_account_id
           where (coalesce($1->>'direction', '') = '' or pm.direction = $1->>'direction')
             and (nullif($1->>'contact_id', '') is null or pm.contact_id = ($1->>'contact_id')::uuid)
        )
        select jsonb_build_object(
                 'total', (select count(*) from f),
                 'rows', coalesce((
                   select jsonb_agg(to_jsonb(x))
                     from (select * from f order by date desc, pay_no desc
                            limit least(coalesce(nullif($1->>'limit', '')::int, 50), 500)
                           offset coalesce(nullif($1->>'offset', '')::int, 0)) x), '[]'::jsonb))"),
    read("members.list", "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'user_id', user_id, 'email', email, 'full_name', full_name, 'role', role, 'is_active', is_active,
                 'must_change_password', must_change_password, 'invited_at', invited_at, 'created_at', created_at) order by created_at), '[]'::jsonb)
          from public.fin_members"),
    write("user.create", &[Tag::Members], "
        select to_jsonb(public.fin_admin_create_user($1->>'email', $1->>'full_name', $1->>'role', $1->>'password'))"),
    // Called by the invite handler in routes.rs, which then e-mails the link.
    write("user.invite", &[Tag::Members], "
        select public.fin_admin_invite_user($1->>'email', $1->>'full_name', $1->>'role')"),
    write("user.update", &[Tag::Members], done!(
        "public.fin_admin_update_member(($1->>'user_id')::uuid, $1->>'full_name', $1->>'role', ($1->>'is_active')::boolean)")),
    write("user.reset_password", &[Tag::Members], done!(
        "public.fin_admin_reset_password(($1->>'user_id')::uuid, $1->>'password')")),
    read("audit.list", "
        with f as (
          select id, at, actor_name, action, entity, entity_id, summary
            from public.fin_audit_log
           where (coalesce($1->>'q', '') = '' or summary ilike '%' || ($1->>'q') || '%' or actor_name ilike '%' || ($1->>'q') || '%')
             and (coalesce($1->>'entity', '') = '' or entity = $1->>'entity')
        )
        select jsonb_build_object(
                 'total', (select count(*) from f),
                 'rows', coalesce((
                   select jsonb_agg(to_jsonb(x))
                     from (select * from f order by at desc, id desc
                            limit least(coalesce(nullif($1->>'limit', '')::int, 50), 500)
                           offset coalesce(nullif($1->>'offset', '')::int, 0)) x), '[]'::jsonb))"),

    /* ------------------------------------------------------------ documents */
    read("documents.list", "
        with f as (
          select d.id, d.doc_type, d.doc_no, d.date, d.due_date, d.status, d.total, d.amount_paid, d.balance_due,
                 d.reference, d.memo, d.contact_id, c.name as contact_name,
                 d.cash_account_id, ca.name as cash_account_name, d.to_account_id, ta.name as to_account_name,
                 null::text as source, d.urgency, d.requester
            from public.fin_documents d
            left join public.fin_contacts c on c.id = d.contact_id
            left join public.fin_accounts ca on ca.id = d.cash_account_id
            left join public.fin_accounts ta on ta.id = d.to_account_id
           where d.doc_type = any (string_to_array($1->>'types', ','))
             and case coalesce($1->>'status', '')
                   when '' then true
                   when 'unpaid' then d.status in ('open', 'partial')
                   when 'overdue' then d.status in ('open', 'partial') and d.due_date < (now() at time zone 'Asia/Makassar')::date
                   else d.status = $1->>'status' end
             and (nullif($1->>'from', '') is null or d.date >= ($1->>'from')::date)
             and (nullif($1->>'to', '') is null or d.date <= ($1->>'to')::date)
             and (nullif($1->>'contact_id', '') is null or d.contact_id = ($1->>'contact_id')::uuid)
             and (nullif($1->>'account_id', '') is null
                  or d.cash_account_id = ($1->>'account_id')::uuid or d.to_account_id = ($1->>'account_id')::uuid)
             and (nullif($1->>'tag_id', '') is null
                  or exists (select 1 from public.fin_document_tags dt where dt.document_id = d.id and dt.tag_id = ($1->>'tag_id')::uuid))
             -- Category: the account of the first line, as the list shows it.
             and (nullif($1->>'category_id', '') is null
                  or (select l.account_id from public.fin_document_lines l where l.document_id = d.id
                       order by l.line_no limit 1) = ($1->>'category_id')::uuid)
             and (coalesce($1->>'q', '') = ''
                  or d.doc_no ilike '%' || ($1->>'q') || '%' or d.reference ilike '%' || ($1->>'q') || '%'
                  or d.memo ilike '%' || ($1->>'q') || '%' or c.name ilike '%' || ($1->>'q') || '%')
          -- Jurnal's expense list also lists the journal entries posted to expense accounts
          -- (Expenses, Other Expense, Cost of Sales), as Closed, for what they put there.
          union all
          select e.id, 'journal', e.entry_no, e.date, null::date, 'closed', x.amount, x.amount, 0::numeric,
                 ''::text, e.memo, null::uuid, null::text, null::uuid, null::text, null::uuid, null::text, e.source,
                 ''::text, ''::text
            from public.fin_journal_entries e
            cross join lateral (
              select sum(l.debit - l.credit) as amount from public.fin_journal_lines l
                join public.fin_accounts a on a.id = l.account_id and a.category in ('expense', 'other_expense', 'cogs')
               where l.entry_id = e.id) x
           where coalesce($1->>'journals', '') = '1' and coalesce($1->>'status', '') = ''
             and e.status = 'posted' and e.source in ('manual', 'opening') and x.amount is not null
             and nullif($1->>'contact_id', '') is null and nullif($1->>'account_id', '') is null
             and (nullif($1->>'from', '') is null or e.date >= ($1->>'from')::date)
             and (nullif($1->>'to', '') is null or e.date <= ($1->>'to')::date)
             and (nullif($1->>'tag_id', '') is null
                  or exists (select 1 from public.fin_journal_tags jt where jt.entry_id = e.id and jt.tag_id = ($1->>'tag_id')::uuid))
             and (nullif($1->>'category_id', '') is null
                  or exists (select 1 from public.fin_journal_lines l where l.entry_id = e.id and l.account_id = ($1->>'category_id')::uuid))
             and (coalesce($1->>'q', '') = '' or e.entry_no ilike '%' || ($1->>'q') || '%' or e.memo ilike '%' || ($1->>'q') || '%')
        )
        select jsonb_build_object(
                 'total', (select count(*) from f),
                 'sum', (select coalesce(sum(total), 0) from f where status <> 'void'),
                 'rows', coalesce((
                   -- Category (first line's account) and tags are looked up for the page only.
                   select jsonb_agg(to_jsonb(x) || case when x.doc_type = 'journal' then jsonb_build_object(
                            'category', '-Split-', 'category_id', null,
                            'tags', coalesce((select jsonb_agg(t.name order by lower(t.name))
                                                from public.fin_journal_tags jt join public.fin_tags t on t.id = jt.tag_id
                                               where jt.entry_id = x.id), '[]'::jsonb))
                          else jsonb_build_object(
                            'category', (select a.name from public.fin_document_lines l join public.fin_accounts a on a.id = l.account_id
                                          where l.document_id = x.id order by l.line_no limit 1),
                            'category_id', (select l.account_id from public.fin_document_lines l
                                             where l.document_id = x.id order by l.line_no limit 1),
                            'tags', coalesce((select jsonb_agg(t.name order by lower(t.name))
                                                from public.fin_document_tags dt join public.fin_tags t on t.id = dt.tag_id
                                               where dt.document_id = x.id), '[]'::jsonb)) end
                          order by x.date desc, x.doc_no desc)
                     from (select * from f order by date desc, doc_no desc
                            limit least(coalesce(nullif($1->>'limit', '')::int, 50), 500)
                           offset coalesce(nullif($1->>'offset', '')::int, 0)) x), '[]'::jsonb))"),
    read("documents.get", "
        select jsonb_build_object(
                 'id', d.id, 'doc_type', d.doc_type, 'doc_no', d.doc_no, 'date', d.date, 'due_date', d.due_date,
                 'status', d.status, 'price_includes_tax', d.price_includes_tax, 'subtotal', d.subtotal,
                 'tax_total', d.tax_total, 'total', d.total, 'amount_paid', d.amount_paid, 'balance_due', d.balance_due,
                 'reference', d.reference, 'memo', d.memo, 'created_at', d.created_at, 'updated_at', d.updated_at,
                 'voided_at', d.voided_at, 'void_reason', d.void_reason,
                 'message', d.message, 'term_name', d.term_name, 'order_no', d.order_no,
                 'contact_id', d.contact_id, 'contact_name', c.name,
                 'contact_email', nullif(c.email, ''), 'contact_address', nullif(c.address, ''),
                 'cash_account_id', d.cash_account_id, 'cash_account_name', ca.code || ' ' || ca.name,
                 'to_account_id', d.to_account_id, 'to_account_name', ta.code || ' ' || ta.name,
                 'created_by_name', (select coalesce(nullif(m.full_name, ''), m.email) from public.fin_members m where m.user_id = d.created_by),
                 'tag_list', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by lower(t.name))
                                     from public.fin_document_tags dt join public.fin_tags t on t.id = dt.tag_id
                                    where dt.document_id = d.id), '[]'::jsonb),
                 'lines', coalesce((
                   select jsonb_agg(jsonb_build_object(
                            'line_no', l.line_no, 'product_id', l.product_id, 'sku', p.sku, 'product_name', p.name,
                            'unit', coalesce(nullif(l.unit, ''), p.unit),
                            'account_id', l.account_id, 'account_code', a.code, 'account_name', a.name,
                            'description', l.description, 'qty', l.qty, 'unit_price', l.unit_price,
                            'discount_pct', l.discount_pct, 'tax_id', l.tax_id, 'tax_name', t.name,
                            'amount', l.amount, 'tax_amount', l.tax_amount) order by l.line_no)
                     from public.fin_document_lines l
                     left join public.fin_accounts a on a.id = l.account_id
                     left join public.fin_products p on p.id = l.product_id
                     left join public.fin_taxes t on t.id = l.tax_id
                    where l.document_id = d.id), '[]'::jsonb),
                 'payments', coalesce((
                   select jsonb_agg(jsonb_build_object(
                            'id', pm.id, 'pay_no', pm.pay_no, 'date', pm.date, 'status', pm.status, 'amount', pa.amount,
                            'reference', pm.reference, 'account_name', pa_acc.code || ' ' || pa_acc.name,
                            'account_label', pa_acc.name, 'method', pm.method, 'direction', pm.direction) order by pm.date, pm.pay_no)
                     from public.fin_payment_allocations pa
                     join public.fin_payments pm on pm.id = pa.payment_id
                     join public.fin_accounts pa_acc on pa_acc.id = pm.cash_account_id
                    where pa.document_id = d.id), '[]'::jsonb),
                 'journal', public.fin_journal_entry(d.journal_entry_id))
               -- Jurnal's invoice fields, in a second object: one may take 100 arguments at most.
               || jsonb_build_object(
                 'email', d.contact_email, 'billing_address', d.billing_address, 'shipping', d.has_shipping,
                 'shipping_address', d.shipping_address, 'shipping_date', d.shipping_date, 'ship_via', d.ship_via,
                 'tracking_no', d.tracking_no, 'shipping_fee', d.shipping_fee,
                 'discount_type', d.discount_type, 'discount_value', d.discount_value, 'discount_amount', d.discount_amount,
                 'withholding_type', d.withholding_type, 'withholding_value', d.withholding_value,
                 'withholding_amount', d.withholding_amount, 'withholding_account_id', d.withholding_account_id,
                 'withholding_account_name', (select a.code || ' ' || a.name from public.fin_accounts a where a.id = d.withholding_account_id),
                 'deposit_amount', d.deposit_amount, 'deposit_account_id', d.deposit_account_id,
                 'deposit_account_name', (select a.name from public.fin_accounts a where a.id = d.deposit_account_id),
                 'payment_method', d.payment_method, 'currency', d.currency, 'exchange_rate', d.exchange_rate,
                 'currency_symbol', (select symbol from public.fin_currencies where code = d.currency),
                 'fx_prices', coalesce((select jsonb_agg(l.fx_unit_price order by l.line_no) from public.fin_document_lines l
                                         where l.document_id = d.id), '[]'::jsonb),
                 -- Purchase request / quote / order / join invoice.
                 'requester', d.requester, 'urgency', d.urgency, 'budget_year', d.budget_year,
                 'source', (select jsonb_build_object('id', s.id, 'doc_type', s.doc_type, 'doc_no', s.doc_no)
                              from public.fin_documents s where s.id = d.source_id),
                 'derived', coalesce((select jsonb_agg(jsonb_build_object('id', o.id, 'doc_type', o.doc_type, 'doc_no', o.doc_no,
                                                'status', o.status, 'date', o.date) order by o.created_at)
                                        from public.fin_documents o where o.source_id = d.id), '[]'::jsonb),
                 'next_kinds', to_jsonb(public.fin__next_kinds(d.doc_type)),
                 'join', (select jsonb_build_object('id', j.id, 'doc_no', j.doc_no) from public.fin_documents j where j.id = d.join_id),
                 'joined', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'doc_no', i.doc_no, 'date', i.date,
                                               'due_date', i.due_date, 'status', i.status, 'total', i.total,
                                               'balance_due', i.balance_due, 'memo', i.memo, 'reference', i.reference)
                                               order by i.due_date, i.doc_no)
                                       from public.fin_documents i where i.join_id = d.id), '[]'::jsonb),
                 'attachments', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'file_name', a.file_name,
                                                   'mime_type', a.mime_type, 'size_bytes', a.size_bytes) order by a.created_at)
                                            from public.fin_attachments a where a.owner_type = 'document' and a.owner_id = d.id), '[]'::jsonb))
          from public.fin_documents d
          left join public.fin_contacts c on c.id = d.contact_id
          left join public.fin_accounts ca on ca.id = d.cash_account_id
          left join public.fin_accounts ta on ta.id = d.to_account_id
         where d.id = ($1->>'id')::uuid"),
    read("documents.stats", "select public.fin_document_stats(string_to_array($1->>'types', ','))"),
    // The categories (first line's account) the documents of these types use, for the filter.
    read("documents.categories", "
        select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name, 'documents', x.n)
                                  order by a.name, a.code), '[]'::jsonb)
          from (select fl.account_id, count(*) as n
                  from public.fin_documents d
                  cross join lateral (select l.account_id from public.fin_document_lines l
                                       where l.document_id = d.id order by l.line_no limit 1) fl
                 where d.doc_type = any (string_to_array($1->>'types', ','))
                 group by fl.account_id) x
          join public.fin_accounts a on a.id = x.account_id"),
    // Jurnal's sales list: typed-in invoices and every channel order, one list.
    read("sales.invoices", "select public.fin_sales_invoices($1)"),
    read("documents.open", "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'id', d.id, 'doc_type', d.doc_type, 'doc_no', d.doc_no, 'date', d.date, 'due_date', d.due_date,
                 'total', d.total, 'balance_due', d.balance_due, 'contact_id', d.contact_id, 'contact_name', c.name)
                 order by d.due_date, d.doc_no), '[]'::jsonb)
          from public.fin_documents d
          left join public.fin_contacts c on c.id = d.contact_id
         where d.status in ('open', 'partial') and d.cash_account_id is null
           and case $1->>'direction' when 'in' then d.doc_type = 'sales_invoice'
                                     else d.doc_type in ('purchase_invoice', 'expense') end
           and (nullif($1->>'contact_id', '') is null or d.contact_id = ($1->>'contact_id')::uuid)"),
    // A new document made from another (an invoice from an order) closes that one.
    write("document.save", &[], "
        select to_jsonb(public.fin_link_source(public.fin_save_document($1),
                 case when nullif($1->>'id', '') is null then nullif($1->>'source_id', '')::uuid end))"),
    write("purchase_doc.save", &[], "select to_jsonb(public.fin_save_purchase_doc($1))"),
    write("join_invoice.save", &[], "select to_jsonb(public.fin_save_join_invoice($1))"),
    // Open purchase invoices of a vendor that a join invoice may take (and those it holds).
    read("documents.joinable", "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'id', d.id, 'doc_no', d.doc_no, 'date', d.date, 'due_date', d.due_date, 'status', d.status,
                 'total', d.total, 'balance_due', d.balance_due, 'memo', d.memo, 'reference', d.reference,
                 'join_id', d.join_id) order by d.due_date, d.doc_no), '[]'::jsonb)
          from public.fin_documents d
         where d.doc_type = 'purchase_invoice' and d.contact_id = nullif($1->>'contact_id', '')::uuid
           and ((d.status in ('open', 'partial') and d.join_id is null)
                or (nullif($1->>'join_id', '') is not null and d.join_id = ($1->>'join_id')::uuid))"),
    write("document.void", &[], done!("public.fin_void_document(($1->>'id')::uuid, coalesce($1->>'reason', ''))")),
    write("payment.save", &[], "select to_jsonb(public.fin_save_payment($1))"),
    write("payment.void", &[], done!("public.fin_void_payment(($1->>'id')::uuid, coalesce($1->>'reason', ''))")),

    /* ------------------------------------------------- omnichannel & payouts */
    read("channels.list", "select public.fin_channel_balances()"),
    write("channel.save", &[Tag::Channels], done!("public.fin_save_channel($1)")),
    read("orders.list", "select public.fin_channel_orders($1)"),
    read("orders.get", "select public.fin_channel_order($1->>'channel', $1->>'id')"),
    // Auto-creates products and customer contacts for new SKUs and buyers.
    write("sync.run", &[Tag::Products, Tag::Contacts], "
        select public.fin_sync_channel_sales(coalesce(nullif($1->>'limit', '')::int, 250))"),
    write("recost.run", &[], "
        select public.fin_recost_channel_sales(nullif($1->>'from', '')::date, ($1->>'started_at')::timestamptz,
                 coalesce(nullif($1->>'limit', '')::int, 250))"),
    read("settlements.list", "
        with f as (
          select s.id, s.settle_no, s.channel, c.name as channel_name, s.date, s.gross_amount, s.fee_total,
                 s.net_amount, s.reference, s.status, a.name as cash_account_name,
                 (select count(*) from public.fin_order_postings op where op.settlement_id = s.id) as orders
            from public.fin_settlements s
            join public.fin_channels c on c.channel = s.channel
            join public.fin_accounts a on a.id = s.cash_account_id
           where (coalesce($1->>'channel', '') = '' or s.channel = $1->>'channel')
             and (nullif($1->>'from', '') is null or s.date >= ($1->>'from')::date)
             and (nullif($1->>'to', '') is null or s.date <= ($1->>'to')::date)
        )
        select jsonb_build_object(
                 'total', (select count(*) from f),
                 'net', (select coalesce(sum(net_amount), 0) from f where status = 'posted'),
                 'fees', (select coalesce(sum(fee_total), 0) from f where status = 'posted'),
                 'rows', coalesce((
                   select jsonb_agg(to_jsonb(x))
                     from (select * from f order by date desc, settle_no desc
                            limit least(coalesce(nullif($1->>'limit', '')::int, 50), 500)
                           offset coalesce(nullif($1->>'offset', '')::int, 0)) x), '[]'::jsonb))"),
    read("settlements.get", "
        select jsonb_build_object(
                 'id', s.id, 'settle_no', s.settle_no, 'channel', s.channel, 'channel_name', c.name, 'date', s.date,
                 'cash_account_id', s.cash_account_id, 'cash_account_name', a.code || ' ' || a.name,
                 'gross_amount', s.gross_amount, 'fee_total', s.fee_total, 'net_amount', s.net_amount,
                 'period_from', s.period_from, 'period_to', s.period_to, 'reference', s.reference, 'memo', s.memo,
                 'status', s.status, 'void_reason', s.void_reason, 'created_at', s.created_at,
                 'fees', coalesce((
                   select jsonb_agg(jsonb_build_object(
                            'account_id', f.account_id, 'account_name', fa.code || ' ' || fa.name,
                            'description', f.description, 'amount', f.amount) order by f.id)
                     from public.fin_settlement_fees f join public.fin_accounts fa on fa.id = f.account_id
                    where f.settlement_id = s.id), '[]'::jsonb),
                 'orders', (select jsonb_build_object('count', count(*), 'gross', coalesce(sum(op.gross), 0))
                              from public.fin_order_postings op where op.settlement_id = s.id),
                 'journal', public.fin_journal_entry(s.journal_entry_id))
          from public.fin_settlements s
          join public.fin_channels c on c.channel = s.channel
          join public.fin_accounts a on a.id = s.cash_account_id
         where s.id = ($1->>'id')::uuid"),
    write("settlement.save", &[], "select to_jsonb(public.fin_save_settlement($1))"),
    write("settlement.void", &[], done!("public.fin_void_settlement(($1->>'id')::uuid, coalesce($1->>'reason', ''))")),

    /* ---------------------------------------------------------- fixed assets */
    read("assets.register", "
        select jsonb_build_object(
                 'assets', coalesce((select jsonb_agg(to_jsonb(r) order by r.asset_no) from public.fin_fixed_asset_register() r), '[]'::jsonb),
                 'runs', coalesce((
                   select jsonb_agg(to_jsonb(x) order by x.period desc)
                     from (select d.period, count(*) as assets, sum(d.amount) as amount, min(d.entry_id::text) as entry_id
                             from public.fin_depreciations d group by d.period) x), '[]'::jsonb))"),
    // Jurnal's "Pending assets": purchases booked to a fixed-asset account that no
    // registered asset matches yet (same account, date and cost).
    read("assets.pending", "
        select coalesce(jsonb_agg(to_jsonb(x) order by x.date desc, x.doc_no desc), '[]'::jsonb)
          from (select d.id as document_id, d.doc_type, d.doc_no, d.date, l.line_no,
                       coalesce(nullif(l.description, ''), p.name, a.name) as name,
                       l.amount as cost, l.account_id, a.code as account_code, a.name as account_name
                  from public.fin_document_lines l
                  join public.fin_documents d on d.id = l.document_id and d.status <> 'void'
                  join public.fin_accounts a on a.id = l.account_id and a.category = 'fixed_asset'
                  left join public.fin_products p on p.id = l.product_id
                 where d.doc_type in ('purchase_invoice', 'expense', 'spend_money')
                   and not exists (select 1 from public.fin_fixed_assets f
                                    where f.asset_account_id = l.account_id and f.acquired_date = d.date
                                      and f.cost = l.amount)) x"),
    write("asset.save", &[], "select to_jsonb(public.fin_save_fixed_asset($1))"),
    write("asset.status", &[], done!(
        "public.fin_set_fixed_asset_status(($1->>'id')::uuid, $1->>'status', nullif($1->>'date', '')::date)")),
    write("asset.delete", &[], done!("public.fin_delete_fixed_asset(($1->>'id')::uuid)")),
    write("depreciation.run", &[], "select public.fin_run_depreciation(($1->>'period')::date)"),
    write("depreciation.void", &[], done!("public.fin_void_depreciation(($1->>'period')::date)")),

    /* -------------------------------------------------------- reconciliation */
    read("recon.workspace", "
        select public.fin_reconciliation_workspace(($1->>'account_id')::uuid, ($1->>'statement_date')::date)"),
    read("recon.list", "
        select coalesce(jsonb_agg(jsonb_build_object(
                 'id', r.id, 'statement_date', r.statement_date, 'statement_balance', r.statement_balance,
                 'note', r.note, 'created_at', r.created_at,
                 'lines', (select count(*) from public.fin_journal_lines l where l.reconciliation_id = r.id))
                 order by r.statement_date desc), '[]'::jsonb)
          from public.fin_reconciliations r where r.account_id = ($1->>'account_id')::uuid"),
    write("recon.save", &[], "select to_jsonb(public.fin_save_reconciliation($1))"),
    write("recon.delete", &[], done!("public.fin_delete_reconciliation(($1->>'id')::uuid)")),
];

/// Looks an operation up by name.
///
/// # Arguments
///
/// * `name` - Operation name from the request path.
///
/// # Returns
///
/// The operation, or `None` when no operation has that name.
pub fn find(name: &str) -> Option<&'static Op> {
    static INDEX: OnceLock<HashMap<&'static str, &'static Op>> = OnceLock::new();
    INDEX
        .get_or_init(|| OPS.iter().map(|op| (op.name, op)).collect())
        .get(name)
        .copied()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Two operations with one name would make the second unreachable.
    #[test]
    fn names_are_unique() {
        let mut names: Vec<_> = OPS.iter().map(|op| op.name).collect();
        names.sort_unstable();
        let total = names.len();
        names.dedup();
        assert_eq!(names.len(), total, "duplicate operation name");
    }

    /// The cache metadata must be consistent with the kind of operation.
    #[test]
    fn writes_are_never_cached_and_reads_never_invalidate() {
        for op in OPS {
            if op.write {
                assert!(op.cache.is_empty(), "{} is a write and must not be cached", op.name);
            } else {
                assert!(
                    op.invalidates.is_empty(),
                    "{} is a read and must not invalidate",
                    op.name
                );
            }
        }
    }

    /// Statements run with an empty `search_path` and as exactly one statement.
    #[test]
    fn every_statement_is_a_single_select_of_public_objects() {
        for op in OPS {
            let sql = op.sql.trim();
            assert!(
                sql.starts_with("select") || sql.starts_with("with"),
                "{} must be one query",
                op.name
            );
            assert!(!sql.contains(';'), "{} must be a single statement", op.name);
            // search_path is empty inside fin__api: every relation must be schema-qualified.
            for word in ["from fin_", "join fin_", " fin_save", " fin_void"] {
                assert!(
                    !sql.contains(word),
                    "{} references an unqualified object ({word})",
                    op.name
                );
            }
        }
    }

    /// No statement may discard a call's value: the planner would skip the call (see `done!`).
    #[test]
    fn no_statement_tests_a_call_only_for_nullness() {
        for op in OPS {
            assert!(
                !op.sql.contains("is null) is not null"),
                "{} would be constant-folded",
                op.name
            );
            if op.sql.contains("'ok', true") {
                assert!(
                    op.sql.contains("'result', (public."),
                    "{} must use its call's value",
                    op.name
                );
            }
        }
    }

    /// Figures must never be cached: this pins down the full list of cached operations.
    #[test]
    fn cached_reads_are_master_data_only() {
        let cached: Vec<_> = OPS.iter().filter(|op| !op.cache.is_empty()).map(|op| op.name).collect();
        assert_eq!(
            cached,
            [
                "accounts.options",
                "links.list",
                "contacts.options",
                "products.options",
                "taxes.list",
                "settings.get"
            ]
        );
    }
}
