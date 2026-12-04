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

-- Public read: guests can view ratings, reviews and attachments.
drop policy if exists sanmaryna_reviews_read on public.sanmaryna_reviews;
create policy sanmaryna_reviews_read on public.sanmaryna_reviews
  for select to anon, authenticated using (true);

-- Any signed-in user may create their own review.
drop policy if exists sanmaryna_reviews_insert on public.sanmaryna_reviews;
create policy sanmaryna_reviews_insert on public.sanmaryna_reviews
  for insert to authenticated with check (user_id = auth.uid());

-- Review author, card owner, or admin may edit/delete a review.
drop policy if exists sanmaryna_reviews_update on public.sanmaryna_reviews;
create policy sanmaryna_reviews_update on public.sanmaryna_reviews
  for update to authenticated
  using (
    user_id = auth.uid()
    or private.is_admin()
    or exists (
      select 1 from public.sanmaryna_places p
      where p.id = sanmaryna_reviews.place_id
        and p.source = 'user' and p.owner_id = auth.uid()
    )
  )
  with check (
    user_id = auth.uid()
    or private.is_admin()
    or exists (
      select 1 from public.sanmaryna_places p
      where p.id = sanmaryna_reviews.place_id
        and p.source = 'user' and p.owner_id = auth.uid()
    )
  );
drop policy if exists sanmaryna_reviews_delete on public.sanmaryna_reviews;
create policy sanmaryna_reviews_delete on public.sanmaryna_reviews
  for delete to authenticated using (
    user_id = auth.uid()
    or private.is_admin()
    or exists (
      select 1 from public.sanmaryna_places p
      where p.id = sanmaryna_reviews.place_id
        and p.source = 'user' and p.owner_id = auth.uid()
    )
  );

-- Everyone may read ratings. Users may set/update their own rating;
-- card owner/admin may also moderate ratings for their card.
drop policy if exists sanmaryna_ratings_read on public.sanmaryna_ratings;
create policy sanmaryna_ratings_read on public.sanmaryna_ratings
  for select to anon, authenticated using (true);
drop policy if exists sanmaryna_ratings_insert on public.sanmaryna_ratings;
create policy sanmaryna_ratings_insert on public.sanmaryna_ratings
  for insert to authenticated with check (user_id = auth.uid());
drop policy if exists sanmaryna_ratings_update on public.sanmaryna_ratings;
create policy sanmaryna_ratings_update on public.sanmaryna_ratings
  for update to authenticated
  using (
    user_id = auth.uid()
    or private.is_admin()
    or exists (
      select 1 from public.sanmaryna_places p
      where p.id = sanmaryna_ratings.place_id
        and p.source = 'user' and p.owner_id = auth.uid()
    )
  )
  with check (
    user_id = auth.uid()
    or private.is_admin()
    or exists (
      select 1 from public.sanmaryna_places p
      where p.id = sanmaryna_ratings.place_id
        and p.source = 'user' and p.owner_id = auth.uid()
    )
  );
drop policy if exists sanmaryna_ratings_delete on public.sanmaryna_ratings;
create policy sanmaryna_ratings_delete on public.sanmaryna_ratings
  for delete to authenticated using (
    user_id = auth.uid()
    or private.is_admin()
    or exists (
      select 1 from public.sanmaryna_places p
      where p.id = sanmaryna_ratings.place_id
        and p.source = 'user' and p.owner_id = auth.uid()
    )
  );

-- Review media follows the same author / card-owner / admin permissions.
drop policy if exists sanmaryna_review_media_read on public.sanmaryna_review_media;
create policy sanmaryna_review_media_read on public.sanmaryna_review_media
  for select to anon, authenticated using (true);
