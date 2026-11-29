create table public.hi_budget_reservations(id uuid primary key default gen_random_uuid(),job_id uuid references public.hi_jobs(id),request_ref text not null unique,amount_micros bigint not null check(amount_micros>0),state text not null default 'reserved' check(state in ('reserved','settled','released')),created_at timestamptz not null default now());
create table public.hi_evidence(id uuid primary key default gen_random_uuid(),job_id uuid not null references public.hi_jobs(id),provider text not null,verdict text not null check(verdict in ('indexed','not_indexed','unknown','discovered')),observed_at timestamptz not null default now(),reference text,unique(job_id,provider,observed_at));
create table public.hi_email_outbox(id uuid primary key default gen_random_uuid(),user_id uuid not null references auth.users(id),event_ref text not null unique,template text not null check(template in ('submission_received','results_ready','purchase_receipt')),state text not null default 'pending' check(state in ('pending','sending','sent','failed')),attempts integer not null default 0,created_at timestamptz not null default now());
alter table public.hi_budget_reservations enable row level security;
alter table public.hi_evidence enable row level security;
alter table public.hi_email_outbox enable row level security;
revoke all on public.hi_budget_reservations,public.hi_evidence,public.hi_email_outbox from public,anon,authenticated;
grant select,insert,update on public.hi_budget_reservations,public.hi_email_outbox to service_role;
grant select,insert on public.hi_evidence to service_role;
create function public.hi_reserve_ai_service(p_ref text,p_job uuid,p_amount bigint) returns boolean language plpgsql security invoker set search_path='' as $$
declare cap bigint; spent bigint; held bigint;
begin
if p_amount is null or p_amount<=0 or p_amount>100000000 or coalesce(length(p_ref),0) not between 1 and 200 then return false; end if;
select daily_ai_budget_cents::bigint*10000 into cap from public.hi_settings where id and not paused for update;
if not found then return false; end if;
if not exists(select 1 from public.hi_jobs where id=p_job and mode='live' and status='processing') then return false; end if;
select coalesce(sum(cost_micros),0) into spent from public.hi_cost_events where provider='OpenAI' and created_at>=date_trunc('day',now(),'UTC');
select coalesce(sum(amount_micros),0) into held from public.hi_budget_reservations where state='reserved';
if spent+held+p_amount>cap then return false; end if;
insert into public.hi_budget_reservations(job_id,request_ref,amount_micros) values(p_job,p_ref,p_amount) on conflict(request_ref) do nothing;
return found;
end $$;
revoke all on function public.hi_reserve_ai_service(text,uuid,bigint) from public,anon,authenticated;
grant execute on function public.hi_reserve_ai_service(text,uuid,bigint) to service_role;