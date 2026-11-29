const origin='https://highindex.netlify.app';
const cors={'Access-Control-Allow-Origin':origin,'Access-Control-Allow-Headers':'authorization, apikey, content-type','Access-Control-Allow-Methods':'POST, OPTIONS','Vary':'Origin'};
const out=(data:unknown,status=200)=>new Response(JSON.stringify(data),{status,headers:{...cors,'Content-Type':'application/json','Cache-Control':'no-store'}});
Deno.serve(async(req)=>{
if(req.method==='OPTIONS')return new Response(null,{headers:cors});
if(req.method!=='POST')return out({error:'Method not allowed'},405);
try{
const base=Deno.env.get('SUPABASE_URL')!, secret=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, anon=Deno.env.get('SUPABASE_ANON_KEY')!;
const auth=req.headers.get('authorization')||'';
if(!auth.startsWith('Bearer '))return out({error:'Sign in required'},401);
const userRes=await fetch(base+'/auth/v1/user',{headers:{apikey:anon,authorization:auth}});
if(!userRes.ok)return out({error:'Sign in required'},401);
const user=await userRes.json();if(!user.id||!user.email_confirmed_at)return out({error:'Confirm your email first'},403);
const raw=await req.text();if(raw.length>220000)return out({error:'Request too large'},413);
const body=JSON.parse(raw);
const admin=user.app_metadata?.highindex_admin===true;
const call=async(path:string,method='GET',data?:unknown)=>{
const r=await fetch(base+'/rest/v1/'+path,{method,headers:{apikey:secret,authorization:'Bearer '+secret,'Content-Type':'application/json',Prefer:'return=representation'},...(data===undefined?{}:{body:JSON.stringify(data)})});
const j=await r.json().catch(()=>null);if(!r.ok)throw Error(j?.message||'Database operation failed');return j;
};
if(body.action==='role')return out({admin});
if(body.action==='submit'){
if(!Array.isArray(body.urls)||body.urls.length<1||body.urls.length>100)return out({error:'Submit 1 to 100 URLs'},400);
const urls=[...new Set(body.urls.map((s:unknown)=>{if(typeof s!=='string'||s.length>2048)throw Error('Invalid URL');const u=new URL(s.trim());if(!['http:','https:'].includes(u.protocol)||u.username||u.password||!u.hostname.includes('.')||u.hostname.endsWith('.local')||u.hostname.endsWith('.internal'))throw Error('Invalid public URL');u.hash='';return u.href;}))];
return out({accepted:await call('rpc/hi_submit_service','POST',{p_user:user.id,p_urls:urls})});
}
if(!admin)return out({error:'Owner access required'},403);
if(body.action==='drafts')return out(await call('hi_editorial_drafts?select=*&order=created_at.desc&limit=50'));
if(body.action==='draft_create'){
const id=String(body.job_id||''), title=String(body.title||'').trim(), content=String(body.content||'').trim();
if(!/^[0-9a-f-]{36}$/i.test(id)||!title||title.length>200||content.length<100||content.length>50000)return out({error:'Invalid draft; supply title and at least 100 characters of content'},400);
return out(await call('hi_editorial_drafts','POST',{job_id:id,title,content,state:'review'}));
}
if(body.action==='draft_review'){
const id=String(body.id||'');if(!/^[0-9a-f-]{36}$/i.test(id)||!['approved','rejected'].includes(body.state))return out({error:'Invalid review'},400);
const rows=await call('hi_editorial_drafts?id=eq.'+id+'&state=eq.review','PATCH',{state:body.state});if(!rows.length)return out({error:'Draft is no longer awaiting review'},409);return out(rows[0]);
}
if(body.action==='orders')return out(await call('hi_orders?select=*&order=created_at.desc&limit=100'));
if(body.action==='notifications')return out(await call('hi_email_outbox?select=id,template,state,attempts,created_at&order=created_at.desc&limit=100'));
if(body.action==='inspection_targets')return out(await call('hi_inspection_targets?select=*&order=hostname'));
if(body.action==='inspection_target_set'){
const host=String(body.hostname||'').toLowerCase();
if(!['usaweed.org','www.usaweed.org'].includes(host)||typeof body.enabled!=='boolean')return out({error:'Only the initial approved test hosts are supported'},400);
return out(await call('hi_inspection_targets?hostname=eq.'+host,'PATCH',{enabled:body.enabled}));
}
if(body.action==='inspect_test'){
const id=String(body.job_id||'');if(!/^[0-9a-f-]{36}$/i.test(id))return out({error:'Invalid job'},400);
const settings=await call('hi_settings?select=paused');if(settings[0]?.paused!==false)return out({error:'Processing is paused'},409);
const jobs=await call('hi_jobs?id=eq.'+id+'&mode=eq.test&select=id,url');if(jobs.length!==1)return out({error:'Test job not found'},404);
const u=new URL(jobs[0].url);
if(u.protocol!=='https:'||u.port||u.username||u.password||!['usaweed.org','www.usaweed.org'].includes(u.hostname))return out({error:'URL is outside the approved test hosts'},400);
const targets=await call('hi_inspection_targets?hostname=eq.'+u.hostname+'&enabled=eq.true&select=hostname');if(!targets.length)return out({error:'Enable this inspection host first'},409);
const r=await fetch(u.href,{redirect:'manual',signal:AbortSignal.timeout(12000),headers:{Accept:'text/html','User-Agent':'HighIndexTechnicalCheck/0.1'}});
const findings:string[]=[];const robots=r.headers.get('x-robots-tag')||'';let noindex=/\bnoindex\b/i.test(robots),canonical=null;
if(r.status>=300&&r.status<400)findings.push('Redirect detected; destination not fetched.');
if(!r.ok)findings.push('HTTP '+r.status);
if(r.ok&&r.body&&/text\/html/i.test(r.headers.get('content-type')||'')){
const reader=r.body.getReader();const decoder=new TextDecoder();let html='',bytes=0;
try{while(bytes<262144){const chunk=await reader.read();if(chunk.done)break;const take=chunk.value.subarray(0,262144-bytes);bytes+=take.length;html+=decoder.decode(take,{stream:true});if(/<\/head\s*>/i.test(html))break;}}finally{await reader.cancel().catch(()=>{});}
for(const tag of html.match(/<meta\b[^>]*>/gi)||[]){if(/\bname\s*=\s*["']?(robots|googlebot)\b/i.test(tag)&&/\bnoindex\b/i.test(tag))noindex=true;}
for(const tag of html.match(/<link\b[^>]*>/gi)||[]){if(/\brel\s*=\s*["']?canonical\b/i.test(tag)){const m=tag.match(/\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i);if(m){try{canonical=new URL(m[1]||m[2]||m[3],u).href.slice(0,2048)}catch{}}break;}}
if(!/<\/head\s*>/i.test(html))findings.push('HTML head incomplete; directives may be missing.');
if(!canonical)findings.push('Canonical not detected in inspected HTML.');
}else{await r.body?.cancel().catch(()=>{});}
if(noindex)findings.push('Noindex directive detected.');
findings.push('Technical check only; indexing status not verified.');
const result=await call('hi_inspections','POST',{job_id:id,http_status:r.status,canonical_url:canonical,noindex,findings});
return out(result[0]);
}
if(body.action==='dry_run'){
const recovered=await call('rpc/hi_recover_test_service','POST',{});
const jobs=await call('rpc/hi_claim_test_service','POST',{p_limit:10});
let completed=0;
for(const j of jobs){if(await call('rpc/hi_finish_test_service','POST',{p_job:j.job_id,p_token:j.token}))completed++;}
return out({recovered,claimed:jobs.length,completed});
}
if(body.action==='events')return out(await call('hi_worker_events?select=job_id,event,created_at&order=created_at.desc&limit=50'));
if(body.action==='publication_add'){
const name=String(body.name||'').trim();const u=new URL(String(body.url||''));
if(!name||name.length>100||u.protocol!=='https:'||u.username||u.password||u.search||u.hash)return out({error:'Enter a publication name and HTTPS site URL'},400);
return out(await call('hi_publications','POST',{name,site_url:u.href,enabled:false}));
}
if(body.action==='business'){
const [packages,integrations,costs]=await Promise.all([call('hi_packages?select=*&order=credits'),call('hi_integrations?select=*&order=provider'),call('hi_cost_events?select=provider,cost_micros,created_at&order=created_at.desc&limit=100')]);return out({packages,integrations,costs});
}
if(body.action==='package_update'){
const b=body.package;if(!b||!/^[0-9a-f-]{36}$/i.test(b.id)||typeof b.name!=='string'||!b.name.trim()||b.name.length>80||!Number.isInteger(b.credits)||b.credits<1||b.credits>100000||!Number.isInteger(b.price_cents)||b.price_cents<1||b.price_cents>10000000)return out({error:'Invalid package'},400);
return out(await call('hi_packages?id=eq.'+b.id,'PATCH',{name:b.name.trim(),credits:b.credits,price_cents:b.price_cents,enabled:false}));
}
if(body.action==='publication_edit'){
const id=String(body.id||'');if(!/^[0-9a-f-]{36}$/i.test(id))return out({error:'Invalid publication'},400);
const name=String(body.name||'').trim();const u=new URL(String(body.url||''));if(!name||name.length>100||u.protocol!=='https:'||u.username||u.password||u.search||u.hash)return out({error:'Invalid publication'},400);
return out(await call('hi_publications?id=eq.'+id,'PATCH',{name,site_url:u.href,enabled:false}));
}
if(body.action==='schedule_set'){
if(typeof body.enabled!=='boolean')return out({error:'Invalid schedule setting'},400);
return out(await call('hi_settings?id=eq.true','PATCH',{test_schedule_enabled:body.enabled}));
}
if(body.action==='runs')return out(await call('hi_worker_runs?select=*&order=started_at.desc&limit=30'));
if(body.action==='readiness'){
const present=(name:string)=>Boolean(Deno.env.get(name)?.trim());
return out({OpenAI:present('HIGHINDEX_OPENAI_API_KEY')&&present('HIGHINDEX_OPENAI_MODEL'),WordPress:false,Payments:false,Email:present('HIGHINDEX_EMAIL_API_KEY')&&present('HIGHINDEX_EMAIL_FROM'),'Index verification':false});
}
if(body.action==='overview'){const [accounts,jobs,settings,publications]=await Promise.all([call('hi_accounts?select=user_id,credits,created_at&limit=100'),call('hi_jobs?select=id,user_id,url,status,created_at&order=created_at.desc&limit=100'),call('hi_settings?select=*'),call('hi_publications?select=*&limit=100')]);return out({accounts,jobs,settings:settings[0],publications});}
if(body.action==='grant'){if(!Number.isInteger(body.amount)||body.amount<1||body.amount>1000)return out({error:'Invalid test credit amount'},400);return out({granted:await call('rpc/hi_grant_service','POST',{p_user:body.user_id,p_amount:body.amount,p_ref:'owner-test:'+body.request_id})});}
if(body.action==='cancel')return out({cancelled:await call('rpc/hi_cancel_service','POST',{p_job:body.job_id})});
if(body.action==='settings'){const b=body.settings;if(typeof b?.paused!=='boolean'||!Number.isInteger(b.daily_ai_budget_cents)||b.daily_ai_budget_cents<0||b.daily_ai_budget_cents>10000||!Number.isInteger(b.daily_job_limit)||b.daily_job_limit<1||b.daily_job_limit>10000)return out({error:'Invalid settings'},400);return out(await call('hi_settings?id=eq.true','PATCH',{paused:b.paused,daily_ai_budget_cents:b.daily_ai_budget_cents,daily_job_limit:b.daily_job_limit}));}
return out({error:'Unknown action'},400);
}catch(e){const m=e instanceof Error?e.message:'Request failed';return out({error:m==='Insufficient credits'?m:'Request could not be completed. Check your URLs or settings.'},400)}
});