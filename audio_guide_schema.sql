-- SanMarynaGO Audio Guide schema
-- Review this migration before running it in Supabase SQL Editor.
-- It is designed to keep the existing sanmaryna-media bucket and its policies untouched.
-- Run as a database owner (for example, Supabase SQL Editor).
--
-- Access model:
--   * Anonymous visitors can read only enabled audio metadata/settings and active audio objects.
--   * Authenticated admins (public.admin_roles via private.is_admin()) can manage all audio metadata
--     and upload/update/delete objects under audio-guide/.
--   * Ordinary authenticated users cannot manage audio-guide content.
--
-- Upload order:
--   1. Insert/update metadata with enabled=false.
--   2. Upload the object to sanmaryna-audio at the exact storage_path.
--   3. Set content.enabled=true and the place setting enabled=true to publish.
--
-- IMPORTANT: This script creates a PRIVATE bucket. Playback must use Supabase Storage
-- authenticated/anonymous object requests (or short-lived signed URLs), not public URLs.

begin;

-- 1. Private bucket dedicated to audio. This does not alter sanmaryna-media.
insert into storage.buckets (
  id, name, public, file_size_limit, allowed_mime_types
)
values (
  'sanmaryna-audio',
  'sanmaryna-audio',
  false,
  52428800, -- 50 MiB per audio file; adjust if required after testing
  array[
    'audio/mpeg',
    'audio/mp4',
    'audio/aac',
    'audio/ogg',
    'audio/webm',
    'audio/wav',
    'audio/x-wav',
    'audio/mp4a-latm'
  ]
)
on conflict (id) do update
set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

-- 2. Per-place publication and geofence settings.
create table if not exists public.audio_guide_place_settings (
  place_id text primary key
    references public.sanmaryna_places(id) on delete cascade,
  enabled boolean not null default false,
  trigger_radius_m integer not null default 30
    check (trigger_radius_m between 10 and 500),
  min_accuracy_m integer not null default 30
    check (min_accuracy_m between 5 and 200),
  updated_at timestamptz not null default now()
);

-- 3. Short/full audio assets, one asset per place/language/type.
create table if not exists public.audio_guide_content (
  id uuid primary key default gen_random_uuid(),
  place_id text not null
    references public.sanmaryna_places(id) on delete cascade,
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
  unique (place_id, language, audio_type)
);

create index if not exists audio_guide_content_place_enabled_idx
  on public.audio_guide_content (place_id, enabled);

-- 4. RLS: visitors see only published records; admins can also see drafts.
alter table public.audio_guide_place_settings enable row level security;
alter table public.audio_guide_content enable row level security;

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

drop policy if exists audio_guide_content_anon_read
  on public.audio_guide_content;
create policy audio_guide_content_anon_read
  on public.audio_guide_content
  for select to anon
  using (
    enabled = true
    and exists (
      select 1
      from public.audio_guide_place_settings s
      where s.place_id = audio_guide_content.place_id
        and s.enabled = true
    )
  );

drop policy if exists audio_guide_content_authenticated_read
  on public.audio_guide_content;
create policy audio_guide_content_authenticated_read
  on public.audio_guide_content
  for select to authenticated
  using (
    (enabled = true and exists (
      select 1
      from public.audio_guide_place_settings s
      where s.place_id = audio_guide_content.place_id
        and s.enabled = true
    ))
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
grant select on public.audio_guide_content to anon, authenticated;
grant insert, update, delete on public.audio_guide_place_settings to authenticated;
grant insert, update, delete on public.audio_guide_content to authenticated;

-- 5. Storage object policies for the dedicated private bucket.
--    The prefix restriction prevents these policies from granting access to other folders.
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
      join public.audio_guide_place_settings s
        on s.place_id = c.place_id
      where c.storage_path = storage.objects.name
        and c.enabled = true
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
        join public.audio_guide_place_settings s
          on s.place_id = c.place_id
        where c.storage_path = storage.objects.name
          and c.enabled = true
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

-- After applying, verify:
--   * sanmaryna-audio exists and is private.
--   * the two public tables have RLS enabled.
--   * only an account present in public.admin_roles can mutate audio metadata/objects.
--   * existing sanmaryna-media policies and card/review uploads still work.
--
-- Suggested object path:
--   audio-guide/<place-id>/<language>/<short-or-full>.<extension>
-- Example:
--   audio-guide/vlore-old-town/uk/short.mp3
