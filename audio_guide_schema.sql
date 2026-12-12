-- SanMarynaGO Audio Guide schema — point-based model
-- REVIEW ONLY: do not run until this migration has been reviewed and approved.
-- Creates independent GPS listening points under existing parent places.
-- Does not modify sanmaryna_places, sanmaryna-media, or their existing policies.
--
-- Admin management:
--   private.is_admin() is the only authorization boundary for metadata and Storage writes.
-- Visitor playback:
--   public visitors can read only enabled points/assets under enabled parent guides.
--   sanmaryna-audio is private; use Storage download or signed URLs, never getPublicUrl().
--
-- Upload/publish:
--   1. Admin creates point and disabled metadata.
--   2. Admin uploads audio to the exact storage_path.
--   3. Admin enables each asset, point, then parent guide when ready.
--
-- Point deletion:
--   Remove Storage objects first; then delete metadata/point.
--   Database cascades cannot delete Storage objects.

begin;

-- 1. Create a dedicated private audio bucket without changing an existing bucket's settings.
insert into storage.buckets (
  id, name, public, file_size_limit, allowed_mime_types
)
values (
  'sanmaryna-audio',
  'sanmaryna-audio',
  false,
  52428800,
  array[
    'audio/mpeg', 'audio/mp4', 'audio/aac', 'audio/ogg',
    'audio/webm', 'audio/wav', 'audio/x-wav', 'audio/mp4a-latm'
  ]
)
on conflict (id) do nothing;

-- If the bucket already existed with incompatible settings, stop rather than silently
-- changing it. Review and adjust manually before rerunning.
do $$
declare
  v_public boolean;
  v_limit bigint;
begin
  select public, file_size_limit
    into v_public, v_limit
  from storage.buckets
  where id = 'sanmaryna-audio';

  if not found then
    raise exception 'sanmaryna-audio bucket was not created';
  end if;

  if v_public is distinct from false then
    raise exception 'sanmaryna-audio exists but is not private; review bucket settings';
  end if;

  if v_limit is null or v_limit < 52428800 then
    raise exception 'sanmaryna-audio file size limit is below 50 MiB; review bucket settings';
  end if;
end;
$$;

-- 2. Parent-place master settings.
create table if not exists public.audio_guide_place_settings (
  place_id text primary key
    references public.sanmaryna_places(id) on delete cascade,
  enabled boolean not null default false,
  min_accuracy_m integer not null default 30
    check (min_accuracy_m between 5 and 200),
  updated_at timestamptz not null default now()
);

