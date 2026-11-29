create table public.hi_editorial_drafts(id uuid primary key default gen_random_uuid(),job_id uuid not null references public.hi_jobs(id),publication_id uuid references public.hi_publications(id),title text not null check(length(title)<=200),content text not null check(length(content)<=50000),state text not null default 'review' check(state in ('review','approved','rejected','published')),created_at timestamptz not null default now());
alter table public.hi_editorial_drafts enable row level security;
revoke all on public.hi_editorial_drafts from public,anon,authenticated;
grant select,insert,update on public.hi_editorial_drafts to service_role;
create table public.hi_orders(id uuid primary key default gen_random_uuid(),user_id uuid not null references auth.users(id),package_id uuid references public.hi_packages(id),credits integer not null check(credits>0),price_cents integer not null check(price_cents>0),currency text not null default 'usd' check(currency='usd'),provider_ref text unique,status text not null default 'pending' check(status in ('pending','paid','cancelled','refunded')),created_at timestamptz not null default now());
alter table public.hi_orders enable row level security;
revoke all on public.hi_orders from public,anon,authenticated;
grant select on public.hi_orders to authenticated;
create policy hi_orders_own on public.hi_orders for select to authenticated using(user_id=(select auth.uid()));
grant select,insert,update on public.hi_orders to service_role;
create function public.hi_confirm_order_service(p_order uuid,p_ref text,p_amount integer) returns boolean language plpgsql security invoker set search_path='' as $$
declare o public.hi_orders%rowtype;
begin
if coalesce(length(p_ref),0) not between 1 and 200 then return false; end if;
select * into o from public.hi_orders where id=p_order and status='pending' for update;
if not found or o.price_cents is distinct from p_amount then return false; end if;
if not public.hi_grant_service(o.user_id,o.credits,'payment:'||p_ref) then return false; end if;
update public.hi_orders set status='paid',provider_ref=p_ref where id=o.id;
insert into public.hi_email_outbox(user_id,event_ref,template) values(o.user_id,'receipt:'||o.id,'purchase_receipt') on conflict(event_ref) do nothing;
return true;
end $$;
revoke all on function public.hi_confirm_order_service(uuid,text,integer) from public,anon,authenticated;
grant execute on function public.hi_confirm_order_service(uuid,text,integer) to service_role;