create or replace function public.hi_claim_test_service(p_limit integer default 10) returns table(job_id uuid,token uuid) language plpgsql security invoker set search_path='' as $$
declare cap integer; used integer;
begin
select daily_job_limit into cap from public.hi_settings where id=true and paused=false for update;
if not found then return; end if;
select count(*) into used from public.hi_worker_events where event='test_claim' and created_at >= date_trunc('day',now(),'UTC');
return query with picked as (select id from public.hi_jobs where status='queued' and mode='test' and next_attempt_at<=now() and attempts<3 order by created_at for update skip locked limit greatest(0,least(coalesce(p_limit,0),25,cap-used))), claimed as (update public.hi_jobs j set status='processing',attempts=j.attempts+1,lease_token=gen_random_uuid(),lease_until=now()+interval '5 minutes',updated_at=now() from picked where j.id=picked.id returning j.id,j.lease_token), logged as (insert into public.hi_worker_events(job_id,event) select id,'test_claim' from claimed returning hi_worker_events.job_id) select c.id,c.lease_token from claimed c join logged l on l.job_id=c.id;
end $$;