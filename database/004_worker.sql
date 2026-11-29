alter table public.hi_jobs add column attempts integer not null default 0, add column next_attempt_at timestamptz not null default now(), add column lease_token uuid, add column lease_until timestamptz, add column detail text;
create table public.hi_worker_events(id uuid primary key default gen_random_uuid(), job_id uuid references public.hi_jobs(id), event text not null, created_at timestamptz not null default now());
alter table public.hi_worker_events enable row level security;
revoke all on public.hi_worker_events from public,anon,authenticated;
grant select,insert on public.hi_worker_events to service_role;
create index hi_worker_ready on public.hi_jobs(next_attempt_at,created_at) where status='queued';
create function public.hi_claim_test_service(p_limit integer default 10) returns table(job_id uuid,token uuid) language plpgsql security invoker set search_path='' as $$
declare cap integer; used integer;
begin
select daily_job_limit into cap from public.hi_settings where id=true and paused=false for update;
if not found then return; end if;
select count(*) into used from public.hi_worker_events where event='test_claim' and created_at >= date_trunc('day',now(),'UTC');
return query with picked as (select id from public.hi_jobs where status='queued' and next_attempt_at<=now() and attempts<3 order by created_at for update skip locked limit greatest(0,least(coalesce(p_limit,0),25,cap-used))), claimed as (update public.hi_jobs j set status='processing',attempts=j.attempts+1,lease_token=gen_random_uuid(),lease_until=now()+interval '5 minutes',updated_at=now() from picked where j.id=picked.id returning j.id,j.lease_token), logged as (insert into public.hi_worker_events(job_id,event) select id,'test_claim' from claimed returning job_id) select c.id,c.lease_token from claimed c join logged l on l.job_id=c.id;
end $$;
create function public.hi_finish_test_service(p_job uuid,p_token uuid) returns boolean language plpgsql security invoker set search_path='' as $$
begin
update public.hi_jobs set status='not_verified',detail='Dry run completed; no external discovery or indexing attempted.',lease_token=null,lease_until=null,updated_at=now() where id=p_job and status='processing' and lease_token=p_token and lease_until>now();
if not found then return false; end if;
insert into public.hi_worker_events(job_id,event) values(p_job,'test_complete');return true;
end $$;
create function public.hi_recover_test_service() returns integer language plpgsql security invoker set search_path='' as $$
declare n integer;
begin
with recovered as (update public.hi_jobs set status=case when attempts>=3 then 'failed' else 'queued' end,detail='Test worker lease expired; no external action performed.',next_attempt_at=now()+interval '5 minutes',lease_token=null,lease_until=null,updated_at=now() where status='processing' and lease_until<now() returning id), logged as (insert into public.hi_worker_events(job_id,event) select id,'lease_expired' from recovered returning id) select count(*) into n from logged;return n;
end $$;
revoke all on function public.hi_claim_test_service(integer),public.hi_finish_test_service(uuid,uuid),public.hi_recover_test_service() from public,anon,authenticated;
grant execute on function public.hi_claim_test_service(integer),public.hi_finish_test_service(uuid,uuid),public.hi_recover_test_service() to service_role;