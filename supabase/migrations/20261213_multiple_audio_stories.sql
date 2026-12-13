-- Allow multiple automatic short stories for one audio point and language.
-- Existing full/manual recordings remain supported.
do $$
declare c record;
begin
  for c in
    select con.conname
    from pg_constraint con
    where con.conrelid = 'public.audio_guide_content'::regclass
      and con.contype = 'u'
      and cardinality(con.conkey) = 3
      and (
        select count(*)
        from unnest(con.conkey) as k(attnum)
        join pg_attribute a on a.attrelid = con.conrelid and a.attnum = k.attnum
        where a.attname in ('point_id','language','audio_type')
      ) = 3
  loop
    execute format('alter table public.audio_guide_content drop constraint %I', c.conname);
  end loop;
end $$;

do $$
declare r record;
begin
  for r in
    select ns.nspname as schema_name, idx.relname as index_name
    from pg_index i
    join pg_class tbl on tbl.oid = i.indrelid
    join pg_namespace ns on ns.oid = tbl.relnamespace
    join pg_class idx on idx.oid = i.indexrelid
    where tbl.oid = 'public.audio_guide_content'::regclass
      and i.indisunique
      and not i.indisprimary
      and i.indnkeyatts = 3
      and (
        select count(*)
        from unnest(i.indkey) as k(attnum)
        join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.attnum
        where a.attname in ('point_id','language','audio_type')
      ) = 3
  loop
    execute format('drop index if exists %I.%I', r.schema_name, r.index_name);
  end loop;
end $$;

create index if not exists audio_guide_content_point_language_type_idx
  on public.audio_guide_content (point_id, language, audio_type);
