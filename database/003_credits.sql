create function public.hi_submit_service(p_user uuid,p_urls text[]) returns integer language plpgsql security invoker set search_path='' as $$
declare bal integer; u text; jid uuid; n integer:=0;
begin
if p_user is null or coalesce(cardinality(p_urls),0) not between 1 and 100 then raise exception 'Invalid submission'; end if;
select credits into bal from public.hi_accounts where user_id=p_user for update;
if not found then raise exception 'Account missing'; end if;
foreach u in array p_urls loop
if u is null or length(u)>2048 or u !~ '^https?://[^[:space:]]+$' then raise exception 'Invalid URL'; end if;
jid:=null;
insert into public.hi_jobs(user_id,url) values(p_user,u) on conflict(user_id,url) do nothing returning id into jid;
if jid is not null then
if bal<=0 then raise exception 'Insufficient credits'; end if;
bal:=bal-1; n:=n+1;
insert into public.hi_ledger(user_id,delta,reason,job_id) values(p_user,-1,'submission',jid);
end if;
end loop;
update public.hi_accounts set credits=bal where user_id=p_user;
return n;
end $$;
revoke all on function public.hi_submit_service(uuid,text[]) from public,anon,authenticated;
grant execute on function public.hi_submit_service(uuid,text[]) to service_role;
create function public.hi_cancel_service(p_job uuid) returns boolean language plpgsql security invoker set search_path='' as $$
declare uid uuid;
begin
select user_id into uid from public.hi_jobs where id=p_job;
if not found then return false; end if;
perform 1 from public.hi_accounts where user_id=uid for update;
update public.hi_jobs set status='cancelled',updated_at=now() where id=p_job and status='queued';
if not found then return false; end if;
update public.hi_accounts set credits=credits+1 where user_id=uid;
insert into public.hi_ledger(user_id,delta,reason,job_id) values(uid,1,'cancellation',p_job);
return true;
end $$;
revoke all on function public.hi_cancel_service(uuid) from public,anon,authenticated;
grant execute on function public.hi_cancel_service(uuid) to service_role;
create table public.hi_credit_grants(id uuid primary key default gen_random_uuid(),user_id uuid not null references auth.users(id),external_ref text not null unique,amount integer not null check(amount between 1 and 100000),created_at timestamptz not null default now());
alter table public.hi_credit_grants enable row level security;
revoke all on public.hi_credit_grants from public,anon,authenticated;
grant select,insert on public.hi_credit_grants to service_role;
create function public.hi_grant_service(p_user uuid,p_amount integer,p_ref text) returns boolean language plpgsql security invoker set search_path='' as $$
begin
if p_amount is null or p_amount not between 1 and 100000 or coalesce(length(p_ref),0) not between 1 and 200 then raise exception 'Invalid grant'; end if;
perform 1 from public.hi_accounts where user_id=p_user for update;
if not found then raise exception 'Account missing'; end if;
insert into public.hi_credit_grants(user_id,external_ref,amount) values(p_user,p_ref,p_amount) on conflict(external_ref) do nothing;
if not found then return false; end if;
update public.hi_accounts set credits=credits+p_amount where user_id=p_user;
insert into public.hi_ledger(user_id,delta,reason) values(p_user,p_amount,'credit grant');
return true;
end $$;
revoke all on function public.hi_grant_service(uuid,integer,text) from public,anon,authenticated;
grant execute on function public.hi_grant_service(uuid,integer,text) to service_role;