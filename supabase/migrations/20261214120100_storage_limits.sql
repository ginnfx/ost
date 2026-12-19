-- Bound what one account can store: the state document and the cover bucket.
-- NOT VALID leaves existing rows alone; every new write is still checked.
alter table public.osttracker_state
    drop constraint if exists osttracker_state_payload_size;
alter table public.osttracker_state
    add constraint osttracker_state_payload_size
    check (octet_length(payload::text) <= 10485760) not valid;

-- A policy on storage.objects cannot query storage.objects itself, so the
-- count lives in a definer function outside the API-exposed schemas.
create schema if not exists osttracker_private;
revoke all on schema osttracker_private from public, anon;
grant usage on schema osttracker_private to authenticated;

-- An existing name always passes: upsert checks the insert policy too.
create or replace function osttracker_private.osttracker_cover_quota_allows(p_name text)
returns boolean
language sql
security definer
set search_path = ''
as $$
    select exists (
            select 1 from storage.objects o
             where o.bucket_id = 'osttracker-covers' and o.name = p_name
               and (storage.foldername(o.name))[1] = (select auth.uid())::text)
        or (
            select count(*) < 2000
                   and coalesce(sum((o.metadata ->> 'size')::bigint), 0) < 524288000
              from storage.objects o
             where o.bucket_id = 'osttracker-covers'
               and (storage.foldername(o.name))[1] = (select auth.uid())::text)
$$;

revoke all on function osttracker_private.osttracker_cover_quota_allows(text) from public, anon;
grant execute on function osttracker_private.osttracker_cover_quota_allows(text) to authenticated;

drop policy if exists "Upload own OSTTracker covers" on storage.objects;
create policy "Upload own OSTTracker covers"
    on storage.objects for insert to authenticated
    with check (
        bucket_id = 'osttracker-covers'
        and (storage.foldername(name))[1] = (select auth.uid())::text
        and osttracker_private.osttracker_cover_quota_allows(name)
    );
