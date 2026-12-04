-- SanMarynaGO shared reviews, ratings and review media
-- Run once in Supabase SQL Editor. Uses existing private.is_admin() and sanmaryna-media bucket.

create table if not exists public.sanmaryna_reviews (
  id uuid primary key default gen_random_uuid(),
  place_id text not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  author_name text not null default 'User',
  body text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists sanmaryna_reviews_place_created_idx on public.sanmaryna_reviews(place_id, created_at desc);

create table if not exists public.sanmaryna_ratings (
  id uuid primary key default gen_random_uuid(),
  place_id text not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  rating smallint not null check (rating between 1 and 5),
  updated_at timestamptz not null default now(),
  constraint sanmaryna_ratings_one_per_user unique(place_id, user_id)
);
create index if not exists sanmaryna_ratings_place_idx on public.sanmaryna_ratings(place_id);

create table if not exists public.sanmaryna_review_media (
  id uuid primary key default gen_random_uuid(),
  review_id uuid not null references public.sanmaryna_reviews(id) on delete cascade,
  place_id text not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  storage_path text not null unique,
  media_type text not null,
  created_at timestamptz not null default now()
);
create index if not exists sanmaryna_review_media_review_idx on public.sanmaryna_review_media(review_id, created_at);

alter table public.sanmaryna_reviews enable row level security;
alter table public.sanmaryna_ratings enable row level security;
alter table public.sanmaryna_review_media enable row level security;

drop policy if exists sanmaryna_reviews_read on public.sanmaryna_reviews;
create policy sanmaryna_reviews_read on public.sanmaryna_reviews for select to anon, authenticated using (true);
drop policy if exists sanmaryna_reviews_insert on public.sanmaryna_reviews;
create policy sanmaryna_reviews_insert on public.sanmaryna_reviews for insert to authenticated with check (user_id = auth.uid());
drop policy if exists sanmaryna_reviews_update on public.sanmaryna_reviews;
create policy sanmaryna_reviews_update on public.sanmaryna_reviews for update to authenticated using (true) with check (true);
drop policy if exists sanmaryna_reviews_delete on public.sanmaryna_reviews;
create policy sanmaryna_reviews_delete on public.sanmaryna_reviews for delete to authenticated using (user_id = auth.uid() or private.is_admin());

drop policy if exists sanmaryna_ratings_read on public.sanmaryna_ratings;
create policy sanmaryna_ratings_read on public.sanmaryna_ratings for select to anon, authenticated using (true);
drop policy if exists sanmaryna_ratings_insert on public.sanmaryna_ratings;
create policy sanmaryna_ratings_insert on public.sanmaryna_ratings for insert to authenticated with check (user_id = auth.uid());
drop policy if exists sanmaryna_ratings_update on public.sanmaryna_ratings;
create policy sanmaryna_ratings_update on public.sanmaryna_ratings for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists sanmaryna_ratings_delete on public.sanmaryna_ratings;
create policy sanmaryna_ratings_delete on public.sanmaryna_ratings for delete to authenticated using (user_id = auth.uid() or private.is_admin());

drop policy if exists sanmaryna_review_media_read on public.sanmaryna_review_media;
create policy sanmaryna_review_media_read on public.sanmaryna_review_media for select to anon, authenticated using (true);
drop policy if exists sanmaryna_review_media_insert on public.sanmaryna_review_media;
create policy sanmaryna_review_media_insert on public.sanmaryna_review_media for insert to authenticated with check (user_id = auth.uid());
drop policy if exists sanmaryna_review_media_update on public.sanmaryna_review_media;
create policy sanmaryna_review_media_update on public.sanmaryna_review_media for update to authenticated using (true) with check (true);
drop policy if exists sanmaryna_review_media_delete on public.sanmaryna_review_media;
create policy sanmaryna_review_media_delete on public.sanmaryna_review_media for delete to authenticated using (user_id = auth.uid() or private.is_admin());

-- Dedicated reviews/ folder in the existing public bucket; existing cards/ rules are untouched.
drop policy if exists sanmaryna_review_storage_insert on storage.objects;
create policy sanmaryna_review_storage_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'sanmaryna-media' and (storage.foldername(name))[1] = 'reviews');
drop policy if exists sanmaryna_review_storage_update on storage.objects;
create policy sanmaryna_review_storage_update on storage.objects for update to authenticated
  using (bucket_id = 'sanmaryna-media' and (storage.foldername(name))[1] = 'reviews')
  with check (bucket_id = 'sanmaryna-media' and (storage.foldername(name))[1] = 'reviews');
drop policy if exists sanmaryna_review_storage_delete on storage.objects;
create policy sanmaryna_review_storage_delete on storage.objects for delete to authenticated
  using (bucket_id = 'sanmaryna-media' and (storage.foldername(name))[1] = 'reviews'
    and (exists (select 1 from public.sanmaryna_review_media m
                 where m.storage_path = name and (m.user_id = auth.uid() or private.is_admin()))
         or private.is_admin()));

grant select on public.sanmaryna_reviews, public.sanmaryna_ratings, public.sanmaryna_review_media to anon, authenticated;
grant insert, update, delete on public.sanmaryna_reviews, public.sanmaryna_ratings, public.sanmaryna_review_media to authenticated;
