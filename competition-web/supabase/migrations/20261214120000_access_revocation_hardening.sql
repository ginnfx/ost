-- Host access revocation and follow-up hardening. Apply before deploying the
-- web app that calls these functions.
begin;

-- X1: an invite can only be looked up or redeemed while the round takes joins.
create or replace function private.lookup_invite(p_token_digest bytea)
returns table(invite_id uuid, email text, auth_user_id uuid, competition_id uuid, expires_at timestamptz, redeemed_at timestamptz, revoked_at timestamptz)
language sql stable security definer set search_path=''
as $$
  select i.id,i.email,i.auth_user_id,i.competition_id,i.expires_at,i.redeemed_at,i.revoked_at
  from private.invites i join private.competitions c on c.id=i.competition_id
  where i.token_digest=p_token_digest and c.status='submissions_open'
    and (c.submission_deadline is null or c.submission_deadline>now())
$$;
revoke all on function private.lookup_invite(bytea) from public,anon,authenticated;
grant execute on function private.lookup_invite(bytea) to ost_web_app;

create or replace function private.register_invite_passkey(
  p_invite_id uuid,p_user_id uuid,p_participant_nickname text,p_credential_id text,p_public_key bytea,p_sign_count bigint,p_transports text[],p_device_type text,p_backed_up boolean,p_nickname text
) returns void language plpgsql security definer set search_path=''
as $$ declare invite_user uuid; competition uuid; begin
  select i.auth_user_id,i.competition_id into invite_user,competition from private.invites i
  where i.id=p_invite_id and i.redeemed_at is null and i.revoked_at is null and i.expires_at>now()
  for update;
  if invite_user is null or invite_user<>p_user_id or length(trim(p_participant_nickname)) not between 1 and 40 then raise exception 'Resource unavailable' using errcode='P0002'; end if;
  -- Share lock so the round cannot be locked underneath a join.
  perform 1 from private.competitions c where c.id=competition and c.status='submissions_open'
    and (c.submission_deadline is null or c.submission_deadline>now()) for share;
  if not found then raise exception 'Resource unavailable' using errcode='P0002'; end if;
  insert into private.participants(competition_id,user_id,nickname) values(competition,p_user_id,trim(p_participant_nickname));
  insert into private.passkey_credentials(credential_id,user_id,public_key,sign_count,transports,device_type,backed_up,nickname)
  values(p_credential_id,p_user_id,p_public_key,p_sign_count,coalesce(p_transports,'{}'),p_device_type,p_backed_up,left(p_nickname,60));
  update private.invites set redeemed_at=now(),redeemed_by=p_user_id where id=p_invite_id;
end $$;
revoke all on function private.register_invite_passkey(uuid,uuid,text,text,bytea,bigint,text[],text,boolean,text) from public,anon,authenticated;
grant execute on function private.register_invite_passkey(uuid,uuid,text,text,bytea,bigint,text[],text,boolean,text) to ost_web_app;

create or replace function private.host_list_open_invites(p_competition_id uuid)
returns table(invite_id uuid,created_at timestamptz,expires_at timestamptz)
language plpgsql stable security definer set search_path=''
as $$ begin
  perform private.require_platform_host();
  return query select i.id,i.created_at,i.expires_at from private.invites i
    where i.competition_id=p_competition_id and i.redeemed_at is null
      and i.revoked_at is null and i.expires_at>now()
    order by i.created_at;
end $$;
revoke all on function private.host_list_open_invites(uuid) from public,anon,authenticated;
grant execute on function private.host_list_open_invites(uuid) to ost_web_app;

create or replace function private.host_revoke_invite(p_competition_id uuid,p_invite_id uuid)
returns void language plpgsql security definer set search_path=''
as $$ begin
  perform private.require_platform_host();
  update private.invites set revoked_at=now()
    where id=p_invite_id and competition_id=p_competition_id and redeemed_at is null and revoked_at is null;
  if not found then raise exception 'Resource unavailable' using errcode='P0002'; end if;
  insert into private.host_audit_log(competition_id,actor_user_id,event_type,target_id)
  values(p_competition_id,auth.uid(),'invite_revoked',p_invite_id);
end $$;
revoke all on function private.host_revoke_invite(uuid,uuid) from public,anon,authenticated;
grant execute on function private.host_revoke_invite(uuid,uuid) to ost_web_app;

