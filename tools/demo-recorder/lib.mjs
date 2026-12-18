// Shared helpers for the demo recorder: config from env, a visible cursor, a
// terminal overlay, and a default (overridable) PMM login. Nothing host- or
// person-specific lives here; the target and credentials come from the
// environment that `./om demo` sets.
import { chromium } from 'playwright';
import { resolve } from 'node:path';

function reqEnv(name) {
  const v = process.env[name];
  if (!v) throw new Error(`${name} is not set - run through ./om demo, or export it (see the demo-recorder skill)`);
  return v;
}

// Target app. BASE has no default (never bake in a host); creds likewise.
export const BASE = () => reqEnv('OM_DEMO_URL').replace(/\/+$/, '');
export const USER = () => reqEnv('OM_DEMO_USER');
export const PASSWORD = () => reqEnv('OM_DEMO_PASSWORD');
export const url = (path = '/') => BASE() + (path.startsWith('/') ? path : `/${path}`);

export const VIEWPORT = { width: 1920, height: 1080 };

// Output/work directories (env-overridable so ./om demo can place them).
export const WORK = process.env.OM_DEMO_WORK ? resolve(process.env.OM_DEMO_WORK) : resolve('work');
export const OUT = process.env.OM_DEMO_OUT ? resolve(process.env.OM_DEMO_OUT) : resolve('out');
export const AUDIO = resolve(WORK, 'audio');

// Injected into every document: a visible arrow cursor that follows real mouse
// events, plus a click ripple, plus a dark ground painted at document_start so a
// dark single-page app never flashes white on navigation. Playwright's
// mouse.move/click dispatch real mousemove/mousedown, so the overlay tracks the
// automation faithfully.
export const CURSOR_INIT = `
(() => {
  try {
    const de = document.documentElement;
    de.style.background = '#0b0e14';
    de.style.backgroundColor = '#0b0e14';
  } catch (e) {}
  function install() {
    try { document.documentElement.style.background = '#0b0e14'; if (document.body && !document.body.style.background) document.body.style.background = '#0b0e14'; } catch (e) {}
    if (document.getElementById('__demo_cursor__')) return;
    const c = document.createElement('div');
    c.id = '__demo_cursor__';
    Object.assign(c.style, {
      position:'fixed', left:'0', top:'0', zIndex:'2147483647',
      width:'24px', height:'24px', pointerEvents:'none',
      transform:'translate(-200px,-200px)', transition:'transform 60ms linear',
      filter:'drop-shadow(0 1px 2px rgba(0,0,0,.5))'
    });
    c.innerHTML = '<svg width="24" height="24" viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg">'
      + '<path d="M4 2 L4 20 L9 15 L12.5 22 L15.5 20.7 L12 14 L19 14 Z" '
      + 'fill="#ffffff" stroke="#111" stroke-width="1.3" stroke-linejoin="round"/></svg>';
    (document.body || document.documentElement).appendChild(c);
    document.addEventListener('mousemove', (e) => {
      c.style.transform = 'translate(' + e.clientX + 'px,' + e.clientY + 'px)';
    }, true);
    document.addEventListener('mousedown', (e) => {
      const r = document.createElement('div');
      Object.assign(r.style, {
        position:'fixed', left:(e.clientX-14)+'px', top:(e.clientY-14)+'px',
        width:'28px', height:'28px', borderRadius:'50%', zIndex:'2147483646',
        border:'2px solid #e6893b', pointerEvents:'none',
        animation:'__demo_ripple__ 450ms ease-out forwards'
      });
      document.body && document.body.appendChild(r);
      setTimeout(() => r.remove(), 480);
    }, true);
    if (!document.getElementById('__demo_ripple_style__')) {
      const s = document.createElement('style');
      s.id = '__demo_ripple_style__';
      s.textContent = '@keyframes __demo_ripple__{from{transform:scale(.4);opacity:.9}to{transform:scale(1.6);opacity:0}}';
      (document.head || document.documentElement).appendChild(s);
    }
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', install);
  else install();
  setInterval(install, 1000);
})();
`;

export async function pause(page, ms) { await page.waitForTimeout(ms); }

// Smoothly move the cursor to an element's centre.
export async function hover(page, loc, steps = 25) {
  try {
    await loc.waitFor({ timeout: 4000 });
    const b = await loc.boundingBox();
    if (b) await page.mouse.move(b.x + b.width / 2, b.y + b.height / 2, { steps });
  } catch {}
}

// Move the visible cursor to the target, then click natively: the click lands where the
// viewer sees it, and a missing target THROWS instead of a silent miss stalling a take.
export async function clickAt(page, loc) {
  await hover(page, loc); await page.waitForTimeout(250);
  await loc.click({ timeout: 10000 });
  await page.waitForTimeout(400);
}

