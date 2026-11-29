import webbrowser
import os, sqlite3, secrets, hashlib, hmac, time, threading, json, csv, io, re
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit, urlunsplit, parse_qs
from http.cookies import SimpleCookie
ROOT=Path(__file__).resolve().parent
DB=Path(os.getenv('HIGHINDEX_DB', str(ROOT/'highindex.db')))
ADMIN=os.getenv('HIGHINDEX_ADMIN','owner@highindex.local').lower()

def db():
 c=sqlite3.connect(DB,timeout=15); c.row_factory=sqlite3.Row; c.execute('PRAGMA foreign_keys=ON'); return c

def pw(p,s=None):
 s=s or secrets.token_hex(16); return s+':'+hashlib.scrypt(p.encode(),salt=bytes.fromhex(s),n=16384,r=8,p=1).hex()

def init():
 with db() as c:
  c.executescript('''CREATE TABLE IF NOT EXISTS users(id INTEGER PRIMARY KEY,email TEXT UNIQUE NOT NULL,password TEXT NOT NULL,role TEXT NOT NULL DEFAULT 'customer');
  CREATE TABLE IF NOT EXISTS sessions(token TEXT PRIMARY KEY,user_id INTEGER REFERENCES users(id),csrf TEXT NOT NULL,expires INTEGER NOT NULL);
  CREATE TABLE IF NOT EXISTS ledger(id INTEGER PRIMARY KEY,user_id INTEGER REFERENCES users(id),units INTEGER NOT NULL,reason TEXT NOT NULL,event TEXT UNIQUE NOT NULL,created TEXT DEFAULT CURRENT_TIMESTAMP);
  CREATE TABLE IF NOT EXISTS jobs(id INTEGER PRIMARY KEY,user_id INTEGER REFERENCES users(id),url TEXT NOT NULL,state TEXT NOT NULL DEFAULT 'queued',detail TEXT NOT NULL DEFAULT '',created TEXT DEFAULT CURRENT_TIMESTAMP,updated TEXT DEFAULT CURRENT_TIMESTAMP,UNIQUE(user_id,url));
  CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY,value TEXT NOT NULL);
  CREATE TABLE IF NOT EXISTS audit(id INTEGER PRIMARY KEY,actor TEXT,action TEXT,created TEXT DEFAULT CURRENT_TIMESTAMP);
  CREATE TABLE IF NOT EXISTS sites(id INTEGER PRIMARY KEY,url TEXT UNIQUE,active INTEGER DEFAULT 0);
  INSERT OR IGNORE INTO settings VALUES('paused','0'),('daily_budget_cents','500'),('daily_job_limit','100'),('ai_model','not configured');''')
  if not c.execute('SELECT 1 FROM users WHERE email=?',(ADMIN,)).fetchone():
   p=os.getenv('HIGHINDEX_ADMIN_PASSWORD') or secrets.token_urlsafe(18)
   c.execute('INSERT INTO users(email,password,role) VALUES(?,?,?)',(ADMIN,pw(p),'admin'))
   print('Local admin:',ADMIN,'password:',p,flush=True)

def normalize(s):
 try:
  u=urlsplit(s.strip()); host=u.hostname
  if u.scheme not in ('http','https') or not host or u.username or u.password or '.' not in host or any(x.isspace() for x in s) or len(s)>2048: return None
  host=host.encode('idna').decode().lower(); port=u.port
  if port and port not in (80,443): return None
  if not re.fullmatch(r'[a-z0-9.-]+',host) or host.endswith(('.local','.localhost','.internal')): return None
  return urlunsplit((u.scheme,host+((':'+str(port)) if port else ''),u.path or '/',u.query,''))
 except (ValueError,UnicodeError): return None

def balance(c,uid): return c.execute('SELECT COALESCE(SUM(units),0) FROM ledger WHERE user_id=?',(uid,)).fetchone()[0]
def log(c,actor,action): c.execute('INSERT INTO audit(actor,action) VALUES(?,?)',(actor,action))
def tick():
 # Deliberately no outbound requests: local queue rehearsal, never indexing evidence.
 with db() as c:
  c.execute('BEGIN IMMEDIATE')
  if c.execute("SELECT value FROM settings WHERE key='paused'").fetchone()[0]=='1': return
  limit=int(c.execute("SELECT value FROM settings WHERE key='daily_job_limit'").fetchone()[0]); done=c.execute("SELECT count(*) FROM jobs WHERE state='demo_processed' AND date(updated)=date('now')").fetchone()[0]
  if done>=limit:return
  j=c.execute("SELECT id FROM jobs WHERE state='queued' ORDER BY id LIMIT 1").fetchone()
  if j:
   c.execute("UPDATE jobs SET state='demo_processed',detail='Local rehearsal complete. No external submission or indexing check performed.',updated=CURRENT_TIMESTAMP WHERE id=?",(j[0],));log(c,'worker',f'Demo processed job {j[0]}')
