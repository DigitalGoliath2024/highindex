import os, tempfile, subprocess, sys, time, json, urllib.request, urllib.error, http.cookiejar
from pathlib import Path
with tempfile.TemporaryDirectory() as tmp:
 env=dict(os.environ,HIGHINDEX_DB=str(Path(tmp)/'test.db'),HIGHINDEX_ADMIN_PASSWORD='test-admin-password',PORT='18765')
 p=subprocess.Popen([sys.executable,'server.py'],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
 def client(): return urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
 def req(c,path,data=None,csrf='',expected=200):
  r=urllib.request.Request('http://127.0.0.1:18765'+path,data=None if data is None else json.dumps(data).encode(),headers={'Content-Type':'application/json','X-CSRF':csrf});
  try:res=c.open(r,timeout=5)
  except urllib.error.HTTPError as e:res=e
  assert res.status==expected,(path,res.status,res.read())
  return json.load(res) if res.headers.get('Content-Type')=='application/json' else res.read()
 try:
  a,b,c=client(),client(),client()
  for _ in range(50):
   try:req(a,'/');break
   except OSError:time.sleep(.1)
  req(a,'/api/login',{'email':'owner@highindex.local','password':'test-admin-password'}); ac=req(a,'/api/me')['csrf'];req(a,'/api/admin/settings',{'key':'paused','value':'1'},ac)
  req(b,'/api/register',{'email':'test@example.com','password':'test-user-password'}); bc=req(b,'/api/me')['csrf'];req(b,'/api/demo-credit',{},bc);req(b,'/api/demo-credit',{},bc,409)
  req(b,'/api/submit',{'urls':'https://example.com/one\nhttps://example.com/one\nhttps://example.com/two'},bc); m=req(b,'/api/me');assert m['balance']==23 and len(m['jobs'])==2
  req(b,'/api/admin/settings',{'key':'paused','value':'0'},bc,403)
  req(c,'/api/register',{'email':'second@example.com','password':'second-password'});assert not req(c,'/api/me')['jobs']
  req(a,'/api/admin/cancel',{'id':m['jobs'][0]['id']},ac);req(a,'/api/admin/cancel',{'id':m['jobs'][0]['id']},ac,409);assert req(b,'/api/me')['balance']==24
  req(a,'/api/admin/settings',{'key':'paused','value':'0'},ac);time.sleep(3);m=req(b,'/api/me');assert {j['state'] for j in m['jobs']}=={'cancelled','demo_processed'}
  assert b'example.com/one' in req(b,'/api/report');assert b'HighIndex' in req(b,'/offer');assert b'Owner console' in req(b,'/app')
  print('PASS: accounts, one-time credits, duplicate handling, customer isolation, admin authorization, pause/resume, cancellation/refund, worker, report, pages')
 finally:p.terminate();p.wait()