-- Withdrawal keeps the record (scoring already ignores a withdrawn rater) and
-- takes unplayed entries out of the round. Entries already in listening stay.
create or replace function private.host_withdraw_participant(p_competition_id uuid,p_participant_id uuid)
returns void language plpgsql security definer set search_path=''
as $$ declare state private.competition_status; target uuid; begin
  perform private.require_platform_host();
  select c.status into state from private.competitions c where c.id=p_competition_id for update;
  update private.participants set withdrawn_at=now()
    where id=p_participant_id and competition_id=p_competition_id and withdrawn_at is null
      and user_id<>auth.uid()
    returning user_id into target;
  if target is null then raise exception 'Resource unavailable' using errcode='P0002'; end if;
  update private.invites set revoked_at=coalesce(revoked_at,now())
    where competition_id=p_competition_id and auth_user_id=target;
  -- Uploads first: this waits for a worker result that is being recorded, so
  -- the submissions update below sees it.
  update private.submission_uploads set status='failed',error_code='participant_withdrawn',updated_at=now()
    where competition_id=p_competition_id and participant_id=p_participant_id and status in ('uploading','processing');
  if state in ('draft','submissions_open','submissions_locked') then
    update private.submissions set status='withdrawn',version=version+1,updated_at=now()
      where competition_id=p_competition_id and participant_id=p_participant_id;
  end if;
  if not exists(select 1 from private.participants p where p.user_id=target and p.withdrawn_at is null) then
    delete from auth.sessions where user_id=target;
    delete from private.native_authorization_codes where user_id=target;
  end if;
  insert into private.host_audit_log(competition_id,actor_user_id,event_type,target_id)
  values(p_competition_id,auth.uid(),'participant_withdrawn',p_participant_id);
end $$;
revoke all on function private.host_withdraw_participant(uuid,uuid) from public,anon,authenticated;
grant execute on function private.host_withdraw_participant(uuid,uuid) to ost_web_app;

-- A withdrawn participant frees their place in the ten-person group.
create or replace function private.create_invite(p_competition_id uuid,p_email text,p_token_digest bytea,p_expires_at timestamptz,p_actor uuid,p_auth_user_id uuid)
returns uuid language plpgsql security definer set search_path=''
as $$ declare result uuid; begin
  perform private.require_platform_host();
  perform 1 from private.competitions c where c.id=p_competition_id and c.status='submissions_open'
    and (c.submission_deadline is null or c.submission_deadline>now()) for update;
  if not found then raise exception 'Resource unavailable' using errcode='P0002'; end if;
  if p_actor is distinct from auth.uid()
    or not exists(select 1 from auth.users u where u.id=p_auth_user_id and lower(u.email)=lower(p_email))
    or (select count(*) from private.participants p where p.competition_id=p_competition_id and p.withdrawn_at is null)
       + (select count(*) from private.invites i where i.competition_id=p_competition_id
          and i.redeemed_at is null and i.revoked_at is null and i.expires_at>now())>=10 then
    raise exception 'Resource unavailable' using errcode='P0002';
  end if;
  insert into private.invites(competition_id,email,token_digest,expires_at,created_by,auth_user_id)
  values(p_competition_id,lower(p_email),p_token_digest,p_expires_at,p_actor,p_auth_user_id) returning id into result;
  insert into private.host_audit_log(competition_id,actor_user_id,event_type,details)
  values(p_competition_id,p_actor,'invite_created',jsonb_build_object('invite_id',result));
  return result;
end $$;
revoke all on function private.create_invite(uuid,text,bytea,timestamptz,uuid,uuid) from public,anon,authenticated;
grant execute on function private.create_invite(uuid,text,bytea,timestamptz,uuid,uuid) to ost_web_app;

create or replace function private.host_list_trials()
returns table(competition_id uuid,name text,status private.competition_status,created_at timestamptz,
              submission_deadline timestamptz,rating_deadline timestamptz,participant_count bigint)
language plpgsql stable security definer set search_path=''
as $$ begin
  perform private.require_platform_host();
  return query select c.id,c.name,c.status,c.created_at,c.submission_deadline,c.rating_deadline,
    (select count(*) from private.participants p where p.competition_id=c.id and p.withdrawn_at is null)
  from private.competitions c where c.is_trial order by c.created_at desc;
end $$;
revoke all on function private.host_list_trials() from public,anon,authenticated;
grant execute on function private.host_list_trials() to ost_web_app;

