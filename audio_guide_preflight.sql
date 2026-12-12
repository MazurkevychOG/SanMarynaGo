-- SanMarynaGO Audio Guide — READ-ONLY preflight checks
-- Run this BEFORE audio_guide_schema.sql in Supabase SQL Editor.
-- This file does not create, update, or delete anything.

-- 1. Admin authorization function and required privileges.
select
  to_regprocedure('private.is_admin()') is not null as is_admin_function_exists,
  case
    when to_regprocedure('private.is_admin()') is not null
    then pg_get_functiondef(to_regprocedure('private.is_admin()'))
    else null
  end as is_admin_function_definition,
  coalesce(has_schema_privilege('authenticated', 'private', 'USAGE'), false)
    as authenticated_can_use_private_schema,
  case
    when to_regprocedure('private.is_admin()') is not null
    then has_function_privilege('authenticated', to_regprocedure('private.is_admin()'), 'EXECUTE')
    else false
  end as authenticated_can_execute_is_admin;

-- 2. Admin role table exists and number of configured administrators.
select
  to_regclass('public.admin_roles') is not null as admin_roles_table_exists,
  case
    when to_regclass('public.admin_roles') is not null
    then (select count(*) from public.admin_roles)
    else null
  end as configured_admin_count;

-- 3. Check whether the proposed audio-guide tables already exist and whether RLS is enabled.
select
  expected.table_name,
  c.oid is not null as exists,
  coalesce(c.relrowsecurity, false) as rls_enabled,
  coalesce(c.relforcerowsecurity, false) as rls_forced
from (values
  ('audio_guide_place_settings'),
  ('audio_guide_points'),
  ('audio_guide_content')
) as expected(table_name)
left join pg_class c
  on c.oid = to_regclass('public.' || expected.table_name)
order by expected.table_name;

-- 4. Existing policies with audio-guide names, plus current Storage policies
-- that mention the proposed bucket or audio-guide prefix.
select
  schemaname,
  tablename,
  policyname,
  roles,
  cmd,
  qual,
  with_check
from pg_policies
where policyname like 'audio_guide_%'
   or (
     schemaname = 'storage'
     and tablename = 'objects'
     and (
       coalesce(qual, '') ilike '%sanmaryna-audio%'
       or coalesce(with_check, '') ilike '%sanmaryna-audio%'
       or coalesce(qual, '') ilike '%audio-guide/%'
       or coalesce(with_check, '') ilike '%audio-guide/%'
     )
   )
order by schemaname, tablename, policyname;

-- 5. Dedicated bucket state (if it already exists).
select
  id,
  name,
  public,
  file_size_limit,
  allowed_mime_types
from storage.buckets
where id = 'sanmaryna-audio';

-- 6. Confirm the parent table and its ID column exist for the proposed foreign keys.
select
  to_regclass('public.sanmaryna_places') is not null as sanmaryna_places_exists,
  exists (
    select 1
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'sanmaryna_places'
      and column_name = 'id'
      and data_type = 'text'
  ) as sanmaryna_places_id_is_text;

-- All statements above are read-only. Review the results before applying
-- audio_guide_schema.sql, especially function/schema privileges and any
-- pre-existing bucket or policies.
