create or replace function public.hi_settle_ai_service(p_ref text,p_actual bigint) returns boolean language plpgsql security invoker set search_path='' as $$
declare r public.hi_budget_reservations%rowtype;
begin
if p_actual is null or p_actual<0 then return false; end if;
perform 1 from public.hi_settings where id for update;
select * into r from public.hi_budget_reservations where request_ref=p_ref and state='reserved' for update;
if not found then return false; end if;
insert into public.hi_cost_events(job_id,provider,external_ref,cost_micros) values(r.job_id,'OpenAI',p_ref,p_actual);
update public.hi_budget_reservations set state='settled' where id=r.id;
if p_actual>r.amount_micros then update public.hi_settings set paused=true where id; end if;
return true;
end $$;
revoke all on function public.hi_settle_ai_service(text,bigint) from public,anon,authenticated;
grant execute on function public.hi_settle_ai_service(text,bigint) to service_role;
create table public.hi_inspections(id uuid primary key default gen_random_uuid(),job_id uuid not null references public.hi_jobs(id),http_status integer,canonical_url text,noindex boolean,findings jsonb not null default '[]',checked_at timestamptz not null default now());
alter table public.hi_inspections enable row level security;
revoke all on public.hi_inspections from public,anon,authenticated;
grant select,insert on public.hi_inspections to service_role;