-- X2: a signed-in caller may only change the job for their own upload. The
-- signature-verified worker callback runs without a user.
create or replace function private.media_worker_fail(p_upload_id uuid,p_error_code text,p_task_attempt integer)
returns void language plpgsql security definer set search_path=''
as $$ begin
  if auth.uid() is not null and not exists(
    select 1 from private.submission_uploads u join private.participants p on p.id=u.participant_id
    where u.id=p_upload_id and p.user_id=auth.uid()) then
    raise exception 'Resource unavailable' using errcode='P0002';
  end if;
  if exists(select 1 from private.media_worker_jobs j where j.upload_id=p_upload_id and j.state in ('complete','failed')) then
    return;
  end if;
  update private.submission_uploads set status='failed',error_code=left(p_error_code,48),updated_at=now()
  where id=p_upload_id and status='processing';
  if not found and not exists(select 1 from private.submission_uploads where id=p_upload_id and status='failed') then
    raise exception 'Resource unavailable' using errcode='P0002';
  end if;
  insert into private.media_worker_jobs(upload_id,state,attempt_count,error_code)
  values(p_upload_id,'failed',greatest(p_task_attempt+1,1),left(p_error_code,48))
  on conflict(upload_id) do update set state='failed',attempt_count=greatest(private.media_worker_jobs.attempt_count,p_task_attempt+1),error_code=left(p_error_code,48),updated_at=now();
end $$;
revoke all on function private.media_worker_fail(uuid,text,integer) from public,anon,authenticated;
grant execute on function private.media_worker_fail(uuid,text,integer) to ost_web_app;

create or replace function private.media_worker_queued(p_upload_id uuid)
returns integer language plpgsql security definer set search_path=''
as $$ declare attempt_no integer; begin
  if not exists(
    select 1 from private.submission_uploads u join private.participants p on p.id=u.participant_id
    where u.id=p_upload_id and u.status='processing' and p.user_id=auth.uid()) then
    raise exception 'Resource unavailable' using errcode='P0002';
  end if;
  insert into private.media_worker_jobs(upload_id,state,attempt_count,error_code)
  values(p_upload_id,'queued',1,null)
  on conflict(upload_id) do update set state='queued',attempt_count=private.media_worker_jobs.attempt_count+1,error_code=null,updated_at=now()
  returning attempt_count into attempt_no;
  return attempt_no;
end $$;
revoke all on function private.media_worker_queued(uuid) from public,anon,authenticated;
grant execute on function private.media_worker_queued(uuid) to ost_web_app;

-- X9: a job already processing is dispatched again only once it has stalled
-- past the Cloud Tasks dispatch deadline.
create or replace function private.begin_submission_processing(p_upload_id uuid)
returns table(upload_id uuid,competition_id uuid,participant_id uuid,storage_key text,upload_bytes bigint,
               claimed_seconds numeric,min_clip_seconds numeric,max_clip_seconds numeric,
               max_upload_bytes bigint,normalize_loudness boolean)
language plpgsql security definer set search_path=''
as $$ begin
  return query
  update private.submission_uploads u set status='processing',error_code=null,updated_at=now()
  from private.competitions c,private.participants p
  where u.id=p_upload_id and u.competition_id=c.id and u.participant_id=p.id
    and p.user_id=auth.uid() and p.withdrawn_at is null and c.status='submissions_open'
    and (u.status in ('uploading','failed')
      or (u.status='processing' and u.updated_at<now()-interval '30 minutes'))
  returning u.id,u.competition_id,u.participant_id,u.original_storage_key,u.original_bytes,u.claimed_seconds,
    (c.settings->>'min_clip_seconds')::numeric,(c.settings->>'max_clip_seconds')::numeric,
    least((c.settings->>'max_upload_bytes')::bigint,524288000),coalesce((c.settings->>'loudness_normalization')::boolean,false);
  if not found then raise exception 'Resource unavailable' using errcode='P0002'; end if;
  -- A retry must not be ignored because the previous attempt is marked failed.
  update private.media_worker_jobs j set state='queued',error_code=null,updated_at=now()
    where j.upload_id=p_upload_id;
end $$;
revoke all on function private.begin_submission_processing(uuid) from public,anon,authenticated;
grant execute on function private.begin_submission_processing(uuid) to ost_web_app;

-- X8: who submitted what is visible to the host only before listening starts.
create or replace function private.list_host_submission_reviews()
returns table(submission_id uuid,competition_id uuid,round_name text,nickname text,slot smallint,
              franchise text,anilist_id bigint,ost_title text,original_seconds numeric,audio_seconds numeric,
              original_key text,audio_key text,status private.submission_status,
              duplicate_count bigint,history_reuse_count bigint)
