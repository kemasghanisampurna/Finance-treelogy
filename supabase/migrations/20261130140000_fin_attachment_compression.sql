-- =============================================================================
-- Treelogy Finance · 27 · Attachments up to 20 MB, kept compressed
-- -----------------------------------------------------------------------------
-- Files may be up to 20 MB as picked. Before upload the browser shrinks them
-- without visible loss (photos to high-quality WebP, PDFs restructured, Office
-- and ZIP files re-deflated at the highest level); the API then stores each one
-- zstd-compressed when that saves at least 5%, and serves it decompressed.
-- size_bytes is the file as uploaded; stored_bytes what storage holds.
-- =============================================================================

alter table public.fin_attachments
  drop constraint fin_attachments_size_bytes_check,
  add constraint fin_attachments_size_bytes_check check (size_bytes between 1 and 20971520),
  add column encoding     text not null default '' check (encoding in ('', 'zstd')),
  add column stored_bytes bigint,
  add column original_name text not null default '',
  add column original_bytes bigint;

do $storage$
begin
  if to_regclass('storage.buckets') is null then
    return;
  end if;
  update storage.buckets
     set file_size_limit = 20971520,
         allowed_mime_types = array[
           'application/pdf', 'image/jpeg', 'image/png', 'image/webp', 'application/zip', 'application/x-zip-compressed',
           'application/vnd.ms-excel', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
           'application/msword', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', 'text/csv',
           'application/zstd']
   where id = 'fin-attachments';
end;
$storage$;

create or replace function public.fin_add_attachment(p jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_type text := public.fin__text(p, 'owner_type');
  v_owner uuid := public.fin__uuid(p, 'owner_id');
  v_id uuid;
begin
  perform public.fin__require('owner', 'admin', 'accountant');
  if (select count(*) from public.fin_attachments where owner_type = v_type and owner_id = v_owner) >= 5 then
    raise exception 'A transaction can have at most 5 attachments.';
  end if;
  insert into public.fin_attachments (owner_type, owner_id, path, file_name, mime_type, size_bytes, created_by,
                                      encoding, stored_bytes, original_name, original_bytes)
  values (v_type, v_owner, public.fin__text(p, 'path'), left(btrim(public.fin__text(p, 'file_name')), 200),
          coalesce(nullif(public.fin__text(p, 'mime_type'), ''), 'application/octet-stream'),
          public.fin__num(p, 'size_bytes')::bigint, (select auth.uid()),
          coalesce(public.fin__text(p, 'encoding'), ''), nullif(public.fin__num(p, 'stored_bytes'), 0)::bigint,
          left(coalesce(public.fin__text(p, 'original_name'), ''), 200), nullif(public.fin__num(p, 'original_bytes'), 0)::bigint)
  returning id into v_id;
  perform public.fin__log('create', 'attachment', v_id::text, 'Attach ' || public.fin__text(p, 'file_name'), null);
  return v_id;
end;
$$;
