create or replace function public.hi_recover_test_service() returns integer language plpgsql security invoker set search_path='' as $$
declare n integer;
begin
with recovered as (update public.hi_jobs set status=case when attempts>=3 then 'failed' else 'queued' end,detail='Test worker lease expired; no external action performed.',next_attempt_at=now()+interval '5 minutes',lease_token=null,lease_until=null,updated_at=now() where mode='test' and status='processing' and lease_until<now() returning id), logged as (insert into public.hi_worker_events(job_id,event) select id,'lease_expired' from recovered returning id) select count(*) into n from logged;return n;
end $$;
create table public.hi_inspection_targets(hostname text primary key, enabled boolean not null default false,created_at timestamptz not null default now());
alter table public.hi_inspection_targets enable row level security;
revoke all on public.hi_inspection_targets from public,anon,authenticated;
grant select,insert,update on public.hi_inspection_targets to service_role;
insert into public.hi_inspection_targets(hostname) values('usaweed.org'),('www.usaweed.org');
grant select on public.hi_inspections to authenticated;
create policy hi_inspections_own on public.hi_inspections for select to authenticated using (exists(select 1 from public.hi_jobs j where j.id=job_id and j.user_id=(select auth.uid())));