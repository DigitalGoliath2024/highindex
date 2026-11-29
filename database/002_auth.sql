revoke execute on function public.rls_auto_enable() from public,anon,authenticated;
create schema if not exists hi_private;
revoke all on schema hi_private from public,anon,authenticated;
create function hi_private.create_account() returns trigger language plpgsql security definer set search_path='' as $$ begin insert into public.hi_accounts(user_id) values(new.id) on conflict do nothing; return new; end; $$;
revoke all on function hi_private.create_account() from public,anon,authenticated;
create trigger hi_new_account after insert on auth.users for each row execute function hi_private.create_account();
insert into public.hi_accounts(user_id) select id from auth.users on conflict do nothing;