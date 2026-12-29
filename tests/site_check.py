"""Whole-site check: python tests/site_check.py  (needs playwright + Chrome). Exit 1 if anything fails.
Serves this folder locally and fakes Supabase/Formspree, so it never sends a real quote."""
import functools, http.server, os, re, sys, threading
from urllib.parse import urlparse, unquote
from playwright.sync_api import sync_playwright

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PAGES = sorted(f for f in os.listdir(ROOT) if f.endswith('.html'))
bad = []
def fail(where, what):
    m = f'{where}: {what}'
    if m not in bad: bad.append(m)

class H(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a): pass
class S(http.server.ThreadingHTTPServer):
    def handle_error(self, *a): pass  # browser closing a video early is normal
srv = S(('127.0.0.1', 0), functools.partial(H, directory=ROOT))
threading.Thread(target=srv.serve_forever, daemon=True).start()
BASE = f'http://127.0.0.1:{srv.server_port}/'

# links and files named in the HTML must exist
for p in PAGES:
    s = open(os.path.join(ROOT, p), encoding='utf-8').read()
    for u in set(re.findall(r'(?:src|href|poster)="([^"#$]+)"', s)):
        u = u.replace('https://ezcustomz.co/', '/')
        if re.match(r'[a-z]+:|//', u): continue
        f = unquote(urlparse(u).path).lstrip('/') or 'index.html'
        if not os.path.exists(os.path.join(ROOT, f)): fail(p, f'link to missing file {u}')

# star prices are copied into stars.html: must match the quote form
s = open(os.path.join(ROOT, 'index.html'), encoding='utf-8').read()
a = [(int(n), int(c)) for c, n in re.findall(r'data-p="(\d+)" data-n="(\d+)"', s)]
b = [tuple(map(int, x)) for x in re.findall(r'\[(\d+),(\d+)\]', re.search(r'const PK=(\[\[.*?\]\])', open(os.path.join(ROOT, 'stars.html'), encoding='utf-8').read()).group(1))]
if not a or a != b: fail('stars.html', 'star prices do not match the quote form')

def page(ctx, name):
    g = ctx.new_page(); sent = []
    g.on('pageerror', lambda e: fail(name, f'script error: {e}'))
    g.on('response', lambda r: r.url.startswith(BASE) and r.status >= 400 and fail(name, f'{r.status} loading {r.url[len(BASE):]}'))
    def route(r):
        q = r.request
        if q.url.startswith(BASE): return r.continue_()
        if 'create_booking_request' in q.url: sent.append(q.post_data_json)
        if 'supabase.co' in q.url or 'formspree' in q.url or 'formsubmit' in q.url: return r.fulfill(status=200, content_type='application/json', body='[]')
        r.abort()
    g.route('**/*', route)
    return g, sent

DUP = "(()=>{const c={};document.querySelectorAll('[id]').forEach(e=>c[e.id]=(c[e.id]||0)+1);return Object.keys(c).filter(k=>c[k]>1)})()"
money = lambda t: int(re.sub(r'\D', '', t) or 0)

with sync_playwright() as p:
    exe = '/usr/bin/google-chrome'
    br = p.chromium.launch(args=['--no-sandbox'], **({'executable_path': exe} if os.path.exists(exe) else {'channel': 'chrome'}))
    for w, h in ((390, 844), (1280, 800)):
        ctx = br.new_context(viewport={'width': w, 'height': h}, timezone_id='America/Chicago')
        for n in PAGES:
            who = f'{n} ({"phone" if w < 700 else "computer"})'
            g, _ = page(ctx, who)
            g.goto(BASE + n, wait_until='domcontentloaded')
            for wait in (500, 6500):  # during and after the intro animations
                g.wait_for_timeout(wait)
                d = g.evaluate(DUP)
                if d: fail(who, f'two elements share the id {d}')
            if g.evaluate('document.documentElement.scrollWidth-innerWidth') > 1: fail(who, 'page scrolls sideways')
            x = g.evaluate(f"[...document.images].filter(i=>i.src.startsWith('{BASE}')&&i.complete&&!i.naturalWidth).map(i=>i.src)")
            if x: fail(who, f'broken images {x}')
            g.close()
        # quote form: every mix of services, sent while the logo animation plays and after it
        for wait in (300, 7000):
            for sv in (['Starlight headliner'], ['Ambient lighting'], ['Speaker box / rack'], ['Starlight headliner', 'Ambient lighting', 'Speaker box / rack']):
                who = f'quote form ({w}px, {wait}ms, {" + ".join(sv)})'
                g, sent = page(ctx, who)
                try:
                    g.set_default_timeout(8000)
                    g.goto(BASE + 'index.html', wait_until='domcontentloaded'); g.wait_for_timeout(wait)
                    g.evaluate("document.querySelector('#qf').requestSubmit?.call(Object.assign(document.querySelector('#qf'),{noValidate:true}))")
                    if not g.is_visible('#err'): fail(who, 'empty form shows no "still needed" message')
                    g.select_option('#yr', '2024'); g.select_option('#mk', 'Toyota'); g.select_option('#md', 'Camry')
                    want = 0
                    for v in sv: g.locator(f'label:has(input[value="{v}"])').click()
                    if 'Starlight headliner' in sv:
                        c = g.locator('#pg button').first; want += money(c.locator('.now').inner_text()); c.click()
                    if 'Ambient lighting' in sv:
                        c = g.locator('#apg button').first; want += money(c.locator('.now').inner_text()); c.click()
                    if 'Speaker box / rack' in sv:
                        g.select_option('#sk', 'Speaker rack'); g.select_option('#rk', 'Bolt-on')
                    g.locator('.day:not([disabled])').last.click()
                    g.fill('input#nm', 'Site Check'); g.fill('#ph', '2255550123'); g.fill('#em', 'test@example.com')
                    got = money(g.inner_text('#amt'))
                    if got != want: fail(who, f'estimate says {got}, prices add up to {want}')
                    g.locator('#qf button[type=submit]').click(); g.wait_for_selector('#done', state='visible')
                    if not sent: fail(who, 'request was not sent')
                    elif sent[0]['p_service'] != ' + '.join(sv) or sent[0]['p_name'] != 'Site Check': fail(who, f'wrong details sent: {sent[0]}')
                except Exception as e: fail(who, 'could not finish: ' + str(e).split('\n')[0])
                g.close()
        ctx.close()
    br.close()

print('\n'.join('FAIL ' + m for m in bad) or f'ALL GOOD: {len(PAGES)} pages, 16 test quotes')
sys.exit(bool(bad))