def loop():
 while True:
  try: tick()
  except Exception as e: print('Worker:',e,flush=True)
  time.sleep(2)

class H(BaseHTTPRequestHandler):
 def send(self,status,body,typ='application/json',cookie=None):
  if isinstance(body,(dict,list)):body=json.dumps(body).encode()
  elif isinstance(body,str):body=body.encode()
  self.send_response(status);self.send_header('Content-Type',typ);self.send_header('Content-Length',str(len(body)));self.send_header('Cache-Control','no-store');self.send_header('X-Content-Type-Options','nosniff');self.send_header('X-Frame-Options','DENY');self.send_header('Referrer-Policy','no-referrer')
  if cookie:self.send_header('Set-Cookie',cookie)
  self.end_headers();self.wfile.write(body)
 def user(self,c):
  k=SimpleCookie();k.load(self.headers.get('Cookie',''));token=k.get('hi_session')
  return c.execute('SELECT u.*,s.csrf,s.token FROM sessions s JOIN users u ON u.id=s.user_id WHERE s.token=? AND s.expires>?',(token.value if token else '',int(time.time()))).fetchone()
 def do_GET(self):
  path=urlsplit(self.path).path
  if path in ('/','/index.html','/app','/app.html','/admin','/offer','/offer.html'):
   f={'/':'index.html','/index.html':'index.html','/app':'app.html','/app.html':'app.html','/offer.html':'offer.html','/admin':'app.html','/offer':'offer.html'}[path];return self.send(200,(ROOT/f).read_bytes(),'text/html; charset=utf-8')
  if path not in ('/api/me','/api/report'):return self.send(404,{'error':'Not found'})
  with db() as c:
   u=self.user(c)
   if not u:return self.send(401,{'error':'Sign in first'})
   jobs=[dict(x) for x in c.execute('SELECT * FROM jobs WHERE user_id=? ORDER BY id DESC',(u['id'],))]
   if path=='/api/report':
    o=io.StringIO();w=csv.writer(o);w.writerow(['URL','Status','Detail','Submitted']);w.writerows((j['url'],j['state'],j['detail'],j['created']) for j in jobs);return self.send(200,o.getvalue(),'text/csv; charset=utf-8')
   result={'email':u['email'],'role':u['role'],'csrf':u['csrf'],'balance':balance(c,u['id']),'jobs':jobs}
   if u['role']=='admin':result.update(all_jobs=[dict(x) for x in c.execute('SELECT jobs.*,users.email FROM jobs JOIN users ON users.id=jobs.user_id ORDER BY jobs.id DESC')],settings=dict(c.execute('SELECT key,value FROM settings')),customers=[dict(x) for x in c.execute("SELECT u.id,u.email,COALESCE(SUM(l.units),0) balance FROM users u LEFT JOIN ledger l ON l.user_id=u.id GROUP BY u.id")],audit=[dict(x) for x in c.execute('SELECT * FROM audit ORDER BY id DESC LIMIT 50')],sites=[dict(x) for x in c.execute('SELECT * FROM sites')])
   return self.send(200,result)
 def do_POST(self):
  try:
   if self.headers.get('Origin') not in (None,'http://'+self.headers.get('Host','')):return self.send(403,{'error':'Origin rejected'})
   n=int(self.headers.get('Content-Length','0'))
   if n>300000:return self.send(413,{'error':'Request too large'})
   d=json.loads(self.rfile.read(n));path=urlsplit(self.path).path
   with db() as c:
    if path in ('/api/register','/api/login'):
     email=str(d.get('email','')).strip().lower();p=str(d.get('password',''))
     if not re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+',email) or not 12<=len(p)<=128:return self.send(400,{'error':'Enter a valid email and password of 12–128 characters'})
     if path=='/api/register':
      try:c.execute('INSERT INTO users(email,password) VALUES(?,?)',(email,pw(p)))
      except sqlite3.IntegrityError:return self.send(409,{'error':'Account already exists'})
     u=c.execute('SELECT * FROM users WHERE email=?',(email,)).fetchone()
     if not u or not hmac.compare_digest(u['password'],pw(p,u['password'].split(':')[0])):return self.send(401,{'error':'Invalid credentials'})
     token=secrets.token_urlsafe(32);c.execute('INSERT INTO sessions VALUES(?,?,?,?)',(token,u['id'],secrets.token_urlsafe(24),int(time.time())+86400));c.commit();return self.send(200,{'ok':True},cookie=f'hi_session={token}; HttpOnly; SameSite=Strict; Path=/; Max-Age=86400')
    u=self.user(c)
    if not u or not hmac.compare_digest(u['csrf'],self.headers.get('X-CSRF','')):return self.send(403,{'error':'Sign in or refresh'})
    c.execute('BEGIN IMMEDIATE')
    if path=='/api/logout':c.execute('DELETE FROM sessions WHERE token=?',(u['token'],));return self.send(200,{'ok':True},cookie='hi_session=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict')
    if path=='/api/demo-credit':
     try:c.execute('INSERT INTO ledger(user_id,units,reason,event) VALUES(?,?,?,?)',(u['id'],25,'one-time demo credits',f'demo:{u["id"]}'))
     except sqlite3.IntegrityError:return self.send(409,{'error':'Demo credits already claimed'})
    elif path=='/api/submit':
     lines=str(d.get('urls','')).splitlines(); valid=list(dict.fromkeys(normalize(x) for x in lines if x.strip())); invalid=None in valid;valid=[x for x in valid if x and not c.execute('SELECT 1 FROM jobs WHERE user_id=? AND url=?',(u['id'],x)).fetchone()]
     if invalid:return self.send(400,{'error':'One or more URLs are invalid; correct them and retry'})
     if not 1<=len(valid)<=100:return self.send(400,{'error':'Submit 1–100 new URLs; duplicates are skipped'})
     if balance(c,u['id'])<len(valid):return self.send(400,{'error':'Insufficient demo credits'})
     for url in valid:
      j=c.execute('INSERT INTO jobs(user_id,url) VALUES(?,?)',(u['id'],url)).lastrowid;c.execute('INSERT INTO ledger(user_id,units,reason,event) VALUES(?,?,?,?)',(u['id'],-1,'demo submission',f'job:{j}'))
     log(c,u['email'],f'Submitted {len(valid)} URLs')
    elif path.startswith('/api/admin/'):
     if u['role']!='admin':return self.send(403,{'error':'Admin only'})
     if path.endswith('/settings'):
      key=d.get('key');val=str(d.get('value'))
      if key=='paused' and val in ('0','1') or key in ('daily_budget_cents','daily_job_limit') and val.isdigit() and 0<=int(val)<=100000 or key=='ai_model' and len(val)<=80:c.execute('UPDATE settings SET value=? WHERE key=?',(val,key));log(c,u['email'],f'Setting {key} changed')
      else:return self.send(400,{'error':'Invalid setting'})
     elif path.endswith('/cancel'):
      j=c.execute("SELECT * FROM jobs WHERE id=? AND state='queued'",(int(d['id']),)).fetchone()
      if not j:return self.send(409,{'error':'Only queued jobs can be cancelled'})
      c.execute("UPDATE jobs SET state='cancelled',detail='Cancelled by owner; demo credit restored',updated=CURRENT_TIMESTAMP WHERE id=?",(j['id'],));c.execute('INSERT INTO ledger(user_id,units,reason,event) VALUES(?,?,?,?)',(j['user_id'],1,'cancelled job',f'cancel:{j["id"]}'));log(c,u['email'],f'Cancelled job {j["id"]}')
     elif path.endswith('/site'):
      url=normalize(str(d.get('url','')))
      if not url:return self.send(400,{'error':'Invalid site URL'})
      c.execute('INSERT OR IGNORE INTO sites(url) VALUES(?)',(url,));log(c,u['email'],'Registered inactive site '+url)
     else:return self.send(404,{'error':'Unknown action'})
    else:return self.send(404,{'error':'Unknown action'})
    c.commit();return self.send(200,{'ok':True})
  except (ValueError,KeyError,TypeError,sqlite3.Error) as e:return self.send(400,{'error':'Request could not be processed'})
if __name__=='__main__':
 port=int(os.getenv('PORT','8080'))
 server=ThreadingHTTPServer(('127.0.0.1',port),H)
 init();threading.Thread(target=loop,daemon=True).start()
 url=f'http://127.0.0.1:{port}'
 print(f'HighIndex local demo: {url}\nKeep this window open while using HighIndex.',flush=True)
 if '--open' in __import__('sys').argv: threading.Timer(0.5,lambda:webbrowser.open(url)).start()
 server.serve_forever()
