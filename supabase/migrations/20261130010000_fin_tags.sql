-- =============================================================================
-- Treelogy Finance · 14 · Tags on transactions
-- -----------------------------------------------------------------------------
-- Mekari Jurnal lets a transaction carry tags, and Treelogy uses them to split
-- the books by place and line of business: "Farm 1", "Farm 2", "Website",
-- "Seeds", "Leaves". A tag is a label on a document (invoice, bill, expense,
-- cash transaction); it does not change a single journal line, so it can be
-- added or removed at any time, also in a closed period.
--
-- Purely additive: two new tables and three functions. Nothing existing changes.
-- =============================================================================
create table public.fin_tags (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (length(btrim(name)) between 1 and 60),
  is_active  boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index fin_tags_name_idx on public.fin_tags (lower(name));

create table public.fin_document_tags (
  document_id uuid not null references public.fin_documents (id) on delete cascade,
  tag_id      uuid not null references public.fin_tags (id),
  primary key (document_id, tag_id)
);
create index fin_document_tags_tag_idx on public.fin_document_tags (tag_id);

-- Members read, nobody writes directly (same as every other fin_ table).
alter table public.fin_tags enable row level security;
alter table public.fin_document_tags enable row level security;
revoke all on table public.fin_tags, public.fin_document_tags from anon, authenticated;
grant select on table public.fin_tags, public.fin_document_tags to authenticated;
create policy fin_tags_member_read on public.fin_tags
  for select to authenticated using ((select public.fin_is_member()));
create policy fin_document_tags_member_read on public.fin_document_tags
  for select to authenticated using ((select public.fin_is_member()));

-- Create or rename a tag, or archive it (is_active = false keeps it on old documents).
create function public.fin_save_tag(p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_id   uuid := public.fin__uuid(p, 'id');
  v_name text := btrim(public.fin__text(p, 'name'));
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if v_name = '' then
    raise exception 'Nama tag wajib diisi.';
  end if;
  if exists (select 1 from public.fin_tags t where lower(t.name) = lower(v_name) and t.id is distinct from v_id) then
    raise exception 'Tag "%" sudah ada.', v_name;
  end if;
  if v_id is null then
    insert into public.fin_tags (name, is_active) values (v_name, public.fin__bool(p, 'is_active', true))
    returning id into v_id;
    perform public.fin__log('create', 'tag', v_id::text, 'Tag baru ' || v_name, null);
  else
    update public.fin_tags set name = v_name, is_active = public.fin__bool(p, 'is_active', true) where id = v_id;
    if not found then
      raise exception 'Tag tidak ditemukan.';
    end if;
    perform public.fin__log('update', 'tag', v_id::text, 'Ubah tag ' || v_name, null);
  end if;
  return v_id;
end;
$$;

-- A tag that no document uses can be deleted; one in use can only be archived.
create function public.fin_delete_tag(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_name text;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if exists (select 1 from public.fin_document_tags where tag_id = p_id) then
    raise exception 'Tag sudah dipakai di transaksi. Arsipkan saja agar tidak muncul di pilihan.';
  end if;
  delete from public.fin_tags where id = p_id returning name into v_name;
  if v_name is null then
    raise exception 'Tag tidak ditemukan.';
  end if;
  perform public.fin__log('delete', 'tag', p_id::text, 'Hapus tag ' || v_name, null);
end;
$$;

-- Replaces the tags of one document with the given set.
create function public.fin_set_document_tags(p_document_id uuid, p_tag_ids uuid[]) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_doc public.fin_documents;
  v_ids uuid[] := coalesce(p_tag_ids, '{}');
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  select * into v_doc from public.fin_documents where id = p_document_id;
  if not found then
    raise exception 'Transaksi tidak ditemukan.';
  end if;
  if exists (select 1 from unnest(v_ids) i where not exists (select 1 from public.fin_tags t where t.id = i)) then
    raise exception 'Tag tidak ditemukan.';
  end if;
  delete from public.fin_document_tags where document_id = p_document_id and tag_id <> all (v_ids);
  insert into public.fin_document_tags (document_id, tag_id)
  select p_document_id, i from unnest(v_ids) i on conflict do nothing;
  perform public.fin__log('update', 'document', p_document_id::text,
    'Tag ' || v_doc.doc_no || ': ' || coalesce((
      select string_agg(t.name, ', ' order by t.name) from public.fin_tags t where t.id = any (v_ids)), '(kosong)'), null);
end;
$$;

revoke all on function public.fin_save_tag(jsonb), public.fin_delete_tag(uuid),
  public.fin_set_document_tags(uuid, uuid[]) from public, anon;
grant execute on function public.fin_save_tag(jsonb), public.fin_delete_tag(uuid),
  public.fin_set_document_tags(uuid, uuid[]) to authenticated, service_role;