-- 3. Independent GPS points. A point is not a sanmaryna_places catalogue card.
create table if not exists public.audio_guide_points (
  id uuid primary key default gen_random_uuid(),
  place_id text not null
    references public.sanmaryna_places(id) on delete cascade,
  name text not null
    check (length(trim(name)) between 1 and 160),
  description text,
  latitude double precision not null
    check (latitude between -90 and 90),
  longitude double precision not null
    check (longitude between -180 and 180),
  trigger_radius_m integer not null default 30
    check (trigger_radius_m between 10 and 500),
  sort_order integer not null default 0,
  enabled boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists audio_guide_points_place_enabled_idx
  on public.audio_guide_points (place_id, enabled);

-- 4. Short/full audio assets attached to a point, not to the parent place.
create table if not exists public.audio_guide_content (
  id uuid primary key default gen_random_uuid(),
  point_id uuid not null
    references public.audio_guide_points(id) on delete cascade,
  language text not null
    check (language ~ '^[a-z]{2,3}(-[A-Z]{2})?$'),
  audio_type text not null
    check (audio_type in ('short', 'full')),
  storage_path text not null unique
    check (storage_path like 'audio-guide/%'),
  mime_type text not null
    check (mime_type in (
      'audio/mpeg', 'audio/mp4', 'audio/aac', 'audio/ogg',
      'audio/webm', 'audio/wav', 'audio/x-wav', 'audio/mp4a-latm'
    )),
  duration_seconds integer
    check (duration_seconds is null or duration_seconds > 0),
  enabled boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (point_id, language, audio_type)
);

create index if not exists audio_guide_content_point_enabled_idx
  on public.audio_guide_content (point_id, enabled);

-- 5. RLS.
alter table public.audio_guide_place_settings enable row level security;
alter table public.audio_guide_points enable row level security;
alter table public.audio_guide_content enable row level security;

-- Parent settings: visitors can read enabled parent guides; admins can read drafts.
drop policy if exists audio_guide_settings_anon_read
  on public.audio_guide_place_settings;
create policy audio_guide_settings_anon_read
  on public.audio_guide_place_settings
  for select to anon
  using (enabled = true);

drop policy if exists audio_guide_settings_authenticated_read
  on public.audio_guide_place_settings;
create policy audio_guide_settings_authenticated_read
  on public.audio_guide_place_settings
  for select to authenticated
  using (enabled = true or (select private.is_admin()));

drop policy if exists audio_guide_settings_admin_insert
  on public.audio_guide_place_settings;
create policy audio_guide_settings_admin_insert
  on public.audio_guide_place_settings
  for insert to authenticated
  with check ((select private.is_admin()));

drop policy if exists audio_guide_settings_admin_update
  on public.audio_guide_place_settings;
create policy audio_guide_settings_admin_update
  on public.audio_guide_place_settings
  for update to authenticated
  using ((select private.is_admin()))
  with check ((select private.is_admin()));

drop policy if exists audio_guide_settings_admin_delete
  on public.audio_guide_place_settings;
create policy audio_guide_settings_admin_delete
  on public.audio_guide_place_settings
  for delete to authenticated
  using ((select private.is_admin()));

-- Points: visible only when both the point and its parent guide are enabled.
drop policy if exists audio_guide_points_anon_read
  on public.audio_guide_points;
create policy audio_guide_points_anon_read
  on public.audio_guide_points
  for select to anon
  using (
    enabled = true
    and exists (
      select 1
      from public.audio_guide_place_settings s
      where s.place_id = audio_guide_points.place_id
        and s.enabled = true
    )
  );

drop policy if exists audio_guide_points_authenticated_read
  on public.audio_guide_points;
create policy audio_guide_points_authenticated_read
  on public.audio_guide_points
  for select to authenticated
  using (
    (
      enabled = true
      and exists (
        select 1
        from public.audio_guide_place_settings s
        where s.place_id = audio_guide_points.place_id
          and s.enabled = true
      )
    )
    or (select private.is_admin())
  );

drop policy if exists audio_guide_points_admin_insert
  on public.audio_guide_points;
create policy audio_guide_points_admin_insert
  on public.audio_guide_points
  for insert to authenticated
  with check ((select private.is_admin()));

drop policy if exists audio_guide_points_admin_update
  on public.audio_guide_points;
create policy audio_guide_points_admin_update
  on public.audio_guide_points
  for update to authenticated
  using ((select private.is_admin()))
  with check ((select private.is_admin()));

drop policy if exists audio_guide_points_admin_delete
  on public.audio_guide_points;
create policy audio_guide_points_admin_delete
  on public.audio_guide_points
  for delete to authenticated
  using ((select private.is_admin()));

-- Audio metadata: only enabled assets of enabled points under enabled parent guides.
drop policy if exists audio_guide_content_anon_read
  on public.audio_guide_content;
create policy audio_guide_content_anon_read
  on public.audio_guide_content
  for select to anon
  using (
    enabled = true
    and exists (
      select 1
      from public.audio_guide_points p
      join public.audio_guide_place_settings s on s.place_id = p.place_id
      where p.id = audio_guide_content.point_id
        and p.enabled = true
        and s.enabled = true
    )
  );

drop policy if exists audio_guide_content_authenticated_read
  on public.audio_guide_content;
create policy audio_guide_content_authenticated_read
  on public.audio_guide_content
  for select to authenticated
  using (
    (
      enabled = true
      and exists (
        select 1
        from public.audio_guide_points p
        join public.audio_guide_place_settings s on s.place_id = p.place_id
        where p.id = audio_guide_content.point_id
          and p.enabled = true
          and s.enabled = true
      )
    )
    or (select private.is_admin())
  );

drop policy if exists audio_guide_content_admin_insert
  on public.audio_guide_content;
create policy audio_guide_content_admin_insert
  on public.audio_guide_content
  for insert to authenticated
  with check ((select private.is_admin()));

drop policy if exists audio_guide_content_admin_update
  on public.audio_guide_content;
create policy audio_guide_content_admin_update
  on public.audio_guide_content
  for update to authenticated
  using ((select private.is_admin()))
  with check ((select private.is_admin()));

drop policy if exists audio_guide_content_admin_delete
  on public.audio_guide_content;
create policy audio_guide_content_admin_delete
  on public.audio_guide_content
  for delete to authenticated
  using ((select private.is_admin()));

grant select on public.audio_guide_place_settings to anon, authenticated;
grant select on public.audio_guide_points to anon, authenticated;
grant select on public.audio_guide_content to anon, authenticated;
grant insert, update, delete on public.audio_guide_place_settings to authenticated;
grant insert, update, delete on public.audio_guide_points to authenticated;
grant insert, update, delete on public.audio_guide_content to authenticated;

-- 6. Storage object access is limited to the dedicated bucket and audio-guide/ prefix.
-- Public reads are authorized only when the matching point, asset and parent guide are enabled.
drop policy if exists audio_guide_objects_anon_read on storage.objects;
create policy audio_guide_objects_anon_read
  on storage.objects
  for select to anon
  using (
    bucket_id = 'sanmaryna-audio'
    and name like 'audio-guide/%'
    and exists (
      select 1
      from public.audio_guide_content c
      join public.audio_guide_points p on p.id = c.point_id
      join public.audio_guide_place_settings s on s.place_id = p.place_id
      where c.storage_path = storage.objects.name
        and c.enabled = true
        and p.enabled = true
        and s.enabled = true
    )
  );

drop policy if exists audio_guide_objects_authenticated_read on storage.objects;
create policy audio_guide_objects_authenticated_read
  on storage.objects
  for select to authenticated
  using (
    bucket_id = 'sanmaryna-audio'
    and name like 'audio-guide/%'
    and (
      exists (
        select 1
        from public.audio_guide_content c
        join public.audio_guide_points p on p.id = c.point_id
        join public.audio_guide_place_settings s on s.place_id = p.place_id
        where c.storage_path = storage.objects.name
          and c.enabled = true
          and p.enabled = true
          and s.enabled = true
      )
      or (select private.is_admin())
    )
  );

drop policy if exists audio_guide_objects_admin_insert on storage.objects;
create policy audio_guide_objects_admin_insert
  on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'sanmaryna-audio'
    and name like 'audio-guide/%'
    and (select private.is_admin())
  );