// Composite a styled terminal panel over the page: type `command`, then print
// `output` lines. The REAL command runs off-screen (the scene's concern); this is
// the on-screen depiction. Call terminalClose(page) to dismiss it. The default
// prompt title is generic on purpose - never a real user@host.
export async function terminalType(page, { title = 'user@host: ~', command, output = [], typeMs = 32, holdOut = 1400 }) {
  await page.evaluate(({ title }) => {
    const prev = document.getElementById('__demo_term__'); if (prev) prev.remove();
    const o = document.createElement('div'); o.id = '__demo_term__';
    Object.assign(o.style, { position: 'fixed', inset: '0', zIndex: '2147483000', background: 'rgba(3,6,12,.6)', display: 'flex', alignItems: 'center', justifyContent: 'center', fontFamily: 'ui-monospace,SFMono-Regular,Menlo,Consolas,monospace' });
    const w = document.createElement('div');
    Object.assign(w.style, { width: '880px', maxWidth: '92%', height: '430px', background: '#0c0f14', border: '1px solid #2a3340', borderRadius: '10px', boxShadow: '0 24px 70px rgba(0,0,0,.65)', overflow: 'hidden', display: 'flex', flexDirection: 'column' });
    const bar = document.createElement('div');
    Object.assign(bar.style, { height: '34px', lineHeight: '34px', background: '#161c27', color: '#aab6c6', fontSize: '12.5px', paddingLeft: '12px', borderBottom: '1px solid #2a3340', userSelect: 'none' });
    bar.innerHTML = '<span style="color:#ff5f56">●</span> <span style="color:#ffbd2e">●</span> <span style="color:#27c93f">●</span>&nbsp;&nbsp;&nbsp;' + title;
    const body = document.createElement('div'); body.id = '__demo_term_body__';
    Object.assign(body.style, { flex: '1', padding: '16px 18px', color: '#d7e0ea', fontSize: '15px', lineHeight: '1.55', whiteSpace: 'pre-wrap', overflow: 'auto' });
    body.innerHTML = '<span style="color:#5eead4">$ </span><span id="__tc__"></span><span id="__cur__" style="background:#d7e0ea;color:#0c0f14"> </span>';
    w.appendChild(bar); w.appendChild(body); o.appendChild(w); document.body.appendChild(o);
  }, { title });
  for (const ch of command) { await page.evaluate((c) => { document.getElementById('__tc__').textContent += c; }, ch); await page.waitForTimeout(typeMs); }
  await page.waitForTimeout(550);
  await page.evaluate((lines) => {
    const cur = document.getElementById('__cur__'); if (cur) cur.remove();
    const b = document.getElementById('__demo_term_body__');
    for (const l of lines) { const d = document.createElement('div'); d.textContent = l; d.style.color = '#9fb3c8'; b.appendChild(d); }
    const pr = document.createElement('div'); pr.innerHTML = '<span style="color:#5eead4">$ </span><span style="background:#d7e0ea;color:#0c0f14"> </span>'; b.appendChild(pr);
  }, output);
  await page.waitForTimeout(holdOut);
}
export async function terminalClose(page) { await page.evaluate(() => { const o = document.getElementById('__demo_term__'); if (o) o.remove(); }); }

// Default PMM/Grafana login using the env credentials. A spec may override it
// with its own `login(page)` when the target signs in differently.
export async function login(page) {
  await page.goto(BASE() + '/', { waitUntil: 'domcontentloaded' });
  const user = page.locator('input[name="user"], input[name="username"]').first();
  await user.waitFor({ timeout: 20000 });
  await user.fill(USER());
  await page.locator('input[name="password"]').first().fill(PASSWORD());
  await page.getByRole('button', { name: /log in|sign in/i }).first().click();
  await page.waitForTimeout(3000);
  const skip = page.getByRole('button', { name: /skip/i });
  if (await skip.count()) { try { await skip.first().click(); } catch {} }
  await page.waitForTimeout(1500);
  await dismissModal(page);
}

// Dismiss a PMM "update to a newer version" modal, detected by its text so a real
// app dialog (a confirm gate, a wizard) is never touched. The modal can reappear
// a few seconds after a navigation, so this is safe to call repeatedly.
export async function dismissModal(page) {
  const UPD = /remind me later|new version|update to pmm|a newer version|upgrade to pmm/i;
  for (let k = 0; k < 6; k++) {
    const kind = await page.evaluate((updSrc) => {
      const UPD = new RegExp(updSrc, 'i');
      const dlgs = Array.from(document.querySelectorAll('[role="dialog"]'));
      for (const d of dlgs) { if (UPD.test(d.innerText || '')) return 'update'; }
      if (dlgs.length) return 'appdialog';
      const body = document.body ? document.body.innerText : '';
      if (UPD.test(body)) return 'update';
      return 'none';
    }, UPD.source).catch(() => 'none');
    if (kind === 'appdialog' || kind === 'none') return true;
    const remind = page.getByRole('button', { name: /remind me later/i });
    try {
      if (await remind.count()) await remind.first().click({ timeout: 1500, force: true });
      else await page.keyboard.press('Escape');
    } catch { try { await page.keyboard.press('Escape'); } catch {} }
    await page.waitForTimeout(500);
  }
  return true;
}

// Kept name for scenes that call killModal; it is the dialog-safe dismiss above.
export const killModal = dismissModal;