language plpgsql stable security definer set search_path=''
as $$ begin
  perform private.require_platform_host();
  return query select s.id,s.competition_id,c.name,p.nickname,s.slot,s.franchise,s.anilist_id,s.ost_title,
    s.original_seconds,s.audio_seconds,s.original_storage_key,s.audio_storage_key,s.status,
    (select count(*) from private.submissions d where d.competition_id=s.competition_id
      and lower(d.franchise)=lower(s.franchise) and lower(d.ost_title)=lower(s.ost_title)),
    (select count(*) from private.submissions d join private.participants prior on prior.id=d.participant_id
      join private.competitions prior_round on prior_round.id=d.competition_id and not prior_round.is_trial
      where prior.user_id=p.user_id and d.competition_id<>s.competition_id
        and lower(d.franchise)=lower(s.franchise) and lower(d.ost_title)=lower(s.ost_title))
  from private.submissions s join private.competitions c on c.id=s.competition_id
    join private.participants p on p.id=s.participant_id
  where s.status in ('needs_review','awaiting_confirmation','confirmed')
    and c.status in ('draft','submissions_open','submissions_locked')
  order by s.created_at;
end $$;
revoke all on function private.list_host_submission_reviews() from public,anon,authenticated;
grant execute on function private.list_host_submission_reviews() to ost_web_app;

create or replace function private.host_list_media_failures()
returns table(upload_id uuid,competition_id uuid,round_name text,nickname text,slot smallint,ost_title text,error_code text,attempt_count integer,updated_at timestamptz)
language plpgsql stable security definer set search_path=''
as $$ begin
  perform private.require_platform_host();
  return query select u.id,u.competition_id,c.name,p.nickname,u.slot,u.ost_title,u.error_code,
    coalesce(j.attempt_count,0),u.updated_at
  from private.submission_uploads u join private.competitions c on c.id=u.competition_id
  join private.participants p on p.id=u.participant_id left join private.media_worker_jobs j on j.upload_id=u.id
  where u.status='failed' and p.withdrawn_at is null
    and c.status in ('draft','submissions_open','submissions_locked')
  order by u.updated_at desc;
end $$;
revoke all on function private.host_list_media_failures() from public,anon,authenticated;
grant execute on function private.host_list_media_failures() to ost_web_app;

-- X10: bind a native sign-in code to a PKCE challenge. The new arguments
-- default to null so callers deployed before this migration keep working.
alter table private.native_authorization_codes
  add column code_challenge bytea check (code_challenge is null or octet_length(code_challenge)=32);

drop function private.create_native_authorization_code(bytea,timestamptz);
create function private.create_native_authorization_code(p_digest bytea,p_expires_at timestamptz,p_challenge bytea default null)
returns void language plpgsql security definer set search_path=''
as $$ begin
  delete from private.native_authorization_codes
  where expires_at<now() or consumed_at<now()-interval '1 hour';
  if auth.uid() is null or octet_length(p_digest)<>32 or p_expires_at<=now()
    or p_expires_at>now()+interval '2 minutes'
    or not exists(select 1 from private.participants p join private.competitions c on c.id=p.competition_id
      where p.user_id=auth.uid() and p.withdrawn_at is null and c.status<>'archived') then
    raise exception 'Resource unavailable' using errcode='P0002';
  end if;
  insert into private.native_authorization_codes(code_digest,user_id,expires_at,code_challenge)
  values(p_digest,auth.uid(),p_expires_at,p_challenge);
end $$;
revoke all on function private.create_native_authorization_code(bytea,timestamptz,bytea) from public,anon,authenticated;
grant execute on function private.create_native_authorization_code(bytea,timestamptz,bytea) to ost_web_app;

drop function private.consume_native_authorization_code(bytea);
create function private.consume_native_authorization_code(p_digest bytea,p_verifier_digest bytea default null)
returns uuid language plpgsql security definer set search_path=''
as $$ declare result uuid; begin
  update private.native_authorization_codes set consumed_at=now()
  where code_digest=p_digest and consumed_at is null and expires_at>now()
    and (code_challenge is null or code_challenge=p_verifier_digest)
  returning user_id into result;
  if result is null then raise exception 'Resource unavailable' using errcode='P0002'; end if;
  return result;
end $$;
revoke all on function private.consume_native_authorization_code(bytea,bytea) from public,anon,authenticated;
grant execute on function private.consume_native_authorization_code(bytea,bytea) to ost_web_app;

commit;