drop policy if exists audio_guide_objects_admin_update on storage.objects;
create policy audio_guide_objects_admin_update
  on storage.objects
  for update to authenticated
  using (
    bucket_id = 'sanmaryna-audio'
    and name like 'audio-guide/%'
    and (select private.is_admin())
  )
  with check (
    bucket_id = 'sanmaryna-audio'
    and name like 'audio-guide/%'
    and (select private.is_admin())
  );

drop policy if exists audio_guide_objects_admin_delete on storage.objects;
create policy audio_guide_objects_admin_delete
  on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'sanmaryna-audio'
    and name like 'audio-guide/%'
    and (select private.is_admin())
  );

commit;

-- Verification after an explicitly approved migration:
-- 1. Confirm the three tables exist and RLS is enabled.
-- 2. Confirm the bucket is private and has the intended MIME/size settings.
-- 3. Test anonymous reads of published points/assets.
-- 4. Test admin CRUD and confirm a normal authenticated user is denied.
-- 5. Confirm existing sanmaryna-media uploads, reviews, maps and card sync are unchanged.
--
-- Object path:
-- audio-guide/<parent-place-id>/<point-uuid>/<language>/<short-or-full>.<extension>
-- Example:
-- audio-guide/vlore/00000000-0000-0000-0000-000000000000/uk/short.mp3
