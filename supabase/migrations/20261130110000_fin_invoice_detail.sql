-- =============================================================================
-- Treelogy Finance · 24 · Invoices and journal entries as Jurnal keeps them
-- -----------------------------------------------------------------------------
-- * An invoice carries what Jurnal's invoice page shows: a message to the
--   contact (besides the internal memo), the payment term's name, the purchase
--   order it came from, and each line's unit. A payment records its method
--   (bank transfer, cash ...).
-- * A journal entry may take its own transaction number (Jurnal's "[Auto]" or
--   one typed in) and tags, as Jurnal's journal entry form does.
-- =============================================================================

alter table public.fin_documents
  add column message   text not null default '',
  add column term_name text not null default '',
  add column order_no  text not null default '';

alter table public.fin_document_lines
  add column unit text not null default '';

alter table public.fin_payments
  add column method text not null default '';

create table public.fin_journal_tags (
  entry_id uuid not null references public.fin_journal_entries (id) on delete cascade,
  tag_id   uuid not null references public.fin_tags (id),
  primary key (entry_id, tag_id)
);
create index fin_journal_tags_tag_idx on public.fin_journal_tags (tag_id);
alter table public.fin_journal_tags enable row level security;
revoke all on table public.fin_journal_tags from anon, authenticated;
grant select on table public.fin_journal_tags to authenticated;
create policy fin_journal_tags_member_read on public.fin_journal_tags
  for select to authenticated using ((select public.fin_is_member()));

create or replace function public.fin_save_journal(p jsonb)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_id     uuid := public.fin__uuid(p, 'id');
  v_source text;
  v_status text;
  v_new    boolean := v_id is null;
  v_no     text := nullif(btrim(public.fin__text(p, 'entry_no')), '');
  v_tags   uuid[];
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if not v_new then
    select source, status into v_source, v_status from public.fin_journal_entries where id = v_id;
    if not found then
      raise exception 'Journal entry not found.';
    end if;
    if v_source <> 'manual' then
      raise exception 'This journal entry was created automatically from another transaction. Edit the source transaction instead.';
    end if;
    if v_status = 'void' then
      raise exception 'A void journal entry cannot be edited.';
    end if;
  end if;
  if v_no is not null then
    if length(v_no) > 60 then
      raise exception 'The transaction number is too long (60 characters at most).';
    end if;
    if exists (select 1 from public.fin_journal_entries where entry_no = v_no and id is distinct from v_id) then
      raise exception 'Transaction number % is already used.', v_no;
    end if;
  end if;

  v_id := public.fin__write_entry(v_id, public.fin__date(p, 'date'), public.fin__text(p, 'memo'),
                                  'manual', null, null, p -> 'lines');
  if v_no is not null then
    update public.fin_journal_entries set entry_no = v_no where id = v_id and entry_no <> v_no;
  end if;

  -- Tags: the set sent replaces the one kept, when one is sent.
  if p ? 'tag_ids' then
    select coalesce(array_agg(distinct t.id), '{}') into v_tags
      from jsonb_array_elements_text(coalesce(p -> 'tag_ids', '[]'::jsonb)) x
      join public.fin_tags t on t.id = x.value::uuid;
    delete from public.fin_journal_tags where entry_id = v_id and tag_id <> all (v_tags);
    insert into public.fin_journal_tags (entry_id, tag_id) select v_id, unnest(v_tags) on conflict do nothing;
  end if;

  perform public.fin__log(case when v_new then 'create' else 'update' end, 'journal', v_id::text,
    'Journal entry ' || (select entry_no from public.fin_journal_entries where id = v_id), p);
  return v_id;
end;
$function$;

create or replace function public.fin_journal_entry(p_id uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'id', e.id, 'entry_no', e.entry_no, 'date', e.date, 'memo', e.memo, 'source', e.source,
    'source_id', e.source_id, 'source_ref', e.source_ref, 'status', e.status, 'total', e.total,
    'created_at', e.created_at, 'void_reason', e.void_reason, 'voided_at', e.voided_at,
    'created_by_name', (select coalesce(nullif(m.full_name, ''), m.email) from public.fin_members m where m.user_id = e.created_by),
    'document', (select jsonb_build_object('id', d.id, 'doc_type', d.doc_type, 'doc_no', d.doc_no)
                   from public.fin_documents d where d.journal_entry_id = e.id limit 1),
    'tags', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by lower(t.name))
                        from public.fin_journal_tags jt join public.fin_tags t on t.id = jt.tag_id
                       where jt.entry_id = e.id), '[]'::jsonb),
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
