create extension if not exists pg_cron;
alter table public.hi_settings add column test_schedule_enabled boolean not null default false;
create table public.hi_worker_runs(id uuid primary key default gen_random_uuid(), started_at timestamptz not null default now(), claimed integer not null default 0, completed integer not null default 0, recovered integer not null default 0);
alter table public.hi_worker_runs enable row level security;
revoke all on public.hi_worker_runs from public,anon,authenticated;
grant select,insert on public.hi_worker_runs to service_role;
create function public.hi_scheduled_test_tick() returns integer language plpgsql security invoker set search_path='' as $$
declare j record; n integer:=0; c integer:=0; r integer:=0;
begin
if not exists(select 1 from public.hi_settings where id and not paused and test_schedule_enabled) then return 0; end if;
if not pg_try_advisory_xact_lock(81420819) then return 0; end if;
r:=public.hi_recover_test_service();
for j in select * from public.hi_claim_test_service(10) loop
c:=c+1;
if public.hi_finish_test_service(j.job_id,j.token) then n:=n+1; end if;
end loop;
insert into public.hi_worker_runs(claimed,completed,recovered) values(c,n,r);
return n;
end $$;
revoke all on function public.hi_scheduled_test_tick() from public,anon,authenticated;
grant execute on function public.hi_scheduled_test_tick() to service_role;
select cron.schedule('highindex-test-worker','*/5 * * * *','select public.hi_scheduled_test_tick();');