drop policy if exists sanmaryna_review_media_insert on public.sanmaryna_review_media;
create policy sanmaryna_review_media_insert on public.sanmaryna_review_media
  for insert to authenticated with check (
    user_id = auth.uid()
    and exists (
      select 1 from public.sanmaryna_reviews r
      where r.id = sanmaryna_review_media.review_id
        and r.place_id = sanmaryna_review_media.place_id
        and (
          r.user_id = auth.uid()
          or private.is_admin()
          or exists (
            select 1 from public.sanmaryna_places p
            where p.id = r.place_id
              and p.source = 'user' and p.owner_id = auth.uid()
          )
        )
    )
  );
drop policy if exists sanmaryna_review_media_update on public.sanmaryna_review_media;
create policy sanmaryna_review_media_update on public.sanmaryna_review_media
  for update to authenticated
  using (
    user_id = auth.uid()
    or private.is_admin()
    or exists (
      select 1 from public.sanmaryna_places p
      where p.id = sanmaryna_review_media.place_id
        and p.source = 'user' and p.owner_id = auth.uid()
    )
  )
  with check (
    user_id = auth.uid()
    or private.is_admin()
    or exists (
      select 1 from public.sanmaryna_places p
      where p.id = sanmaryna_review_media.place_id
        and p.source = 'user' and p.owner_id = auth.uid()
    )
  );
drop policy if exists sanmaryna_review_media_delete on public.sanmaryna_review_media;
create policy sanmaryna_review_media_delete on public.sanmaryna_review_media
  for delete to authenticated using (
    user_id = auth.uid()
    or private.is_admin()
    or exists (
      select 1 from public.sanmaryna_places p
      where p.id = sanmaryna_review_media.place_id
        and p.source = 'user' and p.owner_id = auth.uid()
    )
  );

-- Storage upload is allowed only for a review the user owns, or when the
-- uploader owns the parent card / is an administrator.
drop policy if exists sanmaryna_review_storage_insert on storage.objects;
create policy sanmaryna_review_storage_insert on storage.objects
  for insert to authenticated with check (
    bucket_id = 'sanmaryna-media'
    and (storage.foldername(name))[1] = 'reviews'
    and exists (
      select 1 from public.sanmaryna_reviews r
      where r.place_id = (storage.foldername(name))[2]
        and (
          r.user_id = auth.uid()
          or private.is_admin()
          or exists (
            select 1 from public.sanmaryna_places p
            where p.id = r.place_id
              and p.source = 'user' and p.owner_id = auth.uid()
          )
        )
    )
  );

-- Replace/delete an object only when its media row belongs to the user,
-- or the user owns the parent card / is an administrator.
drop policy if exists sanmaryna_review_storage_update on storage.objects;
create policy sanmaryna_review_storage_update on storage.objects
  for update to authenticated
  using (
    bucket_id = 'sanmaryna-media'
    and (storage.foldername(name))[1] = 'reviews'
    and exists (
      select 1 from public.sanmaryna_review_media m
      where m.storage_path = storage.objects.name
        and (
          m.user_id = auth.uid()
          or private.is_admin()
          or exists (
            select 1 from public.sanmaryna_places p
            where p.id = m.place_id
              and p.source = 'user' and p.owner_id = auth.uid()
          )
        )
    )
  )
  with check (
    bucket_id = 'sanmaryna-media'
    and (storage.foldername(name))[1] = 'reviews'
  );
drop policy if exists sanmaryna_review_storage_delete on storage.objects;
create policy sanmaryna_review_storage_delete on storage.objects
  for delete to authenticated using (
    bucket_id = 'sanmaryna-media'
    and (storage.foldername(name))[1] = 'reviews'
    and exists (
      select 1 from public.sanmaryna_review_media m
      where m.storage_path = storage.objects.name
        and (
          m.user_id = auth.uid()
          or private.is_admin()
          or exists (
            select 1 from public.sanmaryna_places p
            where p.id = m.place_id
              and p.source = 'user' and p.owner_id = auth.uid()
          )
        )
    )
  );

grant select on public.sanmaryna_reviews, public.sanmaryna_ratings, public.sanmaryna_review_media to anon, authenticated;
grant insert, update, delete on public.sanmaryna_reviews, public.sanmaryna_ratings, public.sanmaryna_review_media to authenticated;
