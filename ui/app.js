/* ================================================================ SPECTRUM — front-end */
'use strict';

const TOKEN = document.querySelector('meta[name=token]').content;
const $  = (s, r = document) => r.querySelector(s);
const $$ = (s, r = document) => [...r.querySelectorAll(s)];
const sleep = ms => new Promise(r => setTimeout(r, ms));
const DAY = 864e5;
const MONTHS = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
const WDAYS  = ['Sun','Mon','Tue','Wed','Thu','Fri','Sat'];
const SRC = { steam: 'Steam', epic: 'Epic', gog: 'GOG', ubisoft: 'Ubisoft', ea: 'EA', battlenet: 'Battle.net', xbox: 'Xbox', itch: 'itch.io', curseforge: 'CurseForge', modrinth: 'Modrinth', prism: 'Prism', minecraft: 'Minecraft', local: 'Local', manual: 'Added' };

/* ---------------------------------------------------------------- state */
const S = {
  games: [], sessions: [], settings: {}, live: { running: {}, launching: {} }, dataDir: '',
  view: 'library', gameId: null, filter: 'all', query: '', range: 'last', morphId: null,
  stats: null,
};
/* ---------------------------------------------------------------- themes (colours live in themes.css) */
const THEMES = [
  { id: 'midnight', name: 'Midnight', desc: 'The original: deep space with full RGB', hue: 200, rgb: true },
  { id: 'oled',     name: 'OLED Black', desc: 'True black, easy on OLED screens', hue: 200, rgb: true },
  { id: 'blackout', name: 'Black Out', desc: 'All black, no colour: just black, greys and white', hue: 0, rgb: false },
  { id: 'light',    name: 'Light', desc: 'Clean, bright and crisp', hue: 220, rgb: false },
  { id: 'toffee',   name: 'Toffee', desc: 'Warm caramel, cream and gold', hue: 30, rgb: false },
  { id: 'latte',    name: 'Latte', desc: 'Light and creamy coffee tones', hue: 25, rgb: false },
  { id: 'sakura',   name: 'Sakura', desc: 'Pastel anime pink with falling petals', hue: 335, rgb: false, fx: 'petals' },
  { id: 'neon',     name: 'Neon Tokyo', desc: 'Anime night city in magenta and cyan', hue: 310, rgb: false },
  { id: 'cyber',    name: 'Cyberpunk', desc: 'Hazard yellow, glitch shadows, scanlines', hue: 55, rgb: false },
  { id: 'arctic',   name: 'Arctic', desc: 'Cool, frosty blue-grey', hue: 200, rgb: false },
  { id: 'forest',   name: 'Forest', desc: 'Deep greens and moss', hue: 145, rgb: false },
  { id: 'ocean',    name: 'Ocean', desc: 'Deep sea blues and teal', hue: 195, rgb: false },
  { id: 'sunset',   name: 'Sunset', desc: 'Dusk purples into orange', hue: 12, rgb: false },
  { id: 'vampire',  name: 'Vampire', desc: 'Velvet purple and blood red', hue: 345, rgb: false },
  { id: 'anime',    name: 'Anime', desc: 'Shonen manga: ink, paper, halftone and speed lines', hue: 12, rgb: false },
  { id: 'xmas',     name: 'Christmas', desc: 'Pine green, berry red and gold, with snowfall', hue: 355, rgb: false, fx: 'snow' },
  { id: 'halloween', name: 'Halloween', desc: 'Pumpkin orange and witchy purple on black', hue: 26, rgb: false },
  { id: 'newyear',  name: 'New Year', desc: 'Black tie, gold and champagne sparkle', hue: 43, rgb: false, fx: 'sparkle' },
  { id: 'valentine', name: 'Valentine’s', desc: 'Rose pinks and reds, with floating hearts', hue: 345, rgb: false, fx: 'hearts' },
  { id: 'easter',   name: 'Easter', desc: 'Soft spring pastels', hue: 268, rgb: false },
  { id: 'lunar',    name: 'Lunar New Year', desc: 'Lantern red and lucky gold', hue: 44, rgb: false },
  { id: 'stpaddy',  name: 'St. Patrick’s', desc: 'Shamrock greens and a pot of gold', hue: 140, rgb: false },
  { id: 'harvest',  name: 'Harvest', desc: 'Thanksgiving amber and brown, with falling leaves', hue: 24, rgb: false, fx: 'leaves' },
];
/* decorative particles for some themes: GPU transforms only, never created with Reduce motion on */
const rnd = n => Math.random() * n;
const pick = a => a[Math.floor(Math.random() * a.length)];
const FX = {
  petals:  { n: 16, item: () => `<i style="left:${rnd(100)}%;--t:${9 + rnd(9)}s;--d:-${rnd(18)}s;--sway:${(rnd(160) - 80) | 0}px;transform-origin:${rnd(100)}% 50%;scale:${.6 + rnd(.7)}"></i>` },
  snow:    { n: 36, item: () => `<i style="left:${rnd(100)}%;--s:${2 + rnd(4)}px;--o:${(.35 + rnd(.5)).toFixed(2)};--t:${11 + rnd(12)}s;--d:-${rnd(23)}s;--sway:${(rnd(70) - 35) | 0}px"></i>` },
  sparkle: { n: 24, item: () => `<i style="left:${rnd(100)}%;top:${rnd(100)}%;--s:${7 + rnd(10)}px;--t:${2.6 + rnd(3)}s;--d:-${rnd(6)}s"></i>` },
  hearts:  { n: 12, item: () => `<i style="left:${rnd(100)}%;--s:${11 + rnd(13)}px;--c:${pick(['#ff4d6d', '#ff8fab', '#ffc2d1', '#e0336b'])};--t:${13 + rnd(10)}s;--d:-${rnd(23)}s;--sway:${(rnd(120) - 60) | 0}px"></i>` },
  leaves:  { n: 14, item: () => `<i style="left:${rnd(100)}%;--c:${pick(['#c2410c', '#d97706', '#b45309', '#a16207', '#9a3412'])};--t:${10 + rnd(9)}s;--d:-${rnd(19)}s;--sway:${(rnd(180) - 90) | 0}px;transform-origin:${rnd(100)}% 50%;scale:${.7 + rnd(.6)}"></i>` },
};
var GLOW = { offs: [0, 120, 240], l: 55, a: 1 };   // background glow settings, read from the active theme

const P = Object.assign({ theme: 'midnight', rgb: true, speed: 14, hue: 200, rainbow: true, card: 180, calm: matchMedia('(prefers-reduced-motion: reduce)').matches, showHidden: false, sort: 'recent' },
  JSON.parse(localStorage.getItem('spectrum.prefs') || '{}'));
const COLORS = JSON.parse(localStorage.getItem('spectrum.colors') || '{}');

function savePrefs() { localStorage.setItem('spectrum.prefs', JSON.stringify(P)); applyPrefs(); }
function applyPrefs() {
  const r = document.documentElement;
  r.classList.toggle('rgb', P.rgb && !P.calm);
  r.classList.toggle('calm', P.calm);
  r.style.setProperty('--rgb-speed', P.speed + 's');
  r.style.setProperty('--hue-base', P.hue);
  r.style.setProperty('--card', P.card + 'px');
  r.style.setProperty('--hm-spread', P.rainbow ? 7 : 0);
  if (!(P.rgb && !P.calm)) r.style.setProperty('--hue', 0);
  applyTheme();
}
function applyTheme() {
  const r = document.documentElement, th = THEMES.find(x => x.id === P.theme) || THEMES[0];
  if (r.dataset.theme !== th.id) r.dataset.theme = th.id;
  const cs = getComputedStyle(r);
  GLOW = { offs: cs.getPropertyValue('--glow-offs').split(',').map(Number).filter(n => !isNaN(n)), l: parseFloat(cs.getPropertyValue('--glow-l')) || 55, a: parseFloat(cs.getPropertyValue('--glow-a')) || 1 };
  if (GLOW.offs.length < 3) GLOW.offs = [0, 120, 240];
  // theme particles (Sakura petals, snow, sparkle, hearts, leaves)
  let pe = document.querySelector('.backdrop .fx');
  const fx = !P.calm && FX[th.fx] ? th.fx : null;
  if (pe && pe.dataset.fx !== fx) { pe.remove(); pe = null; }
  if (fx && !pe) {
    pe = document.createElement('div'); pe.className = `fx ${fx}`; pe.dataset.fx = fx;
    pe.innerHTML = Array.from({ length: FX[fx].n }, FX[fx].item).join('');
    document.querySelector('.backdrop').appendChild(pe);
  }
  // title bar + window background follow the theme (Spectrum.exe listens for this)
  try { if (window.CefSharp && CefSharp.PostMessage) CefSharp.PostMessage({ type: 'theme', bg: cs.getPropertyValue('--bg-rgb').trim(), light: cs.getPropertyValue('--scheme').trim() === 'light' }); } catch { }
}
function pickTheme(id, ev) {
  const th = THEMES.find(x => x.id === id); if (!th || id === P.theme) return;
  const doIt = () => { P.theme = id; P.hue = th.hue; P.rgb = th.rgb; savePrefs(); rerender(); };
  if (document.startViewTransition && !P.calm && ev) {
    // circular reveal from the click point
    const x = ev.clientX, y = ev.clientY, rad = Math.hypot(Math.max(x, innerWidth - x), Math.max(y, innerHeight - y));
    document.documentElement.classList.add('theme-swap');
    const vt = document.startViewTransition(doIt);
    vt.ready.then(() => document.documentElement.animate({ clipPath: [`circle(0px at ${x}px ${y}px)`, `circle(${rad}px at ${x}px ${y}px)`] },
      { duration: 650, easing: 'cubic-bezier(.2,.8,.2,1)', pseudoElement: '::view-transition-new(root)' })).catch(() => { });
    vt.finished.finally(() => document.documentElement.classList.remove('theme-swap'));
  } else doIt();
  toast(`Theme: ${th.name}`, 'Saved automatically', null);
}

/* RGB cycle: step the accent hue ~15x a second instead of animating it every frame (a page-wide --hue change
   restyles everything that uses the accent, so 60 fps of that was the main cost). Hue-rotating layers
   (background, rainbow rings) run on the GPU separately. Everything pauses while the window is hidden. */
(function rgbClock() {
  const r = document.documentElement;
  const cv = document.getElementById('bg-glow'), cx = cv.getContext('2d');
  // three drifting glows (x, y as a fraction of the window; radius as a fraction of the longer side; drift and period)
  const ORBS = [
    { x: .18, y: .02, r: .62, dx: .18, dy: .14, t: 26, a: .22, off: 0 },
    { x: .86, y: 1.0, r: .62, dx: -.20, dy: -.10, t: 32, a: .22, off: 120 },
    { x: .58, y: .56, r: .40, dx: -.25, dy: .15, t: 22, a: .12, off: 240 },
  ];
  function size() { const W = 120, H = Math.max(40, Math.round(W * innerHeight / Math.max(1, innerWidth))); if (cv.height !== H) cv.height = H; }
  function paint(hue, sec) {
    const W = cv.width, H = cv.height, M = Math.max(W, H);
    cx.clearRect(0, 0, W, H);
    for (const o of ORBS) {
      const k = P.calm ? 0 : (1 - Math.cos(sec / o.t * Math.PI)) / 2;          // ease-in-out back and forth
      const x = (o.x + o.dx * k) * W, y = (o.y + o.dy * k) * H, rad = o.r * M * (1 + .15 * k);
      const i = ORBS.indexOf(o), g = cx.createRadialGradient(x, y, 0, x, y, rad), c = ((hue + GLOW.offs[i]) % 360 + 360) % 360, al = Math.min(1, o.a * GLOW.a);
      g.addColorStop(0, `hsla(${c},100%,${GLOW.l}%,${al})`); g.addColorStop(1, `hsla(${c},100%,${GLOW.l}%,0)`);
      cx.fillStyle = g; cx.fillRect(0, 0, W, H);
    }
  }
  addEventListener('resize', () => { size(); paint(P.hue + (+r.style.getPropertyValue('--hue') || 0), performance.now() / 1000); });
  size();
  let last = -1, calmAt = -9;
  setInterval(() => {
    if (document.hidden || !document.hasFocus()) return;   // hidden, minimised, in the tray or behind a game: no background animation
    const sec = performance.now() / 1000;
    const h = P.rgb && !P.calm ? Math.round((sec / P.speed) * 360 * 2) / 2 % 360 : 0;   // half-degree steps
    if (h !== last) { last = h; r.style.setProperty('--hue', h); }
    if (P.calm) { if (sec - calmAt > 1) { calmAt = sec; paint(P.hue, 0); } return; }   // still: repaint once a second (picks up hue changes)
    paint(P.hue + h, sec);
  }, 66);
  // decorative animations (rainbow rings, glows, theme particles) pause whenever Spectrum isn't the active window,
  // e.g. while you play: it then costs next to nothing in CPU and GPU
  const idle = () => r.classList.toggle('idle', document.hidden || !document.hasFocus());
  document.addEventListener('visibilitychange', idle); addEventListener('focus', idle); addEventListener('blur', idle); idle();
})();

/* ---------------------------------------------------------------- api */
async function api(path, body) {
  const opt = { method: body === undefined ? 'GET' : 'POST', headers: { 'X-Spectrum-Token': TOKEN } };
  if (body !== undefined) { opt.headers['Content-Type'] = 'application/json'; opt.body = JSON.stringify(body); }
  const r = await fetch(path, opt);
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(j.error || r.statusText);
  return j;
}
async function load() {
  const st = await api('/api/state');
  S.games = st.games || []; S.sessions = st.sessions || []; S.settings = st.settings || {}; S.live = st.live; S.dataDir = st.dataDir;
  S.apps = st.apps || {};
  setupSideApps();
}

/* ---------------------------------------------------------------- sidebar apps (Discord, Spotify, YouTube, OBS | Streamlabs) */
const APP_COLOR = { discord: '#5865f2', spotify: '#1db954', youtube: '#ff0033', obs: '#a6a6b8', streamlabs: '#80f5d2' };
function setupSideApps() {
  $$('.side-app[data-app]').forEach(b => {
    const a = S.apps[b.dataset.app] || { installed: false }, name = a.name || b.textContent.trim();
    const split = !!b.closest('.side-split, .side-grid');
    b.hidden = !split && !a.installed;
    b.classList.toggle('missing', split && !a.installed);
    b.title = a.installed ? `Open ${name}${b.dataset.app === 'youtube' ? ' in your browser' : ''}` : `${name} is not installed`;
    if (b.dataset.app === 'discord') b.querySelector('span').textContent = name;
  });
  // the OBS half asks which one to open: OBS Studio or Streamlabs
  const ob = $('#side-quick [data-app=obs]'), any = S.apps.obs?.installed || S.apps.streamlabs?.installed;
  if (ob) { ob.classList.toggle('missing', !any); ob.title = any ? 'Open OBS Studio or Streamlabs' : 'OBS Studio and Streamlabs are not installed'; }
}
async function openSideApp(b, id = b.dataset.app) {
  const a = S.apps[id] || {};
  if (!a.installed || b.disabled) return;
  const name = a.name || b.textContent.trim();
  b.disabled = true;
  try {
    const r = await api('/api/sideapp/open', { id });
    if (r.running) toast(`${name} is already open`, 'Switch to it from the taskbar', null, APP_COLOR[id]);
    else toast(`Opening ${name}`, id === 'youtube' ? 'In your browser' : id === 'discord' || id === 'spotify' ? 'Starting it, or bringing it to the front' : 'Starting it…', null, APP_COLOR[id]);
  } catch (e) { toast(`Couldn't open ${name}`, e.message, null, '#ff453a'); }
  finally { setTimeout(() => { b.disabled = false; }, 1500); }
}

/* ---------------------------------------------------------------- formatting */
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const pad = n => String(n).padStart(2, '0');
const dkey = d => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
const startOfDay = d => new Date(d.getFullYear(), d.getMonth(), d.getDate());
function fmtDur(ms) {
  const m = Math.round(ms / 6e4);
  if (m < 1) return ms > 0 ? '<1m' : '0m';
  const h = Math.floor(m / 60);
  if (h >= 100) return `${h}h`;
  return h ? `${h}h ${m % 60}m` : `${m}m`;
}
function durHTML(ms) {
  const m = Math.round(ms / 6e4), h = Math.floor(m / 60);
  return h ? `${h}<small>h</small> ${m % 60}<small>m</small>` : `${m}<small>m</small>`;
}
function fmtClock(ms) { const s = Math.max(0, Math.floor(ms / 1000)); return `${Math.floor(s / 3600)}:${pad(Math.floor(s / 60) % 60)}:${pad(s % 60)}`; }
function fmtDate(ts, withTime) {
  const d = new Date(ts);
  const s = `${MONTHS[d.getMonth()]} ${d.getDate()}, ${d.getFullYear()}`;
  return withTime ? `${s} · ${pad(d.getHours())}:${pad(d.getMinutes())}` : s;
}
function ago(ts) {
  if (!ts) return '';
  const diff = Date.now() - ts;
  if (diff < 6e4) return 'just now';
  if (diff < 36e5) return `${Math.floor(diff / 6e4)}m ago`;
  const days = Math.round((startOfDay(new Date()) - startOfDay(new Date(ts))) / DAY);
  if (days === 0) return `${Math.floor(diff / 36e5)}h ago`;
  if (days === 1) return 'Yesterday';
  if (days < 30) return `${days} days ago`;
  return fmtDate(ts);
}
function fmtBytes(b) {
  if (!b) return '—';
  const u = ['B', 'KB', 'MB', 'GB', 'TB']; let i = 0;
  while (b >= 1024 && i < u.length - 1) { b /= 1024; i++; }
  return `${b.toFixed(i > 2 ? 1 : 0)} ${u[i]}`;
}
const gname = g => g.customName || g.name || g.fbName || 'Unknown';
// artwork fallback (metadata.ps1): cached cover/hero for games whose launcher gave none
const artUrl = (g, k) => `/api/art?id=${encodeURIComponent(g.id)}&k=${k}&f=${encodeURIComponent(k === 'hero' ? g.fbHero : g.fbCover)}&t=${TOKEN}`;
const iconUrl = id => { const g = S.games.find(x => x.id === id); return g && g.coverUrl && !g.iconFile ? g.coverUrl : `/api/icon?id=${encodeURIComponent(id)}&t=${TOKEN}`; };
const liconUrl = id => `/api/licon?id=${encodeURIComponent(id)}&t=${TOKEN}`;
const steamImg = (id, f) => `https://cdn.cloudflare.steamstatic.com/steam/apps/${id}/${f}`;
const steamImg2 = (id, f) => `https://shared.cloudflare.steamstatic.com/store_item_assets/steam/apps/${id}/${f}`;
const gameById = id => S.games.find(g => g.id === id);
const isRunning = id => S.live.running && S.live.running[id] != null;
const isLaunching = id => !isRunning(id) && S.live.launching && S.live.launching[id] != null;
const closeState = id => (S.live.closing && S.live.closing[id]) || '';
const isClosing = id => { const c = closeState(id); return !!c && !c.startsWith('failed'); };

function hashHue(s) { let h = 0; for (const c of String(s)) h = (h * 31 + c.charCodeAt(0)) >>> 0; return h % 360; }
const gameHue = g => COLORS[g.id] ?? hashHue(gname(g));

/* ---------------------------------------------------------------- statistics */
function aggregate(sessions, from = -Infinity, to = Infinity) {
  const now = Date.now();
  const per = new Map(), day = new Map(), dayG = new Map(), hours = new Array(24).fill(0), wd = new Array(7).fill(0), list = [];
  let total = 0;
  for (const s of sessions) {
    let end = s.end;
    const live = S.live.running && S.live.running[s.id] === s.start;
    if (live) end = Math.max(end, now);
    const a = Math.max(s.start, from), b = Math.min(end, to);
    if (b <= a) continue;
    const dur = b - a; total += dur;
    list.push({ id: s.id, start: s.start, end, dur: end - s.start, live, src: s.src });
    let p = per.get(s.id);
    if (!p) per.set(s.id, p = { ms: 0, count: 0, last: 0, first: Infinity, longest: 0 });
    p.ms += dur; p.count++; p.last = Math.max(p.last, end); p.first = Math.min(p.first, s.start); p.longest = Math.max(p.longest, end - s.start);
    for (let t = a; t < b;) {
      const d = new Date(t);
      const nh = new Date(d.getFullYear(), d.getMonth(), d.getDate(), d.getHours() + 1).getTime();
      const e = Math.min(b, nh), ms = e - t, k = dkey(d);
      day.set(k, (day.get(k) || 0) + ms);
      let g = dayG.get(k); if (!g) dayG.set(k, g = {}); g[s.id] = (g[s.id] || 0) + ms;
      hours[d.getHours()] += ms; wd[d.getDay()] += ms;
      t = e;
    }
  }
  list.sort((x, y) => y.start - x.start);
  return { per, day, dayG, hours, wd, list, total };
}
function streaks(day) {
  const keys = [...day.keys()].filter(k => day.get(k) > 0).sort();
  let longest = 0, run = 0, prev = null;
  for (const k of keys) {
    const d = new Date(k + 'T00:00');
    run = prev && Math.round((d - prev) / DAY) === 1 ? run + 1 : 1;
    longest = Math.max(longest, run); prev = d;
  }
  let current = 0; const c = startOfDay(new Date());
  if (!day.get(dkey(c))) c.setDate(c.getDate() - 1);
  while (day.get(dkey(c))) { current++; c.setDate(c.getDate() - 1); }
  return { current, longest, active: keys.length };
}
// software (Wallpaper Engine, SteamVR, soundtracks...) isn't tracked as playtime unless the user turns it on
function tracksTime(g) { return g.trackPlaytime != null ? !!g.trackPlaytime : !g.software; }
function compute() { S.stats = aggregate(S.sessions); }
const STORE = { steam: 'Steam', gog: 'GOG Galaxy', itch: 'itch.io', curseforge: 'CurseForge', modrinth: 'Modrinth', prism: 'Prism Launcher' };
// lifetime playtime: the launcher's own total (which already includes what Spectrum tracked) or Spectrum's, whichever is larger
function trackedMs(g) { const p = S.stats.per.get(g.id); return p ? p.ms : 0; }
function totalMs(g) { return Math.max(trackedMs(g), (g.storeMinutes || 0) * 6e4); }
function lastPlayed(g) { const p = S.stats.per.get(g.id); return Math.max(p ? p.last : 0, g.storeLastPlayed || 0); }

/* ---------------------------------------------------------------- covers & icons */
function letterHTML(g, cls = 'gen-letter') { return `<span class="${cls}">${esc(gname(g).replace(/^the\s+/i, '').charAt(0).toUpperCase())}</span>`; }
function genHTML(g, bgUrl) {
  const ic = iconUrl(g.id);
  return `<div class="cover-gen"><img class="gen-bg" src="${bgUrl || ic}" alt="" data-noerr>
    <div class="gen-lines"></div><img class="gen-icon" src="${ic}" alt="" data-letter></div>`;
}
function coverHTML(g) {
  if (g.coverUrl) return genHTML(g, g.coverUrl);
  if (g.source === 'steam' && g.appId) {
    const a = steamImg(g.appId, 'library_600x900.jpg'), b = steamImg2(g.appId, 'library_600x900.jpg');
    return `<img class="cover" src="${a}" data-fb="${b}" data-gid="${esc(g.id)}" alt="" loading="lazy" draggable="false">`;
  }
  if (g.fbCover) return g.fbCoverWide ? genHTML(g, artUrl(g, 'cover'))
    : `<img class="cover" src="${artUrl(g, 'cover')}" data-gid="${esc(g.id)}" alt="" loading="lazy" draggable="false">`;
  return genHTML(g);
}
// global image fallback chain
document.addEventListener('error', e => {
  const img = e.target;
  if (!(img instanceof HTMLImageElement)) return;
  if (img.dataset.fb) { const n = img.dataset.fb; delete img.dataset.fb; img.src = n; return; }
  if (img.classList.contains('cover')) {
    const g = gameById(img.dataset.gid);
    if (g) img.outerHTML = genHTML(g, g.appId ? steamImg(g.appId, 'header.jpg') : null);
    return;
  }
  if ('letter' in img.dataset) { const g = gameById(img.closest('[data-id]')?.dataset.id); if (g) img.outerHTML = letterHTML(g); else img.remove(); return; }
  if ('mini' in img.dataset) { const g = gameById(img.dataset.mini); img.outerHTML = `<span class="mini-letter" style="--gh:${g ? gameHue(g) : 200}">${esc((g ? gname(g) : '?').charAt(0))}</span>`; return; }
  if ('noerr' in img.dataset) { img.style.display = 'none'; }
}, true);
const miniIcon = g => `<img src="${iconUrl(g.id)}" data-mini="${esc(g.id)}" alt="" loading="lazy">`;

// dominant colour of each game's icon -> per-game accent
const colorQueue = new Set();
function queueColors() {
  for (const g of S.games) if (COLORS[g.id] == null) colorQueue.add(g.id);
  if (!queueColors.busy) drainColors();
}
async function drainColors() {
  queueColors.busy = true;
  const cv = document.createElement('canvas'); cv.width = cv.height = 32;
  const cx = cv.getContext('2d', { willReadFrequently: true });
  for (const id of [...colorQueue]) {
    colorQueue.delete(id);
    const img = new Image();
    const src = iconUrl(id); if (/^https?:/.test(src)) continue;   // remote thumbnails (no CORS): keep the name-based hue
    const ok = await new Promise(r => { img.onload = () => r(true); img.onerror = () => r(false); img.src = src; });
    let hue = null;
    if (ok) {
      cx.clearRect(0, 0, 32, 32); cx.drawImage(img, 0, 0, 32, 32);
      let d; try { d = cx.getImageData(0, 0, 32, 32).data; } catch { d = []; }
      let x = 0, y = 0, w = 0;
      for (let i = 0; i < d.length; i += 4) {
        if (d[i + 3] < 128) continue;
        const r = d[i] / 255, gg = d[i + 1] / 255, b = d[i + 2] / 255;
        const mx = Math.max(r, gg, b), mn = Math.min(r, gg, b), l = (mx + mn) / 2, c = mx - mn;
        if (c < .12) continue;
        const s = c / (1 - Math.abs(2 * l - 1));
        let h = mx === r ? ((gg - b) / c) % 6 : mx === gg ? (b - r) / c + 2 : (r - gg) / c + 4;
        h *= 60; const wt = s * (1 - Math.abs(l - .5) * 1.6) * c;
        x += Math.cos(h * Math.PI / 180) * wt; y += Math.sin(h * Math.PI / 180) * wt; w += wt;
      }
      if (w > 2) hue = Math.round((Math.atan2(y, x) * 180 / Math.PI + 360) % 360);
    }
    const g = gameById(id);
    COLORS[id] = hue ?? (g ? hashHue(gname(g)) : 200);
    $$(`[data-id="${CSS.escape(id)}"]`).forEach(el => el.style.setProperty('--gh', COLORS[id]));
    await sleep(5);
  }
  localStorage.setItem('spectrum.colors', JSON.stringify(COLORS));
  queueColors.busy = false;
  if (colorQueue.size) drainColors();   // ids queued while this pass was running
}

/* ---------------------------------------------------------------- heatmap */
function heatmap(day, { from, to, mono = false, hue = null, small = false, src = 'all' } = {}) {
  const today = startOfDay(new Date());
  to = startOfDay(to || today);
  from = startOfDay(from || new Date(to.getTime() - 364 * DAY));
  const start = new Date(from); start.setDate(start.getDate() - start.getDay());
  const weeks = Math.ceil((Math.round((to - start) / DAY) + 1) / 7);
  const nz = [];
  for (const [k, v] of day) { const d = new Date(k + 'T00:00'); if (v > 0 && d >= from && d <= to) nz.push(v); }
  nz.sort((a, b) => a - b);
  const q = nz.length >= 8 ? [nz[Math.floor(nz.length * .25)], nz[Math.floor(nz.length * .5)], nz[Math.floor(nz.length * .75)]] : [20 * 6e4, 60 * 6e4, 120 * 6e4];
  const lvl = v => !v ? 0 : v <= q[0] ? 1 : v <= q[1] ? 2 : v <= q[2] ? 3 : 4;
  let cells = '', months = '', lastM = -1;
  const tk = dkey(today);
  for (let c = 0; c < weeks; c++) {
    const top = new Date(start); top.setDate(start.getDate() + c * 7);
    if (top.getMonth() !== lastM) {
      if (c > 0 || top.getDate() <= 8) months += `<span style="grid-column:${c + 1}">${MONTHS[top.getMonth()]}</span>`;
      lastM = top.getMonth();
    }
    for (let r = 0; r < 7; r++) {
      const d = new Date(start); d.setDate(start.getDate() + c * 7 + r);
      const k = dkey(d), v = day.get(k) || 0, out = d < from || d > to || d > today;
      cells += `<i class="hm-cell l${lvl(v)}${out ? ' future' : ''}${k === tk ? ' today' : ''}" style="--c:${c};--r:${r}" data-k="${k}" data-v="${v}"></i>`;
    }
  }
  const style = `--weeks:${weeks};${hue != null ? `--hm-h:${hue};` : ''}`;
  const tone = mono ? (hue == null ? ' mono acc' : ' mono') : '';   // acc: cells take the theme's accent colour
  return `<div class="hm-wrap"><div class="hm${tone}${small ? ' small' : ''}" style="${style}" data-src="${src}">
      <div class="hm-months">${months}</div>
      <div class="hm-days"><span></span><span>Mon</span><span></span><span>Wed</span><span></span><span>Fri</span><span></span></div>
      <div class="hm-grid">${cells}</div></div>
    <div class="hm-foot"><span>${nz.length} active day${nz.length === 1 ? '' : 's'}</span>
      <div class="hm-legend${tone}" style="${hue != null ? `--hm-h:${hue}` : ''}">Less ${[0, 1, 2, 3, 4].map(l => `<i class="hm-cell l${l}"></i>`).join('')} More</div></div></div>`;
}

/* Activity heatmap panel: game filter, streaks and a year picker with yearly totals.
   Read-only: everything is derived from S.sessions; the filter lives in memory (S.actGame) and is never saved. */
const fmtHours = ms => { const h = ms / 36e5; return (h > 0 && h < 10 ? h.toFixed(1) : Math.round(h).toLocaleString()) + 'h'; };
function hmPanel(from, to, A) {
  const played = [...S.stats.per.entries()].filter(([, p]) => p.ms > 0).sort((a, b) => b[1].ms - a[1].ms);
  const gid = S.actGame && played.some(([id]) => id === S.actGame) ? S.actGame : 'all';
  const ses = gid === 'all' ? S.sessions : S.sessions.filter(s => s.id === gid);
  const H = gid === 'all' ? A : aggregate(ses, from.getTime(), to.getTime() + DAY);   // the shown range
  const L = gid === 'all' ? S.stats : aggregate(ses);                                  // all time, for streaks and years
  S.actDayG = H.dayG; S.actHm = { from, to, A };
  const st = streaks(L.day), inRange = streaks(H.day);
  const yt = new Map([[new Date().getFullYear(), 0]]);
  for (const [k, v] of L.day) { const y = +k.slice(0, 4); yt.set(y, (yt.get(y) || 0) + v); }
  const years = [...yt.keys()].sort((a, b) => b - a);
  const lastMs = [...L.day].reduce((t, [k, v]) => { const d = new Date(k + 'T00:00'); return d > Date.now() - 365 * DAY ? t + v : t; }, 0);
  const g = gid === 'all' ? null : gameById(gid) || { id: gid, name: gid };
  const days = n => `${n} day${n === 1 ? '' : 's'}`;
  const stat = (lbl, val, sub) => `<div class="hm-stat"><span>${lbl}</span><b>${val}</b><em>${sub}</em></div>`;
  const yb = (v, lbl, ms) => `<button type="button" class="hm-year${String(S.range) === String(v) ? ' on' : ''}" data-hmyear="${v}"><b>${lbl}</b><span>${fmtHours(ms)}</span></button>`;
  return `<div class="panel fade-up hm-panel" id="hm-panel" style="--d:3">
    <div class="hm-head"><h3>Play contributions <span class="muted" style="letter-spacing:0;text-transform:none;font-weight:500">${P.rainbow ? 'Rainbow mode' : 'Accent mode'} · hover a day for details</span></h3>
      <label class="select hm-game"><svg><use href="#i-gamepad"/></svg><select id="hm-game">
        <option value="all"${gid === 'all' ? ' selected' : ''}>All games</option>
        ${played.map(([id]) => `<option value="${esc(id)}"${id === gid ? ' selected' : ''}>${esc(gname(gameById(id) || { name: id }))}</option>`).join('')}</select></label></div>
    <div class="hm-stats">
      ${stat(S.range === 'last' ? 'Past 12 months' : `Total in ${S.range}`, fmtHours(H.total), `${days(inRange.active)} active${g ? ` · ${esc(gname(g))}` : ''}`)}
      ${stat('Current streak', days(st.current), st.current ? 'keep it going' : 'play today to start one')}
      ${stat('Longest streak', days(st.longest), `${days(inRange.longest)} ${S.range === 'last' ? 'in the past year' : `in ${S.range}`}`)}
    </div>
    <div class="hm-body">${heatmap(H.day, { from, to, mono: !P.rainbow, src: gid === 'all' ? 'all' : 'game' })}
      <div class="hm-years" role="group" aria-label="Year">${yb('last', 'Past year', lastMs)}${years.map(y => yb(y, y, yt.get(y))).join('')}</div></div>
  </div>`;
}
function hmTipHTML(cell) {
  const v = +cell.dataset.v, k = cell.dataset.k, d = new Date(k + 'T00:00');
  let html = `<b>${v ? fmtDur(v) + ' played' : 'No play time'}</b><span class="tg">${WDAYS[d.getDay()]}, ${MONTHS[d.getMonth()]} ${d.getDate()}, ${d.getFullYear()}</span>`;
  const per = cell.closest('#hm-panel') && S.actDayG && S.actDayG.get(k);   // per-game split of that day (Activity page only)
  if (v && per) {
    const all = Object.entries(per).sort((a, b) => b[1] - a[1]), tops = all.slice(0, 3);
    html += tops.map(([id, ms]) => { const g = gameById(id) || { id, name: id };
      return `<div class="tg hm-tip-g" style="--gh:${gameHue(g)}"><i></i>${esc(gname(g))} <span>${fmtDur(ms)}</span></div>`; }).join('');
    if (all.length > 3) html += `<div class="tg">+${all.length - 3} more game${all.length - 3 === 1 ? '' : 's'}</div>`;
  }
  return html;
}
$('#main').addEventListener('change', e => {
  if (e.target.id !== 'hm-game' || !S.actHm) return;
  S.actGame = e.target.value;
  const { from, to, A } = S.actHm, el = $('#hm-panel');
  if (el) el.outerHTML = hmPanel(from, to, A);
});
$('#main').addEventListener('click', e => {
  const b = e.target.closest('[data-hmyear]'); if (!b) return;
  if (String(S.range) !== b.dataset.hmyear) { S.range = b.dataset.hmyear; go('activity'); }
});

/* ---------------------------------------------------------------- sidebar */
function updateSidebar() {
  $$('.nav button').forEach(b => b.classList.toggle('active', b.dataset.view === (S.view === 'game' ? 'library' : S.view)));
  const act = $('.nav button.active'), ink = $('.nav-ink');
  if (act) { ink.style.transform = `translateY(${act.offsetTop}px)`; ink.style.height = act.offsetHeight + 'px'; }
  $('#nav-count').textContent = libGames().filter(g => !g.hidden).length || '';

  // week sparkline
  const bars = [], t = startOfDay(new Date());
  let tot = 0, max = 1;
  for (let i = 6; i >= 0; i--) { const d = new Date(t); d.setDate(t.getDate() - i); const v = S.stats.day.get(dkey(d)) || 0; tot += v; max = Math.max(max, v); bars.push([d, v]); }
  $('#week-total').textContent = fmtDur(tot);
  const wb = $('#week-bars');
  if (wb.children.length !== 7) wb.innerHTML = bars.map((_, k) => `<i style="--k:${k};--v:0%"></i>`).join('');
  bars.forEach(([d, v], k) => {
    const el = wb.children[k];
    el.dataset.d = WDAYS[d.getDay()].charAt(0);
    el.dataset.tip = `<b>${fmtDur(v)}</b><span class="tg">${WDAYS[d.getDay()]}, ${MONTHS[d.getMonth()]} ${d.getDate()}</span>`;
    el.classList.toggle('zero', !v);
    requestAnimationFrame(() => el.style.setProperty('--v', (v ? Math.max(8, v / max * 100) : 6) + '%'));
  });

  // now playing
  const np = $('#now-playing');
  const ids = Object.keys(S.live.running || {});
  if (!ids.length) { np.hidden = true; np.innerHTML = ''; return; }
  const key = ids.map(id => id + ':' + isClosing(id)).join('|');
  if (np.dataset.key === key && !np.hidden) return;
  np.dataset.key = key; np.hidden = false;
  np.innerHTML = `<div class="np-label"><i class="live-dot"></i>NOW PLAYING</div>` + ids.map(id => {
    const g = gameById(id); if (!g) return '';
    return `<div class="np-row" data-open="${esc(id)}">${miniIcon(g)}<div style="min-width:0"><div class="np-name">${esc(gname(g))}</div><div class="np-time"${isClosing(id) ? '>Closing…' : ` data-timer="${esc(id)}">${fmtClock(Date.now() - S.live.running[id])}`}</div></div>
      <button class="np-stop" data-stop="${esc(id)}" title="Close game"${isClosing(id) ? ' disabled' : ''}><svg><use href="#i-power"/></svg></button></div>`;
  }).join('');
}

/* ---------------------------------------------------------------- navigation with view transitions */
function go(view, params = {}) {
  const update = () => {
    Object.assign(S, params); S.view = view;
    render(true);
    $('#main').scrollTop = 0;
    if (view === 'launchers') refreshLaunchers(!S.launchers);
    if (view === 'free') loadFree();
    if (view === 'settings') loadAppSettings();
  };
  hideMenu();
  if (document.startViewTransition && !P.calm) {
    const t = document.startViewTransition(update);
    t.finished.finally(() => { $$('.card-inner').forEach(el => el.style.viewTransitionName = ''); S.morphId = null; });
  } else update();
}
function openGame(id, fromEl) {
  $$('.card-inner').forEach(el => el.style.viewTransitionName = '');
  const inner = fromEl && fromEl.querySelector('.card-inner');
  if (inner) inner.style.viewTransitionName = 'hero-cover';
  go('game', { gameId: id });
}

function render(full) {
  compute();
  updateSidebar();
  const main = $('#main');
  const html = { library: viewLibrary, game: viewGame, launchers: viewLaunchers, free: viewFree, activity: viewActivity, settings: viewSettings }[S.view]();
  main.innerHTML = html;
  afterRender(main, full);
}
function afterRender(root, full) {
  // animate bars & counters in after mount
  requestAnimationFrame(() => requestAnimationFrame(() => {
    $$('[data-w]', root).forEach(el => el.style.width = el.dataset.w);
    $$('[data-h]', root).forEach(el => el.style.height = el.dataset.h);
  }));
  $$('[data-count]', root).forEach(countUp);
  const grid = $('.grid', root);
  if (grid) setTimeout(() => grid.classList.remove('animate'), 1400);
  queueColors();
}
function countUp(el) {
  const target = +el.dataset.count, kind = el.dataset.kind, t0 = performance.now(), dur = P.calm ? 0 : 900;
  const fmt = v => kind === 'dur' ? durHTML(v) : Math.round(v).toLocaleString();
  const step = now => {
    const p = dur ? Math.min(1, (now - t0) / dur) : 1, e = 1 - Math.pow(1 - p, 3);
    el.innerHTML = fmt(target * e);
    if (p < 1) requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
}

/* ---------------------------------------------------------------- LIBRARY */
// Minecraft instances live in the Launchers tab only, not in the Library
const LAUNCHER_SRC = new Set(['curseforge', 'modrinth', 'prism', 'minecraft']);
const libGames = () => S.games.filter(g => !LAUNCHER_SRC.has(g.source));
function visibleGames() {
  const q = S.query.trim().toLowerCase();
  if (LAUNCHER_SRC.has(S.filter)) S.filter = 'all';
  let list = libGames().filter(g => P.showHidden || !g.hidden);
  if (S.filter === 'fav') list = list.filter(g => g.favorite);
  else if (S.filter === 'played') list = list.filter(g => totalMs(g) > 0 || lastPlayed(g) > 0);
  else if (S.filter !== 'all') list = list.filter(g => g.source === S.filter);
  if (q) list = list.filter(g => [gname(g), g.publisher, g.engine, SRC[g.source]].some(x => x && x.toLowerCase().includes(q)));
  const ms = totalMs;
  const by = {
    recent: (a, b) => lastPlayed(b) - lastPlayed(a) || gname(a).localeCompare(gname(b)),
    most:   (a, b) => ms(b) - ms(a) || gname(a).localeCompare(gname(b)),
    name:   (a, b) => gname(a).localeCompare(gname(b)),
    added:  (a, b) => (b.addedAt || 0) - (a.addedAt || 0),
    size:   (a, b) => (b.sizeBytes || 0) - (a.sizeBytes || 0),
  }[P.sort] || (() => 0);
  return list.sort((a, b) => (isRunning(b.id) - isRunning(a.id)) || by(a, b));
}
const cardState = g => `${isRunning(g.id)}|${isLaunching(g.id)}|${isClosing(g.id)}`;
function cardHTML(g, i) {
  const st = S.stats.per.get(g.id), run = isRunning(g.id);
  const vt = S.morphId === g.id ? 'view-transition-name:hero-cover' : '';
  return `<div class="card${run ? ' running' : ''}${isLaunching(g.id) ? ' launching' : ''}${g.hidden ? ' hidden-game' : ''}" data-id="${esc(g.id)}" data-state="${cardState(g)}" style="--i:${i};--gh:${gameHue(g)}">
    <div class="card-inner" style="${vt}">${coverHTML(g)}<div class="shine"></div>
      <div class="card-top">${run ? `<span class="badge running-pill"><i class="live-dot"></i>Playing</span>` : `<span class="badge src-${g.source}">${SRC[g.source] || g.source}</span>`}
        ${g.favorite ? '<svg class="card-fav"><use href="#i-star"/></svg>' : ''}
        ${run ? `<button class="card-stop${isClosing(g.id) ? ' busy' : ''}" data-act="stop" title="${isClosing(g.id) ? 'Closing…' : 'Close game'}"><svg><use href="#i-power"/></svg></button>` : ''}</div>
      <button class="card-play" data-act="play" title="Play"><svg><use href="#i-play"/></svg></button>
      <div class="card-foot"><div class="card-name">${esc(gname(g))}</div>
        <div class="card-sub"><span>${run ? `<span data-timer="${esc(g.id)}">${fmtClock(Date.now() - S.live.running[g.id])}</span>` : totalMs(g) ? fmtDur(totalMs(g)) : 'Not played'}</span><span>${run ? '' : ago(lastPlayed(g))}</span></div></div>
    </div></div>`;
}
function gridHTML() {
  const list = visibleGames();
  if (!S.games.length) return emptyHTML();
  if (!list.length) return `<div class="empty"><div class="big-icon"><svg><use href="#i-search"/></svg></div><h2>No matches</h2><p>Nothing in your library matches that filter.</p></div>`;
  return `<div class="grid animate" id="grid">${list.map(cardHTML).join('')}</div>`;
}
function emptyHTML() {
  return `<div class="empty"><div class="big-icon"><svg><use href="#i-gamepad"/></svg></div>
    <h2>Your library is empty</h2><p>Scan your PC for Steam, Epic, GOG and Ubisoft games, or add a games folder in Settings.</p>
    <button class="btn primary" data-act="scan"><svg><use href="#i-radar"/></svg>Scan for games</button></div>`;
}
function viewLibrary() {
  const h = new Date().getHours();
  const greet = h < 5 ? 'Late night session?' : h < 12 ? 'Good morning' : h < 18 ? 'Good afternoon' : 'Good evening';
  const month = aggregate(S.sessions, new Date(new Date().getFullYear(), new Date().getMonth(), 1).getTime()).total;
  const lib = libGames();
  const recent = lib.filter(g => !g.hidden && lastPlayed(g)).sort((a, b) => lastPlayed(b) - lastPlayed(a)).slice(0, 8);
  const counts = {}; lib.forEach(g => { if (P.showHidden || !g.hidden) counts[g.source] = (counts[g.source] || 0) + 1; });
  const favs = lib.filter(g => g.favorite && (P.showHidden || !g.hidden)).length;
  const chip = (k, label, n) => `<button class="chip${S.filter === k ? ' active' : ''}" data-filter="${k}">${label}${n != null ? ` <b>${n}</b>` : ''}</button>`;
  return `<section class="view">
    <div class="page-head fade-up"><div><h1>${greet}. <span class="grad">Ready to play?</span></h1>
      <p>${lib.length} games in your library · ${fmtDur(month)} played this month</p></div>
      <div class="head-actions"><button class="btn" data-act="addexe"><svg><use href="#i-plus"/></svg>Add game</button>
      <button class="btn" data-act="scan"><svg><use href="#i-refresh"/></svg>Rescan</button></div></div>
    ${recent.length ? `<div class="section-title fade-up" style="--d:1">Jump back in</div>
      <div class="strip">${recent.map((g, i) => wideHTML(g, i)).join('')}</div>` : ''}
    <div class="toolbar fade-up" style="--d:2">
      <label class="search"><svg><use href="#i-search"/></svg><input id="q" placeholder="Search games, publishers, engines…" value="${esc(S.query)}" spellcheck="false"><kbd>Ctrl F</kbd></label>
      <div class="chips">${chip('all', 'All', lib.filter(g => P.showHidden || !g.hidden).length)}${favs ? chip('fav', '★ Favorites', favs) : ''}${chip('played', 'Played')}
        ${Object.keys(SRC).filter(k => counts[k]).map(k => chip(k, SRC[k], counts[k])).join('')}</div>
      <label class="select" style="margin-left:auto"><svg><use href="#i-sort"/></svg><select id="sort">
        ${[['recent', 'Recently played'], ['most', 'Most played'], ['name', 'Name A–Z'], ['added', 'Recently added'], ['size', 'Install size']].map(([v, l]) => `<option value="${v}"${P.sort === v ? ' selected' : ''}>${l}</option>`).join('')}
      </select></label>
    </div>
    <div id="grid-wrap">${gridHTML()}</div></section>`;
}
function wideHTML(g, i) {
  const st = S.stats.per.get(g.id);
  const bg = g.appId ? `<img class="wbg" src="${steamImg(g.appId, 'library_hero.jpg')}" data-fb="${steamImg(g.appId, 'header.jpg')}" alt="" data-noerr>`
                     : g.fbHero ? `<img class="wbg" src="${artUrl(g, 'hero')}" alt="" data-noerr>`
                     : `<img class="wbg blur" src="${iconUrl(g.id)}" alt="" data-noerr>`;
  return `<div class="wide" data-id="${esc(g.id)}" data-open="${esc(g.id)}" style="--i:${i};--gh:${gameHue(g)}">${bg}
    <div class="wide-body"><img class="wicon" src="${iconUrl(g.id)}" alt="" data-noerr><div class="wide-title">${esc(gname(g))}</div>
      <div class="wide-meta"><span>${isRunning(g.id) ? '<span style="color:#6dffa0">● Playing now</span>' : ago(lastPlayed(g))}</span><span>${totalMs(g) ? fmtDur(totalMs(g)) + ' total' : ''}</span></div></div>
    <button class="wide-play" data-act="play" title="Play"><svg><use href="#i-play"/></svg></button></div>`;
}
function refreshGrid() {
  const w = $('#grid-wrap'); if (!w) return;
  w.innerHTML = gridHTML();
  afterRender(w);
}

/* ---------------------------------------------------------------- GAME DETAIL */
function playZoneHTML(g) {
  if (isRunning(g.id)) return `<button class="play-big running" data-act="play" style="--gh:${gameHue(g)}"><span class="glow"></span><i class="live-dot"></i>PLAYING <span class="timer" data-timer="${esc(g.id)}">${fmtClock(Date.now() - S.live.running[g.id])}</span></button>
    <button class="btn danger stop-game${isClosing(g.id) ? ' busy' : ''}" data-act="stop" title="Close the game"${isClosing(g.id) ? ' disabled' : ''}><svg><use href="#i-power"/></svg>${isClosing(g.id) ? 'Closing…' : 'Close game'}</button>`;
  return `<button class="play-big${isLaunching(g.id) ? ' launching' : ''}" data-act="play" style="--gh:${gameHue(g)}"><span class="glow"></span><svg><use href="#i-play"/></svg>${isLaunching(g.id) ? 'LAUNCHING' : 'PLAY'}</button>`;
}
function viewGame() {
  const g = gameById(S.gameId);
  if (!g) { S.view = 'library'; return viewLibrary(); }
  const mine = S.sessions.filter(s => s.id === g.id);
  const A = aggregate(mine);
  const p = A.per.get(g.id) || { ms: 0, count: 0, last: 0, longest: 0, first: 0 };
  const st = streaks(A.day);
  const hue = gameHue(g);
  const heroBg = g.appId
    ? `<img class="hero-bg" src="${steamImg(g.appId, 'library_hero.jpg')}" data-fb="${steamImg2(g.appId, 'library_hero.jpg')}" alt="" data-noerr>`
    : g.fbHero ? `<img class="hero-bg" src="${artUrl(g, 'hero')}" alt="" data-noerr>`
    : `<div class="hero-gen"></div><img class="hero-bg blur" src="${iconUrl(g.id)}" alt="" data-noerr style="opacity:.55">`;
  const tags = [
    `<span class="tag src-${g.source}">${SRC[g.source] || g.source}</span>`,
    g.mc && g.mc.version && `<span class="tag">⛏ ${esc(g.mc.version)}</span>`,
    g.mc && g.mc.loader && `<span class="tag">${esc(g.mc.loader)}</span>`,
    g.mc && g.mc.mods ? `<span class="tag">${g.mc.mods} mods</span>` : '',
    g.mc && g.mc.pack && `<span class="tag">📦 ${esc(g.mc.pack)}</span>`,
    !g.mc && g.engine && `<span class="tag">⚙ ${esc(g.engine)}</span>`,
    g.publisher && `<span class="tag">${esc(g.publisher)}</span>`,
    g.version && `<span class="tag">v${esc(g.version)}</span>`,
    g.sizeBytes ? `<span class="tag">${fmtBytes(g.sizeBytes)}</span>` : '',
  ].filter(Boolean).join('');
  const kv = [
    ['Source', SRC[g.source] || g.source], ['Engine', g.engine || 'Unknown'], ['Publisher', g.publisher || '—'], ['Version', g.version || '—'],
    ['Description', g.description || '—'], ['Install size', fmtBytes(g.sizeBytes)], ['Executable', g.exe ? `<code>${esc(g.exe)}</code>` : '—'],
    ['Folder', g.dir ? `<code>${esc(g.dir)}</code>` : '—'], ['Launches via', g.launch?.type === 'uri' ? `<code>${esc(g.launch.target)}</code>` : 'Executable'],
    ['Exe size', fmtBytes(g.exeSize)], ['Added', g.addedAt ? fmtDate(g.addedAt) : '—'],
    g.mc && ['Minecraft', esc(g.mc.version || '—')], g.mc && ['Mod loader', esc(g.mc.loader || 'Vanilla')], g.mc && ['Mods', String(g.mc.mods ?? 0)],
    g.mc && g.mc.pack && ['Modpack', esc(g.mc.pack)], g.launch?.hint && ['How it starts', esc(g.launch.hint)],
    g.appId && ['Steam App ID', `<code>${esc(g.appId)}</code>`], g.copyright && ['Copyright', esc(g.copyright)],
  ].filter(Boolean);
  // details the launcher didn't give, from the artwork fallback (Steam store / SteamGridDB)
  const fm = g.fbMeta || {};
  for (const r of kv) {
    if (r[0] === 'Publisher' && !g.publisher && fm.publisher) r[1] = esc(fm.publisher);
    if (r[0] === 'Description' && !g.description && fm.description) r[1] = esc(fm.description);
  }
  kv.push(...[
    fm.developer && ['Developer', esc(fm.developer)], fm.genres && ['Genres', esc(fm.genres)], fm.released && ['Released', esc(fm.released)],
    !g.appId && g.fbAppId && ['Steam match', `<code>${esc(g.fbAppId)}</code>`],
    g.fbCover && ['Artwork', g.fbSource === 'steamgriddb' ? 'SteamGridDB' : 'Steam store'],
  ].filter(Boolean));
  return `<section class="detail" data-id="${esc(g.id)}" style="--gh:${hue}">
    <div class="hero">${heroBg}
      <button class="btn hero-back" data-act="back"><svg><use href="#i-back"/></svg>Library</button>
      <div class="hero-content">
        <div class="hero-cover" data-id="${esc(g.id)}">${coverHTML(g)}</div>
        <div class="hero-info"><h1>${esc(gname(g))}</h1><div class="tags">${tags}</div>
          <div class="hero-actions"><span id="play-zone">${playZoneHTML(g)}</span>
            <button class="btn icon${g.favorite ? ' on' : ''}" data-act="fav" title="Favorite"><svg><use href="#i-star${g.favorite ? '' : '-o'}"/></svg></button>
            <button class="btn icon" data-act="folder" title="Open install folder"><svg><use href="#i-folder"/></svg></button>
            <button class="btn icon" data-act="rename" title="Rename"><svg><use href="#i-edit"/></svg></button>
            <button class="btn icon" data-act="hide" title="${g.hidden ? 'Unhide' : 'Hide'}"><svg><use href="#i-${g.hidden ? 'eye' : 'eye-off'}"/></svg></button>
            <button class="btn icon danger" data-act="remove" title="Remove from library"><svg><use href="#i-trash"/></svg></button>
          </div></div></div></div>
    <div class="detail-body">
      <div class="tiles">
        ${tile(0, 'i-clock', 'Time played', Math.max(p.ms, (g.storeMinutes || 0) * 6e4), 'dur',
          g.storeMinutes != null ? `${STORE[g.storeSource] || 'Launcher'} ${fmtDur(g.storeMinutes * 6e4)} · Spectrum ${fmtDur(p.ms)}` : 'Tracked by Spectrum', 1)}
        ${g.storeTwoWeeks ? tile(5, 'i-activity', 'Last 2 weeks', g.storeTwoWeeks * 6e4, 'dur', `reported by ${STORE[g.storeSource] || 'the launcher'}`, 2) : ''}
        ${tile(1, 'i-play', 'Sessions', p.count, 'int', p.count ? `avg ${fmtDur(p.ms / p.count)}` : 'No sessions yet', 2)}
        ${tile(2, 'i-flame', 'Longest session', p.longest, 'dur', p.longest ? 'single sitting' : '—', 3)}
        ${tile(3, 'i-activity', 'Last played', null, null, p.last || g.storeLastPlayed ? fmtDate(Math.max(p.last, g.storeLastPlayed || 0), true) : 'Never', 4, ago(Math.max(p.last, g.storeLastPlayed || 0)) || '—')}
        ${tile(4, 'i-check', 'Day streak', st.current, 'int', `best ${st.longest} day${st.longest === 1 ? '' : 's'}`, 5)}
      </div>
      <div class="panel fade-up" style="--d:3"><h3>Play activity <span class="muted" style="letter-spacing:0;text-transform:none;font-weight:500">${fmtDur(p.ms)} over ${st.active} day${st.active === 1 ? '' : 's'}</span></h3>
        ${heatmap(A.day, { mono: true, hue, src: 'game' })}</div>
      <div class="two-col">
        <div class="panel fade-up" style="--d:4"><h3>Details</h3><div class="kv">${kv.map(([k, v]) => `<div>${k}</div><div>${v}</div>`).join('')}</div></div>
        <div class="panel fade-up" style="--d:5"><h3>Recent sessions</h3>${sessionsHTML(A.list.slice(0, 12), false)}</div>
      </div></div></section>`;
}
function tile(k, icon, label, value, kind, hint, d, text) {
  const val = value == null ? `<span style="font-size:20px">${esc(text)}</span>` : `<span data-count="${value}" data-kind="${kind}">0</span>`;
  return `<div class="tile fade-up" style="--k:${k};--d:${d}"><div class="lbl"><svg><use href="#${icon}"/></svg>${label}</div><div class="val">${val}</div><div class="hint">${esc(hint)}</div></div>`;
}
function sessionsHTML(list, withName = true) {
  if (!list.length) return `<p class="muted">No sessions recorded yet. Launch the game from here (or just play it — Spectrum notices running games) and your time shows up automatically.</p>`;
  return `<div class="sessions">${list.map((s, i) => {
    const g = gameById(s.id) || { id: s.id, name: s.id };
    return `<div class="srow" data-open="${esc(s.id)}" data-id="${esc(s.id)}" style="--i:${i};--gh:${gameHue(g)}">${miniIcon(g)}
      <div style="min-width:0"><div class="t">${withName ? esc(gname(g)) : fmtDate(s.start)}</div><div class="s">${withName ? fmtDate(s.start, true) : `${pad(new Date(s.start).getHours())}:${pad(new Date(s.start).getMinutes())} – ${s.live ? 'now' : `${pad(new Date(s.end).getHours())}:${pad(new Date(s.end).getMinutes())}`}`}</div></div>
      <div class="d${s.live ? ' live' : ''}">${s.src ? `<span class="via" title="Played outside Spectrum - imported from ${esc(STORE[s.src] || s.src)}">via ${esc(STORE[s.src] || s.src)}</span>` : ''}${s.live ? `<span data-timer="${esc(s.id)}">${fmtClock(Date.now() - s.start)}</span>` : fmtDur(s.dur)}</div></div>`;
  }).join('')}</div>`;
}

/* ---------------------------------------------------------------- LAUNCHERS */
function launcherGames(l) { return S.games.filter(g => (l.sources || []).includes(g.source) && (P.showHidden || !g.hidden)); }
function launcherCard(l, i) {
  const games = launcherGames(l);
  const time = games.reduce((t, g) => t + totalMs(g), 0);
  const last = games.reduce((m, g) => Math.max(m, lastPlayed(g)), 0);
  const open = S.lexpand && S.lexpand.has(l.id);
  const top = [...games].sort((a, b) => lastPlayed(b) - lastPlayed(a) || totalMs(b) - totalMs(a)).slice(0, open ? Infinity : l.kind === 'minecraft' ? 4 : 3);
  const unit = l.kind === 'minecraft' ? (l.id === 'minecraft' ? 'edition' : 'instances') : 'games';
  return `<div class="lcard${l.running ? ' running' : ''}" data-lid="${esc(l.id)}" style="--lc:${l.color};--i:${i}">
    <div class="lc-head">
      <div class="lc-icon"><img src="${liconUrl(l.id)}" alt="" data-noerr></div>
      <div style="min-width:0;flex:1"><div class="lc-name">${esc(l.name)}</div>
        <div class="lc-status">${l.running ? '<i class="live-dot"></i>Running' : '<i class="dot"></i>Installed'}</div></div>
      <button class="btn icon" data-lact="folder" title="Show in Explorer"><svg><use href="#i-folder"/></svg></button>
    </div>
    <div class="lc-stats">
      <div><b>${games.length}</b><span>${unit}</span></div>
      <div><b>${time ? fmtDur(time) : '—'}</b><span>played</span></div>
      <div><b>${last ? ago(last) : '—'}</b><span>last played</span></div>
    </div>
    ${top.length ? `<div class="lc-list">${top.map(g => `<div class="lc-row" data-open="${esc(g.id)}" data-id="${esc(g.id)}" style="--gh:${gameHue(g)}">${miniIcon(g)}
        <div style="min-width:0;flex:1"><div class="t">${esc(gname(g))}</div><div class="s">${g.mc ? esc([g.mc.version, g.mc.loader].filter(Boolean).join(' · ')) : esc(ago(lastPlayed(g)) || 'not played')}</div></div>
        <span class="d">${isRunning(g.id) ? '<span style="color:#6dffa0">● playing</span>' : totalMs(g) ? fmtDur(totalMs(g)) : ''}</span>
        <button class="lc-play" data-act="play" title="Play"><svg><use href="#i-play"/></svg></button></div>`).join('')}</div>`
      : `<p class="muted lc-empty">${l.sources && l.sources.length ? 'No games found yet — try a rescan.' : 'Spectrum doesn’t read this launcher’s library yet, but you can open it from here.'}</p>`}
    <div class="lc-actions"><button class="btn primary" data-lact="open"><svg><use href="#i-play"/></svg>Open ${esc(l.name.replace(/ (App|Launcher|Games Launcher)$/, ''))}</button>
      ${games.length > (l.kind === 'minecraft' ? 4 : 3) ? `<button class="btn" data-lact="games">${open ? 'Show less' : `Show all ${games.length}`}</button>` : ''}${l.running ? `<button class="btn" data-lact="close" title="Close this launcher"><svg><use href="#i-power"/></svg>Close</button>` : ''}</div>
  </div>`;
}
function launchersHTML(animate) {
  const L = S.launchers;
  if (!L) return `<div class="empty"><div class="big-icon"><svg><use href="#i-radar"/></svg></div><h2>Looking for launchers…</h2></div>`;
  const inst = L.filter(l => l.installed), missing = L.filter(l => !l.installed);
  const mc = inst.filter(l => l.kind === 'minecraft'), stores = inst.filter(l => l.kind !== 'minecraft');
  let i = 0;
  return `<div class="${animate ? 'animate' : ''}">
    ${stores.length ? `<div class="section-title">Game stores</div><div class="lgrid">${stores.map(l => launcherCard(l, i++)).join('')}</div>` : ''}
    ${mc.length ? `<div class="section-title" style="margin-top:26px">Minecraft</div><div class="lgrid">${mc.map(l => launcherCard(l, i++)).join('')}</div>` : ''}
    ${missing.length ? `<div class="section-title" style="margin-top:26px">Not installed</div><div class="lmissing">${missing.map(l => `<span style="--lc:${l.color}"><i></i>${esc(l.name)}</span>`).join('')}</div>` : ''}
  </div>`;
}
function viewLaunchers() {
  const L = S.launchers || [];
  const inst = L.filter(l => l.installed).length, run = L.filter(l => l.running).length;
  return `<section class="view">
    <div class="page-head fade-up"><div><h1>Launchers <span class="grad">in one place</span></h1>
      <p>${S.launchers ? `${inst} installed · ${run} running` : 'Detecting launchers…'} · Minecraft instances from CurseForge, Modrinth and Prism show up in your library</p></div>
      <div class="head-actions"><button class="btn danger" data-lall title="Close every running launcher and its background helpers"><svg><use href="#i-power"/></svg>Close all launchers</button>
      <button class="btn" data-act="scan"><svg><use href="#i-refresh"/></svg>Rescan</button></div></div>
    <div id="launchers-wrap">${launchersHTML(true)}</div></section>`;
}
async function refreshLaunchers(animate) {
  try {
    const r = await api('/api/launchers');
    const first = !S.launchers;
    const sig = JSON.stringify(r.launchers);
    if (!first && !animate && sig === S.launchersSig) return;   // nothing changed: leave the page alone (no re-render every 5 s)
    S.launchersSig = sig;
    S.launchers = r.launchers;
    $('#nav-lcount').textContent = S.launchers.filter(l => l.installed).length || '';
    if (S.view !== 'launchers') return;
    const w = $('#launchers-wrap'); if (!w) return;
    w.innerHTML = launchersHTML(first || animate);
    const p = $('.page-head p'); if (p) p.innerHTML = `${S.launchers.filter(l => l.installed).length} installed · ${S.launchers.filter(l => l.running).length} running · Minecraft instances from CurseForge, Modrinth and Prism show up in your library`;
    queueColors();
  } catch { /* backend busy */ }
}
setInterval(() => { if (S.view === 'launchers' && !document.hidden) refreshLaunchers(false); }, 5000);
async function launcherAction(act, id) {
  const l = (S.launchers || []).find(x => x.id === id); if (!l) return;
  if (act === 'open') {
    try { await api('/api/launcher/open', { id }); toast(`Opening ${l.name}`, l.running ? 'Bringing it to the front' : 'Starting the launcher…', null, l.color); setTimeout(() => refreshLaunchers(false), 2500); }
    catch (e) { toast(`Couldn't open ${l.name}`, e.message, null, '#ff453a'); }
  } else if (act === 'folder') api('/api/launcher/folder', { id });
  else if (act === 'close') {
    try {
      const result = await api('/api/launchers/closeall', { include: [id] });
      toast(`Closing ${l.name}…`, '', null, '#ff9f0a');
      setTimeout(() => refreshLaunchers(false), 2000);
    } catch (e) { toast(`Couldn't close ${l.name}`, e.message, null, '#ff453a'); }
  }
  else if (act === 'games') {
    S.lexpand = S.lexpand || new Set();
    if (l.kind !== 'minecraft') { S.filter = l.sources[0]; return go('library'); }
    S.lexpand.has(id) ? S.lexpand.delete(id) : S.lexpand.add(id);
    const w = $('#launchers-wrap'); if (w) { w.innerHTML = launchersHTML(false); queueColors(); }
  }
}

/* Close all launchers: confirm (listing what will close), then the service closes them in the background */
let closingLaunchers = false;
async function closeAllLaunchers() {
  if (closingLaunchers) return toast('Already closing launchers', 'Give it a few seconds', null, '#ff9f0a');
  let plan;
  try { plan = await api('/api/launchers/closeplan'); } catch (e) { return toast("Couldn't read launchers", e.message, null, '#ff453a'); }
  const L = plan.launchers || [];
  if (!L.length) return toast('No launchers are running', 'Nothing to close', null, '#8b90a5');
  const inc = new Set();
  const draw = () => {
    const rows = L.map(l => {
      const busy = l.games && l.games.length, on = !busy || inc.has(l.id);
      return `<label class="tl-row${on ? ' on' : ''}${busy ? '' : ' static'}" data-lcl="${esc(l.id)}">
        ${busy ? `<input type="checkbox" ${on ? 'checked' : ''}><i class="tl-box"><svg><use href="#i-check"/></svg></i>` : `<img class="tl-av" src="${liconUrl(l.id)}" alt="" data-noerr>`}
        <div class="tl-txt"><b>${esc(l.name)}${busy ? ' <em class="tl-tag adm">Game running</em>' : ''}</b>
          <span>${busy ? `${esc(l.games.join(', '))} is running. Closing ${esc(l.name)} may close or disconnect it. Tick to close it anyway.` : 'Will be closed, with its background helpers'}</span></div></label>`;
    }).join('');
    const n = L.filter(l => !(l.games && l.games.length) || inc.has(l.id)).length;
    toolModal('lclose', `${toolHead('power', 'Close launchers', 'Select which launchers to close. Each gets a clean shutdown first; anything still running after a few seconds is ended. Games and anti-cheat are never touched.')}
      <div class="tl-list">${rows}</div>
      <div class="tl-foot"><div class="tl-total">${n ? `Close <b>${n}</b> launcher${n === 1 ? '' : 's'}` : '<span class="muted">Nothing selected</span>'}</div>
        <button class="btn" data-tclose>Cancel</button><button class="btn danger tl-danger" data-lgo ${n ? '' : 'disabled'}><svg><use href="#i-power"/></svg>Close</button></div>`);
    const card = modal.querySelector('.tool-card');
    card.addEventListener('change', e => { const r = e.target.closest('[data-lcl]'); if (!r) return; e.target.checked ? inc.add(r.dataset.lcl) : inc.delete(r.dataset.lcl); draw(); });
    card.querySelector('[data-lgo]').addEventListener('click', run);
  };
  const run = async () => {
    closeModal(); closingLaunchers = true;
    toast('Closing launchers…', 'This takes a few seconds', null, '#ff9f0a');
    try {
      const { id } = await api('/api/launchers/closeall', { include: [...inc] });
      const j = await toolWait(id);
      if (j.status === 'error') throw new Error(j.error);
      const r = j.result.launchers || [];
      const closed = r.filter(x => x.result === 'closed'), skipped = r.filter(x => x.result === 'skipped'), partial = r.filter(x => x.result === 'partial');
      toast(closed.length ? `Closed ${closed.map(x => x.name).join(', ')}` : 'No launchers were closed',
        [skipped.length ? `Skipped ${skipped.map(x => `${x.name} (${x.detail})`).join(', ')}` : '', partial.length ? `${partial.map(x => x.name).join(', ')}: ${partial[0].detail}` : ''].filter(Boolean).join(' · ') || 'All done',
        null, partial.length ? '#ff9f0a' : '#30d158');
    } catch (e) { toast("Couldn't close launchers", e.message, null, '#ff453a'); }
    closingLaunchers = false;
    refreshLaunchers(false);
  };
  draw();
}

/* ---------------------------------------------------------------- Epic account (playtime) + start with Windows */
function epicStatusText() {
  const e = S.epic;
  if (!e) return 'Checking…';
  return e.connected ? `Connected${e.name ? ` as <b>${esc(e.name)}</b>` : ''}. Your Epic playtime is pulled in every 5 minutes, including time played from the Epic launcher.`
    : 'Epic only keeps playtime on its servers. Connect your Epic account to pull it in, including time played from the Epic launcher.';
}
function epicButtons() {
  const e = S.epic;
  if (!e) return '';
  return e.connected ? '<button class="btn" data-epic="disconnect">Disconnect</button>' : '<button class="btn primary" data-epic="connect">Connect Epic account</button>';
}
async function loadAppSettings() {
  try { S.startup = (await api('/api/startup', {})).on; const c = $('#ap-startup'); if (c) c.checked = S.startup; } catch {}
  try { S.epic = await api('/api/epic', {}); } catch { S.epic = { connected: false }; }
  const st = $('#epic-status'), bt = $('#epic-btns'); if (st) st.innerHTML = epicStatusText(); if (bt) bt.innerHTML = epicButtons();
}
function connectEpic() {
  api('/api/epic', { action: 'login' }).catch(() => {});
  modal.innerHTML = (`<div class="modal-card epic-card"><h3>Connect your Epic account</h3>
    <ol class="epic-steps"><li>Sign in on the Epic Games page that just opened in your browser.</li>
      <li>Epic then shows a short page of text. Copy the code after <b>"authorizationCode"</b> (32 letters and numbers), or copy the whole page.</li>
      <li>Paste it here and press Connect.</li></ol>
    <input class="epic-code" id="epic-code" placeholder="Paste the authorization code" spellcheck="false" autocomplete="off">
    <p class="muted" style="font-size:12px;margin-top:10px">Spectrum never sees your password. It keeps only a sign-in token, encrypted for your Windows account, so it can read your playtime. Disconnect any time in Settings. <a href="#" data-epic="relogin">Open the sign-in page again</a></p>
    <div class="row"><button class="btn" data-close>Cancel</button><button class="btn primary" data-epic="submit">Connect</button></div></div>`);
  modal.hidden = false;
  modal.onclick = e => { if (e.target === modal || e.target.closest('[data-close]')) closeModal(); };
  $('#epic-code').onkeydown = e => { if (e.key === 'Enter') $('[data-epic=submit]')?.click(); };
  setTimeout(() => $('#epic-code')?.focus(), 50);
}
document.addEventListener('click', async e => {
  const b = e.target.closest('[data-epic]'); if (!b) return;
  e.preventDefault();
  const a = b.dataset.epic;
  if (a === 'connect') return connectEpic();
  if (a === 'relogin') return api('/api/epic', { action: 'login' }).catch(() => {});
  if (a === 'disconnect') { S.epic = await api('/api/epic', { action: 'disconnect' }); loadAppSettings(); return toast('Epic account disconnected'); }
  if (a === 'submit') {
    const code = ($('#epic-code')?.value || '').trim(); if (!code) return;
    b.disabled = true; b.textContent = 'Connecting…';
    try {
      const r = await api('/api/epic', { action: 'connect', code });
      S.epic = r; closeModal(); load().then(() => render()).then(loadAppSettings);
      toast(`Connected to Epic${r.name ? ` as ${r.name}` : ''}`, 'Your Epic playtime has been pulled in', null, '#30d158');
    } catch (err) { b.disabled = false; b.textContent = 'Connect'; toast("Couldn't connect", err.message, null, '#ff453a'); }
  }
});
/* ---------------------------------------------------------------- FREE GAMES
   Top 10 free-to-keep giveaways this week (Epic Games Store + GamerPower: Steam, GOG, itch.io, Epic, IndieGala...),
   what Epic gives away next, and Steam's most played free-to-play games. Fetched by the service, cached for an hour. */
const FG_STORE = { epic: '#e8e8e8', steam: '#66c0f4', gog: '#b57cff', itch: '#fa5c5c', ubisoft: '#3d8bff', prime: '#00a8e1', ea: '#ff4b4b', drmfree: '#ffd60a', other: '#8b90a5' };
let freeTimer = null;
function ownedKeys() { const s = new Set(); for (const g of S.games) { for (const n of [g.name, g.customName]) if (n) s.add(n.toLowerCase().replace(/[^a-z0-9]/g, '')); } return s; }
function fgLeft(ts) {
  if (!ts) return '';
  const ms = ts - Date.now(); if (ms <= 0) return 'Ended';
  const d = Math.floor(ms / 864e5), h = Math.floor(ms / 36e5) % 24, m = Math.floor(ms / 6e4) % 60;
  return d ? `${d}d ${h}h left` : h ? `${h}h ${m}m left` : `${m}m left`;
}
function fgCard(g, i, owned, kind) {
  const own = owned.has((g.title || '').toLowerCase().replace(/[^a-z0-9]/g, ''));
  const until = kind === 'next' ? (g.starts ? `Free from ${fmtDate(g.starts)}` : 'Coming soon') : g.ends ? `Free until ${fmtDate(g.ends)}` : kind === 'f2p' ? 'Free to play' : 'Free to keep';
  return `<div class="fg-card fade-up${own ? ' owned' : ''}" style="--i:${i};--sc:${FG_STORE[g.store] || FG_STORE.other}" data-fid="${esc(g.id)}">
    <div class="fg-img">${g.image ? `<img src="${esc(g.image)}" alt="" loading="lazy" data-noerr>` : ''}
      ${kind === 'top' ? `<span class="fg-rank">${i + 1}</span>` : ''}
      <span class="fg-store">${esc(g.storeName || g.store)}</span>${own ? '<span class="fg-owned"><svg><use href="#i-check"/></svg>Owned</span>' : ''}</div>
    <div class="fg-body"><div class="fg-title" title="${esc(g.title)}">${esc(g.title)}</div>
      <div class="fg-meta">${g.worth ? `<s>${esc(g.worth)}</s>` : ''}<b>${kind === 'next' ? 'Soon' : 'Free'}</b>
        <span class="fg-until" ${g.ends && kind !== 'next' ? `data-fends="${g.ends}"` : ''}>${esc(until)}${g.ends && kind !== 'next' ? ` · ${fgLeft(g.ends)}` : ''}</span></div>
      <button class="btn ${kind === 'next' ? '' : 'primary'} fg-get" data-fget="${esc(g.id)}"><svg><use href="#i-ext"/></svg>${kind === 'next' ? 'View' : kind === 'f2p' ? 'Open in Steam' : 'Get it free'}</button></div></div>`;
}
function freeHTML() {
  const F = S.free, d = F && F.data;
  if (!d) return F && F.error ? `<div class="empty"><h2>Couldn't load free games</h2><p class="muted">${esc(F.error)}</p></div>`
    : `<div class="fg-grid">${Array.from({ length: 10 }, (_, i) => `<div class="fg-card skel" style="--i:${i}"><div class="fg-img"></div><div class="fg-body"><i></i><i></i></div></div>`).join('')}</div>`;
  const owned = ownedKeys(), now = Date.now(), live = l => (l || []).filter(g => !g.ends || g.ends > now);
  if (S.freeMore) return freeMoreHTML(d, owned, live);
  d.top = live(d.top); d.more = live(d.more); d.next = (d.next || []).filter(g => !g.ends || g.ends > now);
  while (d.top.length < 10 && d.more.length) d.top.push(d.more.shift());
  return `${d.errors && d.errors.length ? `<p class="muted fg-warn">Some stores couldn't be reached: ${esc(d.errors.join(' · '))}</p>` : ''}
    <div class="section-title">Top 10 free games this week</div>
    <div class="fg-grid">${(d.top || []).map((g, i) => fgCard(g, i, owned, 'top')).join('') || '<p class="muted">No giveaways found right now.</p>'}</div>
    <div class="fg-more-row"><button class="btn primary" data-fmore><svg><use href="#i-gift"/></svg>More games · ${(d.top.length + d.more.length + (d.f2p || []).length)}</button></div>
    ${(d.next || []).length ? `<div class="section-title" style="margin-top:28px">Coming next on Epic</div><div class="fg-grid small">${d.next.map((g, i) => fgCard(g, i, owned, 'next')).join('')}</div>` : ''}
    ${(d.f2p || []).length ? `<div class="section-title" style="margin-top:28px">Most played free-to-play on Steam</div><div class="fg-grid small">${d.f2p.map((g, i) => fgCard(g, i, owned, 'f2p')).join('')}</div>` : ''}
    ${(d.more || []).length ? `<div class="section-title" style="margin-top:28px">More giveaways</div><div class="fg-grid small">${d.more.map((g, i) => fgCard(g, i, owned, 'more')).join('')}</div>` : ''}
    <p class="muted fg-credit">Giveaways from the Epic Games Store and <a href="#" data-fcredit>GamerPower</a> · Steam charts from the Steam store${d.fetched ? ` · updated ${ago(d.fetched)}` : ''}</p>`;
}
function freeMoreHTML(d, owned, live) {
  const give = [...live(d.top), ...live(d.more)], f2p = d.f2p || [];
  const q = (S.freeQ || '').toLowerCase().trim(), chip = S.freeChip || 'all';
  const match = g => !q || (g.title || '').toLowerCase().includes(q);
  const epic = give.filter(g => g.store === 'epic' && match(g)), steamG = give.filter(g => g.store === 'steam' && match(g)),
    other = give.filter(g => g.store !== 'epic' && g.store !== 'steam' && match(g)), sf = f2p.filter(match),
    next = (d.next || []).filter(match);
  const n = { all: epic.length + steamG.length + other.length + sf.length + next.length, epic: epic.length + next.length, steam: steamG.length + sf.length, other: other.length };
  const sec = (title, list, kind, show) => show && list.length ? `<div class="section-title" style="margin-top:24px">${title} <span class="muted">· ${list.length}</span></div><div class="fg-grid small">${list.map((g, i) => fgCard(g, i, owned, kind)).join('')}</div>` : '';
  const any = n[chip];
  return `<div class="fg-static"><div class="fg-toolbar">
      <button class="fg-back" data-fless><svg><use href="#i-back"/></svg>Top 10</button>
      <div class="fg-seg" role="tablist">${[['all', 'All'], ['epic', 'Epic'], ['steam', 'Steam'], ['other', 'Other giveaways']].map(([k, l]) => `<button class="${chip === k ? 'active' : ''}" data-fchip="${k}" role="tab">${l}<b>${n[k]}</b></button>`).join('')}</div>
      <label class="search fg-search"><svg><use href="#i-search"/></svg><input type="search" placeholder="Search free games" value="${esc(S.freeQ || '')}" spellcheck="false" data-fsearch></label>
    </div>
    ${sec('Epic Games: free this week', epic, 'more', chip === 'all' || chip === 'epic')}
    ${sec('Epic Games: coming next', next, 'next', chip === 'all' || chip === 'epic')}
    ${sec('Steam: free to keep', steamG, 'more', chip === 'all' || chip === 'steam')}
    ${sec('Steam: top 30 free-to-play (always free)', sf, 'f2p', chip === 'all' || chip === 'steam')}
    ${sec('Other giveaways: GOG, itch.io, IndieGala and more', other, 'more', chip === 'all' || chip === 'other')}
    ${any ? '' : '<p class="muted" style="margin-top:24px">Nothing matches.</p>'}
    <p class="muted fg-credit">Giveaways from the Epic Games Store and <a href="#" data-fcredit>GamerPower</a> · Steam charts from the Steam store${d.fetched ? ` · updated ${ago(d.fetched)}` : ''}</p></div>`;
}
function viewFree() {
  return `<section class="view">
    <div class="page-head fade-up"><div><h1>Free games <span class="grad">this week</span></h1>
      <p>Games you can keep for free right now on Epic, Steam, GOG, itch.io and more</p></div>
      <div class="head-actions"><button class="btn" data-frefresh><svg><use href="#i-refresh"/></svg>Refresh</button></div></div>
    <div id="free-wrap">${freeHTML()}</div></section>`;
}
async function loadFree(refresh) {
  clearTimeout(freeTimer);
  S.free = S.free || {};
  try {
    const r = await api(`/api/free${refresh ? '?refresh=1' : ''}`);
    S.free.data = r.data || S.free.data; S.free.error = null;
    if (r.loading) freeTimer = setTimeout(() => loadFree(), 1200);
    $('[data-frefresh]')?.classList.toggle('busy', !!r.loading);
  } catch (e) { S.free.error = e.message; }
  if (S.view === 'free') { const w = $('#free-wrap'); if (w) w.innerHTML = freeHTML(); }
}
$('#main').addEventListener('input', e => {
  const s = e.target.closest('[data-fsearch]'); if (!s) return;
  S.freeQ = s.value; const pos = s.selectionStart; $('#free-wrap').innerHTML = freeHTML();
  const n = $('[data-fsearch]'); if (n) { n.focus(); n.setSelectionRange(pos, pos); }
});
setInterval(() => { if (S.view === 'free' && S.free && S.free.data && Date.now() - S.free.data.fetched > 3600000) loadFree(); }, 300000);
setInterval(() => { $$('[data-fends]').forEach(el => { const t = +el.dataset.fends; el.textContent = `Free until ${fmtDate(t)} · ${fgLeft(t)}`; }); }, 60000);
$('#main').addEventListener('click', e => {
  const g = e.target.closest('[data-fget]');
  if (g) { e.stopPropagation(); return api('/api/free/open', { id: g.dataset.fget }).then(() => toast('Opening in your browser', '', null, '#30d158')).catch(err => toast("Couldn't open it", err.message, null, '#ff453a')); }
  if (e.target.closest('[data-frefresh]')) return loadFree(true);
  if (e.target.closest('[data-fmore]')) { S.freeMore = true; $('#free-wrap').innerHTML = freeHTML(); $('#main').scrollTop = 0; return; }
  if (e.target.closest('[data-fless]')) { S.freeMore = false; $('#free-wrap').innerHTML = freeHTML(); $('#main').scrollTop = 0; return; }
  const ch = e.target.closest('[data-fchip]'); if (ch) { S.freeChip = ch.dataset.fchip; $('#free-wrap').innerHTML = freeHTML(); return; }
  if (e.target.closest('[data-fcredit]')) { e.preventDefault(); return api('/api/free/open', { id: 'gamerpower' }).catch(() => {}); }
});

/* ---------------------------------------------------------------- ACTIVITY */
function viewActivity() {
  const years = [...new Set(S.sessions.map(s => new Date(s.start).getFullYear()))].sort((a, b) => b - a);
  const today = startOfDay(new Date());
  let from, to, label;
  if (S.range === 'last') { to = today; from = new Date(today.getTime() - 364 * DAY); label = 'in the past year'; }
  else { const y = +S.range; from = new Date(y, 0, 1); to = new Date(y, 11, 31); label = `in ${y}`; }
  const A = aggregate(S.sessions, from.getTime(), new Date(to.getTime() + DAY).getTime());
  S.actDayG = A.dayG;
  const st = streaks(A.day);
  const allSt = streaks(S.stats.day);
  const top = [...A.per.entries()].sort((a, b) => b[1].ms - a[1].ms).slice(0, 8);
  const topG = top[0] && gameById(top[0][0]);
  const maxTop = top[0] ? top[0][1].ms : 1;
  const wdMax = Math.max(1, ...A.wd), hMax = Math.max(1, ...A.hours);
  const order = [1, 2, 3, 4, 5, 6, 0];
  const busiest = A.wd.indexOf(Math.max(...A.wd));
  const lifetime = S.games.reduce((t, g) => t + totalMs(g), 0);
  const lifeTop = [...S.games].sort((a, b) => totalMs(b) - totalMs(a)).find(g => totalMs(g) > 0);
  return `<section class="view">
    <div class="page-head fade-up"><div><h1>Activity <span class="grad">overview</span></h1><p>${fmtDur(A.total)} played ${label}</p></div>
      <label class="select"><svg><use href="#i-clock"/></svg><select id="range">
        <option value="last"${S.range === 'last' ? ' selected' : ''}>Past 12 months</option>
        ${years.map(y => `<option value="${y}"${String(S.range) === String(y) ? ' selected' : ''}>${y}</option>`).join('')}</select></label></div>
    <div class="tiles">
      ${tile(0, 'i-clock', 'Total played', A.total, 'dur', `${(A.total / 36e5 / Math.max(1, st.active)).toFixed(1)}h per active day`, 1)}
      ${tile(1, 'i-play', 'Sessions', A.list.length, 'int', A.list.length ? `avg ${fmtDur(A.total / A.list.length)}` : '—', 2)}
      ${tile(2, 'i-activity', 'Active days', st.active, 'int', `of ${Math.round((to - from) / DAY) + 1} days`, 3)}
      ${tile(3, 'i-flame', 'Current streak', allSt.current, 'int', `longest ${allSt.longest} day${allSt.longest === 1 ? '' : 's'}`, 4)}
      ${tile(4, 'i-star', 'Most played', null, null, topG ? fmtDur(top[0][1].ms) : '—', 5, topG ? gname(topG) : '—')}
      ${tile(5, 'i-gamepad', 'Lifetime, all launchers', lifetime, 'dur', lifeTop ? `top: ${gname(lifeTop)} · ${fmtDur(totalMs(lifeTop))}` : 'nothing played yet', 6)}
    </div>
    ${hmPanel(from, to, A)}
    <div class="two-col">
      <div class="panel fade-up" style="--d:4"><h3>Top games</h3>
        ${top.length ? `<div class="bars">${top.map(([id, p], i) => { const g = gameById(id) || { id, name: id };
          return `<div class="bar-row" data-open="${esc(id)}" data-id="${esc(id)}" style="--i:${i};--gh:${gameHue(g)}">${miniIcon(g)}<div style="min-width:0"><div class="bar-name">${esc(gname(g))}</div><div class="bar-track"><div class="bar-fill" data-w="${(p.ms / maxTop * 100).toFixed(1)}%"></div></div></div><div class="bar-val">${fmtDur(p.ms)}</div></div>`; }).join('')}</div>`
          : '<p class="muted">Play something and your top games will appear here.</p>'}</div>
      <div style="display:flex;flex-direction:column;gap:18px">
        <div class="panel fade-up" style="--d:5"><h3>By weekday <span class="muted" style="letter-spacing:0;text-transform:none;font-weight:500">${A.total ? `${WDAYS[busiest]} is your big day` : ''}</span></h3>
          <div class="vbars" style="--n:7;--step:45">${order.map((d, k) => `<div class="vbar" data-tip="<b>${fmtDur(A.wd[d])}</b><span class='tg'>${WDAYS[d]}</span>"><i class="${A.wd[d] ? '' : 'zero'}" style="--k:${k}" data-h="${A.wd[d] ? Math.max(4, A.wd[d] / wdMax * 100) : 3}%"></i><span>${WDAYS[d]}</span></div>`).join('')}</div></div>
        <div class="panel fade-up" style="--d:6"><h3>Time of day</h3>
          <div class="vbars hours" style="--n:24;--step:14;height:110px">${A.hours.map((v, h) => `<div class="vbar" data-tip="<b>${fmtDur(v)}</b><span class='tg'>${pad(h)}:00 – ${pad((h + 1) % 24)}:00</span>"><i class="${v ? '' : 'zero'}" style="--k:${h}" data-h="${v ? Math.max(4, v / hMax * 100) : 3}%"></i><span>${h % 6 === 0 ? pad(h) : ''}</span></div>`).join('')}</div></div>
      </div></div>
    <div class="panel fade-up" style="--d:7;margin-top:18px"><h3>Recent sessions</h3>${sessionsHTML(A.list.slice(0, 15))}</div>
  </section>`;
}

/* ---------------------------------------------------------------- SETTINGS */
function viewSettings() {
  const s = S.settings, stores = s.stores || {};
  const sw = (id, on) => `<label class="switch"><input type="checkbox" id="${id}"${on ? ' checked' : ''}><i></i></label>`;
  const row = (title, sub, ctrl) => `<div class="set-row"><div class="l"><b>${title}</b><span>${sub}</span></div>${ctrl}</div>`;
  const tab = S.setTab || 'general';
  const tabs = `<div class="set-tabs fade-up" style="--d:1">${[['general', 'General', 'i-settings'], ['themes', 'Themes', 'i-palette']].map(([k, l, ic]) =>
    `<button data-settab="${k}" class="${tab === k ? 'active' : ''}"><svg><use href="#${ic}"/></svg>${l}</button>`).join('')}</div>`;
  if (tab === 'themes') return viewThemes(tabs, sw, row);
  return `<section class="view">
    <div class="page-head fade-up"><div><h1>Settings</h1><p>${s.lastScan ? `Last scan ${ago(s.lastScan)}` : 'Not scanned yet'} · ${S.games.length} games</p></div>
      <button class="btn primary" data-act="scan"><svg><use href="#i-radar"/></svg>Scan now</button></div>
    ${tabs}
    <div class="settings-grid">
      <div class="panel fade-up" style="--d:1"><h3>Game folders <button class="btn" data-act="addfolder"><svg><use href="#i-plus"/></svg>Add folder</button></h3>
        <p class="muted" style="margin-top:-4px">Every sub-folder is treated as one game. Spectrum picks the best executable, then reads its version info and detects the engine.</p>
        ${(s.folders || []).map(f => `<div class="folder-row"><svg><use href="#i-folder"/></svg><span title="${esc(f)}">${esc(f)}</span><button data-rmfolder="${esc(f)}" title="Remove"><svg><use href="#i-x"/></svg></button></div>`).join('') || '<p class="muted">No folders yet. Store libraries are still scanned.</p>'}
      </div>
      <div class="panel fade-up" style="--d:2"><h3>Store libraries</h3>
        ${row('Steam', 'Every library folder, plus Steam\'s own lifetime playtime', sw('st-steam', stores.steam !== false))}
        ${row('Epic Games', 'Installed games from Epic Games Launcher manifests', sw('st-epic', stores.epic !== false))}
        ${row('GOG Galaxy', 'Games registered by GOG installers', sw('st-gog', stores.gog !== false))}
        ${row('Ubisoft Connect', 'Installs registered by Ubisoft Connect', sw('st-ubisoft', stores.ubisoft !== false))}
        ${row('EA app', 'Games installed by the EA app (and older Origin installs)', sw('st-ea', stores.ea !== false))}
        ${row('Battle.net', 'Blizzard and Activision games installed through Battle.net', sw('st-battlenet', stores.battlenet !== false))}
        ${row('Xbox / Microsoft Store', 'PC Game Pass and Microsoft Store games', sw('st-xbox', stores.xbox !== false))}
        ${row('itch.io', 'Games installed by the itch app, with its covers and playtime', sw('st-itch', stores.itch !== false))}
        ${row('Minecraft launchers', 'Instances and modpacks from CurseForge, Modrinth App, Prism Launcher and the official launcher', sw('st-minecraft', stores.minecraft !== false))}
        ${row('Launcher playtime', `Pulls playtime from Steam, GOG Galaxy, itch.io and Minecraft launchers every 5 minutes. Time played while Spectrum was closed appears in your heatmap marked “via Steam”, “via itch.io” and so on. Last synced ${S.live.syncAt ? ago(S.live.syncAt) : 'never'}.`,
          `<button class="btn" data-act="sync"><svg><use href="#i-refresh"/></svg>Sync now</button>`)}
      </div>
      <div class="panel fade-up" style="--d:3"><h3>App</h3>
        ${row('Close button hides to the tray', 'Closing the window keeps Spectrum running next to the clock, so playtime is still tracked. Click the tray icon to bring it back; right-click it and choose Quit Spectrum to close it. Turn this off to quit when you close the window.', sw('ap-tray', s.closeToTray !== false))}
        ${row('Start Spectrum with Windows', 'Starts hidden in the tray when you sign in, so games you open from Steam, Epic or any other launcher are tracked even if you never open Spectrum.', sw('ap-startup', !!S.startup))}
        ${row('Epic Games playtime', `<span id="epic-status">${epicStatusText()}</span>`, `<span id="epic-btns">${epicButtons()}</span>`)}
      </div>
      <div class="panel fade-up" style="--d:4"><h3>Library & data</h3>
        ${row('Show hidden games', 'Hidden games appear dimmed in the library', sw('p-hidden', P.showHidden))}
        ${row('Restore removed games', `${(s.ignored || []).length} game(s) removed from the library`, `<button class="btn" data-act="restore">Restore</button>`)}
        ${row('SteamGridDB API key', 'Optional. Covers for games that Steam\'s store doesn\'t have. Get a free key at steamgriddb.com &rsaquo; Preferences &rsaquo; API. Without it, missing art and details come from Steam\'s store only.',
          `<input type="password" class="epic-code" id="ap-sgdb" style="width:240px" placeholder="Not set" value="${esc(s.steamGridDbKey || '')}" spellcheck="false" autocomplete="off">`)}
        ${row('Data folder', esc(S.dataDir), `<button class="btn" data-act="opendata"><svg><use href="#i-folder"/></svg>Open</button>`)}
        ${row('Quit Spectrum', 'Stops playtime tracking and closes the launcher', `<button class="btn danger" data-act="quit"><svg><use href="#i-power"/></svg>Quit</button>`)}
      </div>
    </div></section>`;
}

function viewThemes(tabs, sw, row) {
  const cur = THEMES.find(x => x.id === P.theme) || THEMES[0];
  const preview = th => `<div class="tprev" data-theme="${th.id}" style="--hue-base:${th.hue};--hue:0">
      <div class="tp-side"><i class="tp-logo"></i><i></i><i></i><i></i></div>
      <div class="tp-main"><b class="tp-title"></b><div class="tp-cards"><i></i><i></i><i></i></div><div class="tp-panel"><i></i><i></i></div></div>
      ${th.fx === 'petals' ? '<span class="tp-petal" style="left:70%;top:18%"></span><span class="tp-petal" style="left:35%;top:62%"></span>' : ''}
      ${th.fx && th.fx !== 'petals' ? [[72, 14], [38, 58], [88, 70], [55, 30], [20, 82]].map(([x, y]) => `<span class="tp-fx tp-${th.fx}" style="left:${x}%;top:${y}%"></span>`).join('') : ''}
    </div>`;
  return `<section class="view">
    <div class="page-head fade-up"><div><h1>Settings</h1><p>Theme: <b>${esc(cur.name)}</b> · changes save automatically</p></div></div>
    ${tabs}
    <div class="theme-grid">${THEMES.map((th, i) => `<button class="tcard${th.id === P.theme ? ' active' : ''}" data-theme-pick="${th.id}" style="--i:${i}">
        ${preview(th)}
        <div class="tc-info"><div><b>${esc(th.name)}</b><span>${esc(th.desc)}</span></div>${th.id === P.theme ? '<i class="tc-check"><svg><use href="#i-check"/></svg></i>' : ''}</div>
      </button>`).join('')}</div>
    <div class="panel fade-up" style="--d:3;margin-top:22px"><h3>Customize</h3>
      ${row('RGB cycle', 'Continuously sweep the accent through the spectrum', sw('p-rgb', P.rgb))}
      ${row('Cycle speed', `${P.speed}s per loop`, `<input type="range" id="p-speed" min="3" max="60" value="${P.speed}">`)}
      ${row('Accent hue', 'Base colour, also used when the cycle is off. Picking a theme resets it to the theme’s own.', `<input type="range" class="hue" id="p-hue" min="0" max="359" value="${P.hue}">`)}
      ${row('Rainbow heatmap', 'Colour the activity graph across the spectrum', sw('p-rainbow', P.rainbow))}
      ${row('Card size', `${P.card}px`, `<input type="range" id="p-card" min="130" max="280" value="${P.card}">`)}
      ${row('Reduce motion', 'Turn off animations and transitions', sw('p-calm', P.calm))}
    </div></section>`;
}

/* ---------------------------------------------------------------- scanning */
async function runScan() {
  const ov = $('#scan'), list = $('#scan-jobs'), bar = $('#scan-progress'), tick = $('#scan-ticker'), ring = $('.scan-ring');
  ov.hidden = false; ov.classList.remove('out'); ring.classList.remove('done');
  $('#scan-title').textContent = 'Scanning your PC for games'; $('#scan-sub').textContent = 'Reading store libraries and game folders…';
  bar.style.width = '0%'; tick.innerHTML = '';
  try {
    const { jobs } = await api('/api/scan/jobs');
    list.innerHTML = jobs.map((j, i) => `<li data-i="${i}"><span class="st"></span><span class="lbl">${esc(j.label)}</span><span class="n"></span></li>`).join('');
    let found = 0;
    for (let i = 0; i < jobs.length; i++) {
      const li = list.children[i]; li.classList.add('active'); li.scrollIntoView({ block: 'nearest' });
      const r = await api('/api/scan/run', { key: jobs[i].key });
      found += r.found;
      li.classList.replace('active', 'done'); li.querySelector('.st').innerHTML = '<svg><use href="#i-check"/></svg>';
      li.querySelector('.n').textContent = r.found ? `${r.found} found` : 'none';
      bar.style.width = ((i + 1) / jobs.length * 92) + '%';
      for (const n of r.names || []) { tick.innerHTML = `<span>+ ${esc(n)}</span>`; await sleep(110); }
    }
    const res = await api('/api/scan/commit');
    bar.style.width = '100%'; ring.classList.add('done');
    $('#scan-title').textContent = `${res.total} games in your library`;
    $('#scan-sub').textContent = `${res.added} new · ${res.removed} no longer found`;
    tick.innerHTML = '<span>Scan complete ✓</span>';
    await load();
    await sleep(1300);
  } catch (e) { toast('Scan failed', e.message, null, '#ff453a'); }
  ov.classList.add('out'); await sleep(350); ov.hidden = true;
  go(S.view === 'game' ? 'library' : S.view);
}

/* ---------------------------------------------------------------- actions */
async function launch(id) {
  const g = gameById(id); if (!g) return;
  if (isRunning(id)) { toast(gname(g), 'is already running — time is being tracked', g); return; }
  try {
    S.live = await api('/api/launch', { id });
    toast(g.launch?.hint ? `Opening ${g.publisher || SRC[g.source]}` : `Launching ${gname(g)}`,
      g.launch?.hint || (g.launch?.type === 'uri' ? `Handing off to ${SRC[g.source]}…` : 'Starting game…'), g);
    softRefresh();
  } catch (e) { toast('Could not launch', e.message, g, '#ff453a'); }
}
function closeGame(id) {
  const g = gameById(id); if (!g || !isRunning(id)) return;
  if (isClosing(id)) return toast(gname(g), 'is already closing…', g);
  modalConfirm(`Close “${gname(g)}”?`, 'Spectrum asks the game to quit, like clicking its X. Games without anti-cheat are force-closed if they are still open after a few seconds; anti-cheat games are never forced. Anything you haven’t saved in the game may be lost. Your play session is saved either way.', async () => {
    try { S.live = await api('/api/close', { id }); toast(`Closing ${gname(g)}`, 'Asking the game to quit…', g); softRefresh(); }
    catch (e) { toast('Could not close game', e.message, g, '#ff453a'); }
  }, 'Close game');
}
async function patchGame(id, patch) {
  const g = await api('/api/game', { id, ...patch });
  const i = S.games.findIndex(x => x.id === id); if (i >= 0) S.games[i] = g;
  return g;
}
async function act(name, id, el) {
  const g = id && gameById(id);
  switch (name) {
    case 'play': return launch(id);
    case 'stop': return closeGame(id);
    case 'back': S.morphId = S.gameId; return go('library');
    case 'scan': return runScan();
    case 'fav': { const n = await patchGame(id, { favorite: !g.favorite }); toast(n.favorite ? 'Added to favorites' : 'Removed from favorites', gname(n), n); return rerender(); }
    case 'track': { const on = !tracksTime(g); const n = await patchGame(id, { trackPlaytime: on }); toast(on ? 'Tracking playtime' : 'Not tracking playtime', on ? gname(n) : ` is treated as software`, n); await load(); return rerender(); }
    case 'hide': { const n = await patchGame(id, { hidden: !g.hidden }); toast(n.hidden ? 'Game hidden' : 'Game visible again', gname(n), n); return rerender(); }
    case 'folder': return api('/api/openfolder', { id });
    case 'rename': return modalInput(`Rename game`, gname(g), async v => { await patchGame(id, { customName: v && v !== g.name ? v : null }); rerender(); });
    case 'remove': return modalConfirm(`Remove “${gname(g)}”?`, 'It will be removed from your library and skipped by future scans. Playtime history is kept, and you can restore it in Settings.', async () => {
      await api('/api/remove', { id }); S.games = S.games.filter(x => x.id !== id); toast('Removed from library', gname(g)); if (S.view === 'game') go('library'); else rerender(); });
    case 'addexe': {
      const r = await api('/api/addexe', {}).catch(e => ({ error: e.message }));
      if (r.error) return toast('Could not add game', r.error, null, '#ff453a');
      if (r.cancelled) return;
      S.games = r.games; toast('Game added', gname(r.game), r.game); return go('game', { gameId: r.game.id });
    }
    case 'addfolder': { const r = await api('/api/folders/add', {}); S.settings = r.settings; if (r.added) toast('Folder added', 'Run a scan to pick up its games'); return rerender(); }
    case 'restore': { const r = await api('/api/settings', { restore: true }); S.settings = r.settings; toast('Removed games restored', 'They will return on the next scan'); return rerender(); }
    case 'sync': {
      el?.classList.add('busy');
      try {
        const r = await api('/api/sync', {});
        S.games = r.games; S.sessions = r.sessions; S.live.rev = r.rev; S.live.syncAt = Date.now();
        toast(r.imported ? `Imported ${fmtDur(r.minutes * 6e4)} of playtime` : 'Launcher playtime is up to date',
          r.imported ? `${r.imported} session${r.imported === 1 ? '' : 's'} played outside Spectrum` : `${r.synced} game${r.synced === 1 ? '' : 's'} synced from Steam / GOG Galaxy`, null, '#30d158');
        rerender();
      } catch (e) { toast('Sync failed', e.message, null, '#ff453a'); }
      return;
    }
    case 'opendata': return api('/api/opendata', {});
    case 'quit': return modalConfirm('Quit Spectrum?', 'Playtime will not be tracked until you open it again.', async () => {
      await api('/api/quit', {}).catch(() => {}); document.body.innerHTML = '<div style="display:grid;place-items:center;height:100vh;color:#8b90a5">Spectrum has stopped. You can close this window.</div>'; window.close(); });
  }
}
function rerender() {
  const sc = $('#main').scrollTop;
  render(false);
  $('#main').scrollTop = sc;
}
// in-place update when live state changes (keeps scroll & avoids replaying page animations)
function softRefresh() {
  compute(); updateSidebar();
  if (S.view === 'library') {
    $$('#grid .card').forEach(el => {
      const g = gameById(el.dataset.id); if (!g) return;
      if (el.dataset.state === cardState(g)) return;
      const tmp = document.createElement('div'); tmp.innerHTML = cardHTML(g, 0);
      el.replaceWith(tmp.firstElementChild);
    });
  } else if (S.view === 'game') {
    const g = gameById(S.gameId), z = $('#play-zone');
    if (g && z) z.innerHTML = playZoneHTML(g);
  }
}

/* ---------------------------------------------------------------- live polling */
let liveKey = '';
const closeWarned = new Set();
async function poll() {
  try {
    const prev = S.live;
    const live = await api('/api/live');
    const key = JSON.stringify([Object.keys(live.running).sort(), Object.keys(live.launching).sort(), Object.entries(live.closing || {}).sort()]);
    for (const [id, st] of Object.entries(live.closing || {})) {
      if (String(st).startsWith('failed:') && !closeWarned.has(id)) { closeWarned.add(id); const g = gameById(id); toast(`Couldn't close ${g ? gname(g) : 'the game'}`, String(st).slice(7), g, '#ff453a'); }
    }
    for (const id of [...closeWarned]) if (!(live.closing || {})[id]) closeWarned.delete(id);
    if (key !== liveKey) {
      const started = Object.keys(live.running).filter(id => !(prev.running || {})[id]);
      const stopped = Object.keys(prev.running || {}).filter(id => !live.running[id]);
      const revChanged = prev.rev != null && live.rev !== prev.rev;
      S.live = live; liveKey = key;
      if (revChanged && !stopped.length) await load();   // don't drop a background sync that landed in the same poll
      if (stopped.length) {
        await load();
        for (const id of stopped) {
          const g = gameById(id), s = S.sessions.filter(x => x.id === id).sort((a, b) => b.start - a.start)[0];
          if (g) toast(`Session saved · ${s ? fmtDur(s.end - s.start) : ''}`, gname(g), g, '#30d158');
        }
        if (S.view !== 'settings') rerender(); else softRefresh();
      } else softRefresh();
      for (const id of started) {
        const g = gameById(id); if (!g) continue;
        if (live.detected && live.detected[id]) toast('Detected running game', `${gname(g)} — tracking your time from now`, g, '#30d158');
        else toast('Now playing', `${gname(g)} — tracking your time`, g, '#30d158');
      }
    } else if (prev.rev != null && live.rev !== prev.rev && !$('#scan:not([hidden])')) {
      // background launcher-playtime sync changed totals or imported sessions
      const before = S.sessions.length;
      S.live = live; await load();
      const added = S.sessions.filter(s => s.src).length - S.sessions.slice(0, before).filter(s => s.src).length;
      if (added > 0) toast('Playtime imported', `${added} session${added === 1 ? '' : 's'} played outside Spectrum`, null, '#30d158');
      if (!$('.modal:not([hidden])') && !document.activeElement?.matches('input')) rerender();
    } else S.live = live;
  } catch { /* backend restarting or closed */ }
  setTimeout(poll, document.hidden ? 5000 : 2000);   // slower while hidden in the tray
}
setInterval(() => {
  const now = Date.now();
  $$('[data-timer]').forEach(el => { const st = S.live.running[el.dataset.timer]; if (st != null) el.textContent = fmtClock(now - st); });
}, 1000);

/* ---------------------------------------------------------------- toasts, tooltip, menu, modal */
function toast(title, sub, g, color) {
  const t = document.createElement('div');
  t.className = 'toast';
  if (color) t.style.setProperty('--tc', color);
  t.innerHTML = `${g ? `<img src="${iconUrl(g.id)}" alt="" data-noerr>` : ''}<div><div class="tt">${esc(title)}</div>${sub ? `<div class="ts">${esc(sub)}</div>` : ''}</div>`;
  $('#toasts').appendChild(t);
  setTimeout(() => { t.classList.add('out'); setTimeout(() => t.remove(), 360); }, 3800);
}
const tip = $('#tooltip');
function showTip(html, x, y) {
  tip.innerHTML = html; tip.classList.add('show');
  const r = tip.getBoundingClientRect();
  tip.style.left = Math.min(innerWidth - r.width - 8, Math.max(8, x - r.width / 2)) + 'px';
  tip.style.top = (y - r.height - 12 < 8 ? y + 18 : y - r.height - 12) + 'px';
}
document.addEventListener('mouseover', e => {
  const cell = e.target.closest('.hm-cell[data-k]');
  if (cell) {
    const r = cell.getBoundingClientRect(); showTip(hmTipHTML(cell), r.left + r.width / 2, r.top);
    return;
  }
  const t = e.target.closest('[data-tip]');
  if (t) { const r = t.getBoundingClientRect(); showTip(t.dataset.tip, r.left + r.width / 2, r.top); return; }
  tip.classList.remove('show');
});

const menu = $('#menu');
function hideMenu() { menu.hidden = true; }
function showMenu(id, x, y) {
  const g = gameById(id); if (!g) return;
  menu.innerHTML = `
    <button data-m="play"><svg><use href="#i-play"/></svg>${isRunning(id) ? 'Running…' : 'Play'}</button>
    ${isRunning(id) ? `<button data-m="stop" class="danger"><svg><use href="#i-power"/></svg>${isClosing(id) ? 'Closing…' : 'Close game'}</button>` : ''}
    <button data-m="open"><svg><use href="#i-grid"/></svg>View details</button><hr>
    <button data-m="fav"><svg><use href="#i-star${g.favorite ? '' : '-o'}"/></svg>${g.favorite ? 'Unfavorite' : 'Favorite'}</button>
    <button data-m="folder"><svg><use href="#i-folder"/></svg>Open install folder</button>
    <button data-m="rename"><svg><use href="#i-edit"/></svg>Rename</button>
    <button data-m="hide"><svg><use href="#i-eye-off"/></svg>${g.hidden ? 'Unhide' : 'Hide'}</button>
    <button data-m="track"><svg><use href="#i-clock"/></svg>${tracksTime(g) ? 'Stop tracking playtime' : 'Track playtime'}</button><hr>
    <button data-m="remove" class="danger"><svg><use href="#i-trash"/></svg>Remove from library</button>`;
  menu.hidden = false; menu.dataset.id = id;
  const r = menu.getBoundingClientRect();
  menu.style.left = Math.min(x, innerWidth - r.width - 8) + 'px';
  menu.style.top = Math.min(y, innerHeight - r.height - 8) + 'px';
}
menu.addEventListener('click', e => {
  const sa = e.target.closest('[data-sa]');
  if (sa) { hideMenu(); if (!sa.disabled) openSideApp($('#side-quick [data-app=obs]'), sa.dataset.sa); return; }
  const b = e.target.closest('[data-m]'); if (!b) return;
  const id = menu.dataset.id; hideMenu();
  if (b.dataset.m === 'open') openGame(id, $(`#grid .card[data-id="${CSS.escape(id)}"]`));
  else act(b.dataset.m, id);
});

const modal = $('#modal');
function closeModal() { modal.hidden = true; modal.innerHTML = ''; }
function modalInput(title, value, ok) {
  modal.innerHTML = `<div class="modal-card"><h3>${esc(title)}</h3><input id="m-in" value="${esc(value)}" spellcheck="false">
    <div class="row"><button class="btn" data-mc="0">Cancel</button><button class="btn primary" data-mc="1">Save</button></div></div>`;
  modal.hidden = false; const inp = $('#m-in'); inp.focus(); inp.select();
  modal.onclick = e => { const b = e.target.closest('[data-mc]'); if (e.target === modal || b) { closeModal(); if (b && b.dataset.mc === '1') ok(inp.value.trim()); } };
  inp.onkeydown = e => { if (e.key === 'Enter') { closeModal(); ok(inp.value.trim()); } };
}
function modalConfirm(title, text, ok, label = 'Confirm') {
  modal.innerHTML = `<div class="modal-card"><h3>${esc(title)}</h3><p class="muted">${esc(text)}</p>
    <div class="row"><button class="btn" data-mc="0">Cancel</button><button class="btn danger" data-mc="1" style="border-color:#ff453a66;color:#ff6b61">${esc(label)}</button></div></div>`;
  modal.hidden = false;
  modal.onclick = e => { const b = e.target.closest('[data-mc]'); if (e.target === modal || b) { closeModal(); if (b && b.dataset.mc === '1') ok(); } };
}

/* ---------------------------------------------------------------- event wiring */
$('.nav').addEventListener('click', e => { const b = e.target.closest('button[data-view]'); if (b && b.dataset.view !== S.view) go(b.dataset.view); });
$('.side-apps').addEventListener('click', e => { const b = e.target.closest('.side-app[data-app]'); if (b) openSideApp(b); });
$('#side-quick').addEventListener('click', e => { const b = e.target.closest('.side-app[data-app]'); if (!b) return; if (b.dataset.app === 'obs') { e.stopPropagation(); return showStreamMenu(b); } openSideApp(b); });
function showStreamMenu(b) {
  if (b.classList.contains('missing')) return;
  const opt = (id, icon, label) => { const ok = S.apps[id]?.installed; return `<button data-sa="${id}"${ok ? '' : ' disabled'}><svg style="color:${APP_COLOR[id]}"><use href="#i-${icon}"/></svg>${label}${ok ? '' : ' <span class="muted" style="margin-left:auto;font-size:11px">Not installed</span>'}</button>`; };
  menu.innerHTML = opt('obs', 'obs', 'OBS Studio') + opt('streamlabs', 'streamlabs', 'Streamlabs');
  menu.hidden = false; menu.dataset.id = ''; menu.dataset.sa = '1';
  const r = b.getBoundingClientRect(), m = menu.getBoundingClientRect();
  menu.style.left = Math.min(r.left, innerWidth - m.width - 8) + 'px';
  menu.style.top = Math.min(r.bottom + 6, innerHeight - m.height - 8) + 'px';
  menu.querySelector('[data-sa]:not([disabled])')?.focus();
}
$('#now-playing').addEventListener('click', e => {
  const x = e.target.closest('[data-stop]'); if (x) { e.stopPropagation(); return closeGame(x.dataset.stop); }
  const r = e.target.closest('[data-open]'); if (r) go('game', { gameId: r.dataset.open });
});

const main = $('#main');
main.addEventListener('click', e => {
  const a = e.target.closest('[data-act]');
  const holder = e.target.closest('[data-id]');
  if (a) { e.stopPropagation(); return act(a.dataset.act, holder && holder.dataset.id, a); }
  const tp = e.target.closest('[data-theme-pick]'); if (tp) return pickTheme(tp.dataset.themePick, e);
  const st = e.target.closest('[data-settab]'); if (st) { if (S.setTab !== st.dataset.settab) { S.setTab = st.dataset.settab; render(true); } return; }
  if (e.target.closest('[data-lall]')) return closeAllLaunchers();
  const la = e.target.closest('[data-lact]'); if (la) return launcherAction(la.dataset.lact, la.closest('[data-lid]').dataset.lid);
  const f = e.target.closest('[data-filter]'); if (f) { S.filter = f.dataset.filter; $$('.chip').forEach(c => c.classList.toggle('active', c === f)); return refreshGrid(); }
  const rm = e.target.closest('[data-rmfolder]');
  if (rm) return api('/api/folders/remove', { path: rm.dataset.rmfolder }).then(r => { S.settings = r.settings; rerender(); toast('Folder removed', rm.dataset.rmfolder); });
  const card = e.target.closest('.card'); if (card) return openGame(card.dataset.id, card);
  const o = e.target.closest('[data-open]'); if (o) return go('game', { gameId: o.dataset.open });
});
main.addEventListener('dblclick', e => { const c = e.target.closest('.card'); if (c) launch(c.dataset.id); });
main.addEventListener('input', e => {
  const t = e.target;
  if (t.id === 'q') { S.query = t.value; refreshGrid(); }
  else if (t.id === 'p-speed') { P.speed = +t.value; t.closest('.set-row').querySelector('.l span').textContent = `${P.speed}s per loop`; savePrefs(); }
  else if (t.id === 'p-hue') { P.hue = +t.value; savePrefs(); }
  else if (t.id === 'p-card') { P.card = +t.value; t.closest('.set-row').querySelector('.l span').textContent = `${P.card}px`; savePrefs(); }
});
main.addEventListener('change', async e => {
  const t = e.target;
  if (t.id === 'sort') { P.sort = t.value; savePrefs(); refreshGrid(); }
  else if (t.id === 'range') { S.range = t.value; go('activity'); }
  else if (t.id === 'p-rgb') { P.rgb = t.checked; savePrefs(); }
  else if (t.id === 'p-rainbow') { P.rainbow = t.checked; savePrefs(); }
  else if (t.id === 'p-calm') { P.calm = t.checked; savePrefs(); }
  else if (t.id === 'p-hidden') { P.showHidden = t.checked; savePrefs(); updateSidebar(); }
  else if (t.id === 'ap-startup') { try { const r = await api('/api/startup', { on: t.checked }); S.startup = r.on; t.checked = r.on; toast(r.on ? 'Spectrum will start with Windows, in the tray' : 'Spectrum will no longer start with Windows'); } catch (e) { t.checked = !t.checked; toast('Could not change it', e.message, null, '#ff453a'); } }
  else if (t.id === 'ap-sgdb') { try { const r = await api('/api/settings', { steamGridDbKey: t.value.trim() }); S.settings = r.settings; t.value = r.settings.steamGridDbKey || ''; toast(t.value ? 'SteamGridDB key saved' : 'SteamGridDB key removed', t.value ? 'Missing covers will be looked up shortly' : ''); } catch (e) { toast('Could not save', e.message, null, '#ff453a'); } }
  else if (t.id === 'ap-tray') { try { const r = await api('/api/settings', { closeToTray: t.checked }); S.settings = r.settings; toast(t.checked ? 'Closing the window now hides Spectrum in the tray' : 'Closing the window now quits Spectrum'); } catch (e) { toast('Could not save', e.message, null, '#ff453a'); } }
  else if (t.id.startsWith('st-')) {
    try { const r = await api('/api/settings', { stores: { [t.id.slice(3)]: t.checked } }); S.settings = r.settings; }
    catch (err) { t.checked = !t.checked; toast('Could not save setting', err.message, null, '#ff453a'); }
  }
});
main.addEventListener('contextmenu', e => {
  const h = e.target.closest('.card, .wide, .bar-row, .srow, .hero-cover');
  if (!h) return;
  e.preventDefault(); showMenu(h.dataset.id, e.clientX, e.clientY);
});
// 3D tilt + light sheen
main.addEventListener('pointermove', e => {
  const c = e.target.closest('.card'); if (!c || P.calm) return;
  const r = c.getBoundingClientRect(), x = (e.clientX - r.left) / r.width, y = (e.clientY - r.top) / r.height;
  c.style.setProperty('--ry', ((x - .5) * 16).toFixed(2) + 'deg');
  c.style.setProperty('--rx', ((.5 - y) * 16).toFixed(2) + 'deg');
  c.style.setProperty('--mx', (x * 100).toFixed(1) + '%');
  c.style.setProperty('--my', (y * 100).toFixed(1) + '%');
});
main.addEventListener('pointerout', e => {
  const c = e.target.closest('.card'); if (!c || c.contains(e.relatedTarget)) return;
  c.style.setProperty('--rx', '0deg'); c.style.setProperty('--ry', '0deg');
});
main.addEventListener('scroll', () => { hideMenu(); tip.classList.remove('show'); }, { passive: true });
document.addEventListener('click', e => { if (!menu.contains(e.target)) hideMenu(); });
document.addEventListener('contextmenu', e => { if (!e.target.closest('input')) e.preventDefault(); });
document.addEventListener('keydown', e => {
  if (e.key === 'Escape') {
    if (!modal.hidden) return closeModal();
    if (!menu.hidden) return hideMenu();
    if (S.view === 'game') return act('back');
  }
  if ((e.ctrlKey && e.key.toLowerCase() === 'f') || (e.key === '/' && !e.target.closest('input'))) {
    e.preventDefault();
    if (S.view !== 'library') { go('library'); setTimeout(() => $('#q')?.focus(), 450); } else $('#q')?.focus();
  }
  if (e.ctrlKey && ['1', '2', '3', '4'].includes(e.key)) { e.preventDefault(); go(['library', 'launchers', 'activity', 'settings'][+e.key - 1]); }
});
addEventListener('resize', () => updateSidebar());

/* ---------------------------------------------------------------- boot */
(async function boot() {
  applyPrefs();
  try { await load(); }
  catch (e) { $('#main').innerHTML = `<div class="empty"><h2>Can't reach the Spectrum service</h2><p>${esc(e.message)}</p></div>`; return; }
  liveKey = JSON.stringify([Object.keys(S.live.running).sort(), Object.keys(S.live.launching).sort(), Object.entries(S.live.closing || {}).sort()]);
  render(true);
  poll();
  refreshLaunchers(false);
  if (!S.games.length && !S.settings.lastScan) setTimeout(runScan, 600);
})();

/* ---------------------------------------------------------------- themed dropdowns
   Every <label class="select"><select> gets a button + popover list that follows the theme. The native <select> stays
   in the DOM (hidden) and still fires 'change', so the existing handlers keep working. */
let ddOpen = null;
function enhanceSelect(sel) {
  if (sel.dataset.dd) return;
  sel.dataset.dd = '1';
  const wrap = sel.closest('.select');
  wrap.classList.add('dd');
  const btn = document.createElement('button');
  btn.type = 'button'; btn.className = 'dd-btn';
  btn.setAttribute('aria-haspopup', 'listbox'); btn.setAttribute('aria-expanded', 'false');
  btn.innerHTML = `<span class="dd-val"></span><svg class="dd-chev"><use href="#i-chev-down"/></svg>`;
  const sync = () => { btn.querySelector('.dd-val').textContent = sel.options[sel.selectedIndex]?.text || ''; };
  sync(); sel.addEventListener('change', sync);
  sel.tabIndex = -1; sel.setAttribute('aria-hidden', 'true');
  sel.after(btn);
  wrap.addEventListener('click', e => { if (!e.target.closest('.dd-btn')) { e.preventDefault(); btn.click(); } });
  btn.addEventListener('click', e => { e.preventDefault(); e.stopPropagation(); ddOpen?.sel === sel ? closeDropdown() : openDropdown(sel, btn); });
  btn.addEventListener('keydown', e => { if ((e.key === 'ArrowDown' || e.key === 'ArrowUp') && !ddOpen) { e.preventDefault(); openDropdown(sel, btn); } });
}
function openDropdown(sel, btn) {
  closeDropdown();
  const pop = document.createElement('div');
  pop.className = 'dd-pop'; pop.setAttribute('role', 'listbox');
  pop.innerHTML = [...sel.options].map((o, i) => `<button type="button" role="option" data-i="${i}" aria-selected="${i === sel.selectedIndex}"${i === sel.selectedIndex ? ' class="on"' : ''}><span>${esc(o.text)}</span><svg class="dd-tick"><use href="#i-check"/></svg></button>`).join('');
  document.body.appendChild(pop);
  const r = btn.closest('.select').getBoundingClientRect();
  const w = Math.max(r.width, 190), h = pop.offsetHeight;
  pop.style.minWidth = w + 'px';
  pop.style.left = Math.max(8, Math.min(r.right - w, innerWidth - w - 8)) + 'px';
  pop.style.top = (r.bottom + 6 + h > innerHeight - 8 ? Math.max(8, r.top - 6 - h) : r.bottom + 6) + 'px';
  btn.setAttribute('aria-expanded', 'true'); btn.closest('.select').classList.add('open');
  ddOpen = { sel, btn, pop };
  (pop.querySelector('.on') || pop.firstElementChild)?.focus();
  pop.addEventListener('click', e => { const b = e.target.closest('[data-i]'); if (b) pickDropdown(+b.dataset.i); });
  pop.addEventListener('keydown', e => {
    const items = [...pop.children], cur = items.indexOf(document.activeElement);
    if (e.key === 'ArrowDown') { e.preventDefault(); items[Math.min(items.length - 1, cur + 1)].focus(); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); items[Math.max(0, cur - 1)].focus(); }
    else if (e.key === 'Home') { e.preventDefault(); items[0].focus(); }
    else if (e.key === 'End') { e.preventDefault(); items[items.length - 1].focus(); }
    else if (e.key === 'Escape' || e.key === 'Tab') { e.preventDefault(); e.stopPropagation(); closeDropdown(true); }
  });
}
function pickDropdown(i) {
  const sel = ddOpen.sel;
  closeDropdown(true);
  if (sel.selectedIndex !== i) { sel.selectedIndex = i; sel.dispatchEvent(new Event('change', { bubbles: true })); }
}
function closeDropdown(refocus) {
  if (!ddOpen) return;
  const { btn, pop } = ddOpen; ddOpen = null;
  pop.remove(); btn.setAttribute('aria-expanded', 'false'); btn.closest('.select')?.classList.remove('open');
  if (refocus && btn.isConnected) btn.focus();
}
document.addEventListener('pointerdown', e => { if (ddOpen && !e.target.closest('.dd-pop, .dd-btn')) closeDropdown(); }, true);
addEventListener('resize', () => closeDropdown());
$('#main').addEventListener('scroll', () => closeDropdown(), { passive: true });
new MutationObserver(() => $$('.select select:not([data-dd])').forEach(enhanceSelect)).observe($('#main'), { childList: true, subtree: true });
$$('.select select').forEach(enhanceSelect);

/* ---------------------------------------------------------------- tools: Cleaner + Uninstaller
   The work runs in a background job on the service (tools.ps1); the UI starts a job, then polls it. */
const T = { clean: null, uninst: null };   // what each tool modal is showing, kept while the modal is closed
async function toolStart(kind, body = {}) { return (await api('/api/tools/start', { kind, ...body })).id; }
async function toolWait(id, onTick) {
  for (;;) {
    const j = await api(`/api/tools/job?id=${id}`);
    if (onTick) onTick(j);
    if (j.status !== 'running') return j;
    await new Promise(r => setTimeout(r, 450));
  }
}
const spin = `<svg class="tl-spin"><use href="#i-refresh"/></svg>`;
function toolModal(cls, html) {
  modal.innerHTML = `<div class="modal-card tool-card ${cls}">${html}</div>`;
  modal.hidden = false;
  modal.onclick = e => { if (e.target === modal || e.target.closest('[data-tclose]')) closeModal(); };
}
const toolOpen = cls => !modal.hidden && modal.querySelector(`.tool-card.${cls}`);
function toolHead(icon, title, sub) {
  return `<div class="tl-head"><div class="tl-ico"><svg><use href="#i-${icon}"/></svg></div><div><h3>${esc(title)}</h3><p class="muted">${esc(sub)}</p></div>
    <button class="btn icon tl-x" data-tclose title="Close"><svg><use href="#i-x"/></svg></button></div>`;
}
$('.side-tools').addEventListener('click', e => {
  const b = e.target.closest('[data-tool]'); if (!b) return;
  if (b.dataset.tool === 'cleaner') openCleaner(); else openUninstaller();
});

/* ---- Cleaner */
async function openCleaner(fresh) {
  if (!T.clean || fresh || (T.clean.phase === 'result')) T.clean = { phase: 'scan', items: [], sel: null };
  renderCleaner();
  if (T.clean.phase !== 'scan' || T.clean.job) return;
  const c = T.clean;
  try {
    c.job = await toolStart('clean-scan');
    const j = await toolWait(c.job, j => { c.items = j.items || []; c.admin = j.admin; if (T.clean === c && toolOpen('cleaner')) renderCleaner(); });
    if (j.status === 'error') throw new Error(j.error);
    c.phase = 'pick'; c.items = j.items || [];
    if (!c.sel) c.sel = new Set(c.items.filter(i => i.recommended && !i.needsAdmin && i.bytes > 0).map(i => i.id));
  } catch (err) { c.phase = 'error'; c.error = err.message; }
  if (T.clean === c && toolOpen('cleaner')) renderCleaner();
}
function cleanSelBytes(c) { return c.items.filter(i => c.sel?.has(i.id)).reduce((a, i) => a + (i.bytes || 0), 0); }
function renderCleaner() {
  const c = T.clean, scanning = c.phase === 'scan';
  if (c.phase === 'run' || c.phase === 'result' || c.phase === 'error') return renderCleanerRun();
  const sel = c.sel || new Set(c.items.filter(i => i.recommended).map(i => i.id));
  const rows = c.items.map(i => {
    const off = i.needsAdmin, on = !off && sel.has(i.id);
    const size = i.state === 'done' ? (i.bytes ? fmtBytes(i.bytes) : '<span class="dim">empty</span>') : spin;
    return `<label class="tl-row${off ? ' off' : ''}${on ? ' on' : ''}" data-cid="${esc(i.id)}">
      <input type="checkbox" ${on ? 'checked' : ''} ${off || scanning ? 'disabled' : ''}><i class="tl-box"><svg><use href="#i-check"/></svg></i>
      <div class="tl-txt"><b>${esc(i.name)}${i.recommended ? ' <em class="tl-tag rec">Recommended</em>' : ''}${off ? ' <em class="tl-tag adm">Needs admin</em>' : ''}</b><span>${esc(i.desc)}</span></div>
      <div class="tl-size">${size}</div></label>`;
  }).join('') || `<div class="tl-empty">${spin} Looking for files…</div>`;
  const total = scanning ? 0 : cleanSelBytes(c);
  toolModal('cleaner', `${toolHead('broom', 'Cleaner', 'Frees space from temp files, caches and the Recycle Bin. Files in use are skipped.')}
    <div class="tl-bar"><button class="btn" data-cpre="rec" ${scanning ? 'disabled' : ''}>Select recommended</button><button class="btn" data-cpre="all" ${scanning ? 'disabled' : ''}>Select all</button><button class="btn" data-cpre="none" ${scanning ? 'disabled' : ''}>None</button>
      ${c.admin === false && c.items.some(i => i.needsAdmin) ? '<span class="muted tl-note">Run Spectrum as administrator to clean the greyed-out items</span>' : ''}</div>
    <div class="tl-list">${rows}</div>
    <div class="tl-foot"><div class="tl-total">${scanning ? `${spin} Scanning…` : `Selected <b>${fmtBytes(total) === '—' ? '0 B' : fmtBytes(total)}</b>`}</div>
      <button class="btn" data-tclose>Cancel</button><button class="btn primary" data-crun ${scanning || !total ? 'disabled' : ''}><svg><use href="#i-broom"/></svg>Clean</button></div>`);
  const card = modal.querySelector('.tool-card');
  card.addEventListener('change', e => {
    const row = e.target.closest('[data-cid]'); if (!row || !c.sel) return;
    e.target.checked ? c.sel.add(row.dataset.cid) : c.sel.delete(row.dataset.cid); renderCleaner();
  });
  card.addEventListener('click', e => {
    const p = e.target.closest('[data-cpre]');
    if (p && c.sel) {
      const ok = c.items.filter(i => !i.needsAdmin);
      c.sel = new Set(p.dataset.cpre === 'none' ? [] : ok.filter(i => p.dataset.cpre === 'all' || i.recommended).map(i => i.id));
      return renderCleaner();
    }
    if (e.target.closest('[data-crun]')) confirmClean();
  });
}
function confirmClean() {
  const c = T.clean, picked = c.items.filter(i => c.sel.has(i.id));
  const foot = modal.querySelector('.tl-foot');
  foot.classList.add('confirm');
  foot.innerHTML = `<div class="tl-total">Delete <b>${fmtBytes(cleanSelBytes(c))}</b> from ${picked.length} ${picked.length === 1 ? 'category' : 'categories'}?
    <span class="muted">This can't be undone${c.sel.has('recycle') ? ', and the Recycle Bin is emptied for good' : ''}.</span></div>
    <button class="btn" data-cback>Back</button><button class="btn danger tl-danger" data-cgo><svg><use href="#i-trash"/></svg>Delete</button>`;
  foot.querySelector('[data-cback]').onclick = e => { e.preventDefault(); renderCleaner(); };
  foot.querySelector('[data-cgo]').onclick = e => { e.preventDefault(); runClean([...c.sel]); };
}
async function runClean(ids) {
  const c = T.clean; c.phase = 'run'; c.progress = { done: 0, total: ids.length, current: '' }; renderCleaner();
  try {
    const id = await toolStart('clean-run', { ids });
    const j = await toolWait(id, j => { if (j.progress) c.progress = j.progress; if (T.clean === c && toolOpen('cleaner')) renderCleanerRun(); });
    if (j.status === 'error') throw new Error(j.error);
    c.phase = 'result'; c.result = j.result;
    toast('Cleaner finished', `Freed ${fmtBytes(j.result.bytes) === '—' ? '0 B' : fmtBytes(j.result.bytes)}`, null, '#30d158');
  } catch (err) { c.phase = 'error'; c.error = err.message; }
  if (T.clean === c && toolOpen('cleaner')) renderCleanerRun();
}
function renderCleanerRun() {
  const c = T.clean;
  let body;
  if (c.phase === 'run') {
    const p = c.progress || {}, pct = p.total ? Math.round(p.done / p.total * 100) : 0;
    body = `<div class="tl-run">${spin}<b>Cleaning${p.current ? ` · ${esc(p.current)}` : '…'}</b><div class="tl-prog"><i style="width:${pct}%"></i></div><span class="muted">${p.done || 0} of ${p.total || 0} done</span></div>
      <div class="tl-foot"><div class="tl-total muted">You can close this window; cleaning carries on.</div><button class="btn" data-tclose>Hide</button></div>`;
  } else if (c.phase === 'error') {
    body = `<div class="tl-run err"><b>Something went wrong</b><span class="muted">${esc(c.error)}</span></div><div class="tl-foot"><div class="tl-total"></div><button class="btn" data-tclose>Close</button></div>`;
  } else {
    const r = c.result;
    body = `<div class="tl-done"><div class="tl-big">${fmtBytes(r.bytes) === '—' ? '0 B' : fmtBytes(r.bytes)}</div><span class="muted">freed · ${r.files} files deleted${r.skipped ? ` · ${r.skipped} skipped (in use or protected)` : ''}</span></div>
      <div class="tl-list compact">${(r.categories || []).map(x => `<div class="tl-row static"><div class="tl-txt"><b>${esc(x.name)}</b><span>${x.note ? esc(x.note) : `${x.files} files${x.skipped ? ` · ${x.skipped} in use` : ''}`}</span></div><div class="tl-size">${fmtBytes(x.bytes)}</div></div>`).join('')}</div>
      <div class="tl-foot"><div class="tl-total"><button class="btn" data-clog>Open log</button></div><button class="btn" data-cagain>Scan again</button><button class="btn primary" data-tclose>Done</button></div>`;
  }
  toolModal('cleaner', toolHead('broom', 'Cleaner', c.phase === 'result' ? 'All done.' : 'Frees space from temp files, caches and the Recycle Bin.') + body);
  const card = modal.querySelector('.tool-card');
  card.querySelector('[data-clog]')?.addEventListener('click', () => api('/api/tools/openlog', { path: c.result.log }));
  card.querySelector('[data-cagain]')?.addEventListener('click', () => openCleaner(true));
}

/* ---- Uninstaller */
async function openUninstaller(fresh) {
  if (!T.uninst || fresh) T.uninst = { phase: 'list', items: [], q: '', sort: 'size', selected: null };
  const u = T.uninst;
  renderUninstaller();
  if (u.phase !== 'list' || u.loaded || u.loading) return;
  u.loading = true;
  try {
    const id = await toolStart('uninst-list');
    const j = await toolWait(id, j => { u.progress = j.progress; if (T.uninst === u && toolOpen('uninstaller') && u.phase === 'list') renderUninstallerList(); });
    if (j.status === 'error') throw new Error(j.error);
    u.items = j.result.items || []; u.loaded = true;
  } catch (err) { u.error = err.message; }
  u.loading = false;
  if (T.uninst === u && toolOpen('uninstaller')) renderUninstaller();
}
const KIND_TAG = { steam: 'Steam', epic: 'Epic', xbox: 'Store', gog: 'GOG', msi: 'Installer', exe: '', none: 'Use its launcher' };
function uninstRows(u) {
  const q = u.q.trim().toLowerCase();
  let list = u.items.filter(i => !q || (i.name + ' ' + (i.publisher || '')).toLowerCase().includes(q));
  list.sort(u.sort === 'name' ? (a, b) => a.name.localeCompare(b.name) : (a, b) => (b.size || 0) - (a.size || 0) || a.name.localeCompare(b.name));
  return list;
}
function uinIcon(i) {
  if (i.gameId) return `<img class="tl-av" src="${iconUrl(i.gameId)}" alt="" data-noerr>`;
  let h = 0; for (const ch of i.name || '') h = (h * 31 + ch.charCodeAt(0)) % 360;
  return `<span class="tl-av l" style="--ah:${h}">${esc((i.name || '?').replace(/[^A-Za-z0-9]/g, '')[0]?.toUpperCase() || '?')}</span>`;
}
function renderUninstaller() {
  const u = T.uninst;
  if (u.phase !== 'list') return renderUninstallFlow();
  toolModal('uninstaller', `${toolHead('uninstall', 'Uninstaller', 'Removes a program with its own uninstaller, then cleans up what it leaves behind.')}
    <div class="tl-bar"><label class="tl-search"><svg><use href="#i-search"/></svg><input id="tl-q" placeholder="Search programs and games" value="${esc(u.q)}" spellcheck="false"></label>
      <button class="btn${u.sort === 'size' ? ' on-sel' : ''}" data-usort="size">Biggest first</button><button class="btn${u.sort === 'name' ? ' on-sel' : ''}" data-usort="name">A–Z</button></div>
    <div class="tl-list" id="tl-ulist"></div>
    <div class="tl-foot" id="tl-ufoot"></div>`);
  const card = modal.querySelector('.tool-card');
  card.querySelector('#tl-q').addEventListener('input', e => { u.q = e.target.value; renderUninstallerList(); });
  card.addEventListener('click', e => {
    const s = e.target.closest('[data-usort]'); if (s) { u.sort = s.dataset.usort; $$('[data-usort]', card).forEach(b => b.classList.toggle('on-sel', b === s)); return renderUninstallerList(); }
    const row = e.target.closest('[data-uid]'); if (row) { u.selected = row.dataset.uid; return renderUninstallerList(); }
    if (e.target.closest('[data-upre]')) return previewLeftovers();
    if (e.target.closest('[data-urun]')) return confirmUninstall();
  });
  renderUninstallerList();
  if (!u.q) setTimeout(() => card.querySelector('#tl-q')?.focus(), 50);
}
function renderUninstallerList() {
  const u = T.uninst, box = $('#tl-ulist'), foot = $('#tl-ufoot'); if (!box) return;
  if (!u.loaded) {
    const p = u.progress || {};
    box.innerHTML = u.error ? `<div class="tl-empty">${esc(u.error)}</div>` : `<div class="tl-empty">${spin} ${esc(p.phase || 'Reading installed programs')}${p.total ? ` · ${p.done || 0}/${p.total}` : ''}…</div>`;
  } else {
    const list = uninstRows(u);
    box.innerHTML = list.map(i => `<div class="tl-row prog${u.selected === i.id ? ' on' : ''}${i.canUninstall ? '' : ' off'}" data-uid="${esc(i.id)}">${uinIcon(i)}
      <div class="tl-txt"><b>${esc(i.name)}${i.gameId ? ' <em class="tl-tag rec">In library</em>' : ''}${KIND_TAG[i.kind] ? ` <em class="tl-tag">${KIND_TAG[i.kind]}</em>` : ''}</b><span>${esc([i.publisher, i.version].filter(Boolean).join(' · ') || '\u00a0')}</span></div>
      <div class="tl-size">${i.size ? fmtBytes(i.size) : '<span class="dim">—</span>'}</div></div>`).join('') || '<div class="tl-empty">Nothing matches.</div>';
  }
  const it = u.items.find(i => i.id === u.selected);
  foot.innerHTML = `<div class="tl-total">${it ? `<b>${esc(it.name)}</b>${it.size ? ` · ${fmtBytes(it.size)}` : ''}` : `<span class="muted">${u.loaded ? `${u.items.length} programs and games` : ''}</span>`}</div>
    <button class="btn" data-upre ${it && it.kind !== 'none' && it.dir ? '' : 'disabled'} title="See what would be left behind - nothing is deleted">Preview leftovers</button>
    <button class="btn danger tl-danger" data-urun ${it && it.canUninstall ? '' : 'disabled'}><svg><use href="#i-trash"/></svg>Uninstall</button>`;
}
function confirmUninstall() {
  const u = T.uninst, it = u.items.find(i => i.id === u.selected); if (!it) return;
  const how = { steam: 'Steam will ask you to confirm.', epic: 'The Epic Games Launcher opens so you can uninstall it there.', xbox: 'The Store package is removed for your account.' }[it.kind] || 'Its own uninstaller will open; follow its steps.';
  const foot = $('#tl-ufoot'); foot.classList.add('confirm');
  foot.innerHTML = `<div class="tl-total">Uninstall <b>${esc(it.name)}</b>? <span class="muted">${how} Afterwards Spectrum looks for leftovers.</span></div>
    <button class="btn" data-uback>Back</button><button class="btn danger tl-danger" data-ugo><svg><use href="#i-trash"/></svg>Uninstall</button>`;
  foot.querySelector('[data-uback]').onclick = e => { e.stopPropagation(); foot.classList.remove('confirm'); renderUninstallerList(); };
  foot.querySelector('[data-ugo]').onclick = e => { e.stopPropagation(); runUninstall(it); };
}
async function previewLeftovers() {
  const u = T.uninst, it = u.items.find(i => i.id === u.selected); if (!it) return;
  u.flow = { item: it, phase: 'scanning', preview: true }; u.phase = 'flow'; renderUninstaller();
  const f = u.flow;
  try {
    const id = await toolStart('leftover-scan', { id: it.id });
    const j = await toolWait(id); if (j.status === 'error') throw new Error(j.error);
    f.left = j.result.items || []; f.phase = 'preview';
  } catch (err) { f.phase = 'error'; f.error = err.message; }
  if (T.uninst === u && u.flow === f && toolOpen('uninstaller')) renderUninstallFlow();
}
async function runUninstall(it) {
  const u = T.uninst; u.flow = { item: it, phase: 'running', msg: 'Starting the uninstaller…' }; u.phase = 'flow'; renderUninstaller();
  const f = u.flow, live = () => T.uninst === u && u.flow === f && toolOpen('uninstaller');
  try {
    f.job = await toolStart('uninst-run', { id: it.id });
    const j = await toolWait(f.job, j => { if (j.progress) { f.msg = j.progress.message; f.store = j.progress.phase === 'waiting-store'; } if (live()) renderUninstallFlow(); });
    if (j.status === 'error') throw new Error(j.error);
    if (!j.result.removed) { f.phase = 'kept'; if (live()) renderUninstallFlow(); return; }
    toast(`${it.name} was uninstalled`, 'Looking for leftovers…', null, '#30d158');
    u.items = u.items.filter(x => x.id !== it.id); u.selected = null;
    if (it.gameId) {
      const r = await api('/api/tools/forget', { id: it.gameId }).catch(() => null);
      if (r && r.games) { S.games = r.games; if (S.view === 'game' && S.gameId === it.gameId) go('library'); else rerender(); updateSidebar(); }
    }
    f.phase = 'scanning'; if (live()) renderUninstallFlow();
    const sid = await toolStart('leftover-scan', { job: f.job });
    const s = await toolWait(sid); if (s.status === 'error') throw new Error(s.error);
    f.scan = sid; f.left = s.result.items || []; f.sel = new Set(f.left.filter(x => x.checked).map(x => x.id));
    f.phase = f.left.length ? 'leftovers' : 'clean';
  } catch (err) { f.phase = 'error'; f.error = err.message; }
  if (live()) renderUninstallFlow();
}
function renderUninstallFlow() {
  const u = T.uninst, f = u.flow, it = f.item;
  const back = `<button class="btn" data-uback>Back to list</button>`;
  let body = '', foot = '';
  if (f.phase === 'running') {
    body = `<div class="tl-run">${spin}<b>Uninstalling ${esc(it.name)}</b><span class="muted">${esc(f.msg || '')}</span></div>`;
    foot = f.store ? `<button class="btn" data-ucancel>Stop waiting</button><button class="btn primary" data-uproceed>I've uninstalled it</button>` : `<button class="btn" data-ucancel>Stop waiting</button>`;
  } else if (f.phase === 'scanning') {
    body = `<div class="tl-run">${spin}<b>Looking for leftovers of ${esc(it.name)}</b><span class="muted">Install folder, app data, shortcuts and registry entries</span></div>`;
  } else if (f.phase === 'kept') {
    body = `<div class="tl-run err"><b>${esc(it.name)} still looks installed</b><span class="muted">The uninstaller may have been cancelled. Nothing else was removed.</span></div>`; foot = back;
  } else if (f.phase === 'clean') {
    body = `<div class="tl-done"><div class="tl-big">Clean</div><span class="muted">${esc(it.name)} was uninstalled and left nothing behind.</span></div>`; foot = `${back}<button class="btn primary" data-tclose>Done</button>`;
  } else if (f.phase === 'error') {
    body = `<div class="tl-run err"><b>Something went wrong</b><span class="muted">${esc(f.error)}</span></div>`; foot = back;
  } else if (f.phase === 'preview' || f.phase === 'leftovers') {
    const pv = f.phase === 'preview';
    const rows = f.left.map(x => `<label class="tl-row${pv ? ' static' : ''}${!pv && f.sel.has(x.id) ? ' on' : ''}" data-lid="${esc(x.id)}">
      ${pv ? '' : `<input type="checkbox" ${f.sel.has(x.id) ? 'checked' : ''}><i class="tl-box"><svg><use href="#i-check"/></svg></i>`}
      <div class="tl-txt"><b>${esc(x.label)}${x.note ? ` <em class="tl-tag adm">${esc(x.note)}</em>` : ''}</b><span class="tl-path">${esc(x.path)}</span></div>
      <div class="tl-size">${x.bytes ? fmtBytes(x.bytes) : '<span class="dim">—</span>'}</div></label>`).join('');
    const total = pv ? f.left.reduce((a, x) => a + (x.bytes || 0), 0) : f.left.filter(x => f.sel.has(x.id)).reduce((a, x) => a + (x.bytes || 0), 0);
    body = `<p class="muted tl-lead">${pv ? `Preview only, nothing is deleted. After uninstalling ${esc(it.name)}, Spectrum would offer to remove:` : `${esc(it.name)} was uninstalled. These were left behind. App data can hold saves or settings, so it is not ticked.`}</p>
      <div class="tl-list">${rows || '<div class="tl-empty">Nothing found.</div>'}</div>`;
    foot = pv ? `<div class="tl-total muted">${f.left.length} item${f.left.length === 1 ? '' : 's'} · ${fmtBytes(total)}</div>${back}`
              : `<div class="tl-total">Selected <b>${fmtBytes(total) === '—' ? '0 B' : fmtBytes(total)}</b></div><button class="btn" data-tclose>Keep all</button><button class="btn danger tl-danger" data-ldel ${f.sel.size ? '' : 'disabled'}><svg><use href="#i-trash"/></svg>Delete selected</button>`;
  } else if (f.phase === 'deleting') {
    body = `<div class="tl-run">${spin}<b>Removing leftovers…</b></div>`;
  } else if (f.phase === 'deleted') {
    const bad = f.res.items.filter(x => !x.ok);
    body = `<div class="tl-done"><div class="tl-big">${fmtBytes(f.res.bytes) === '—' ? '0 B' : fmtBytes(f.res.bytes)}</div><span class="muted">freed · ${f.res.items.length - bad.length} of ${f.res.items.length} removed</span></div>
      ${bad.length ? `<div class="tl-list compact">${bad.map(x => { const l = f.left.find(y => y.id === x.id) || {}; return `<div class="tl-row static"><div class="tl-txt"><b>${esc(l.label || '')}</b><span class="tl-path">${esc(l.path || '')} · ${esc(x.error)}</span></div></div>`; }).join('')}</div>` : ''}`;
    foot = `<button class="btn" data-ulog>Open log</button>${back}<button class="btn primary" data-tclose>Done</button>`;
  }
  toolModal('uninstaller', `${toolHead('uninstall', 'Uninstaller', it.name)}${body}<div class="tl-foot">${foot.startsWith('<div') ? '' : '<div class="tl-total"></div>'}${foot}</div>`);
  const card = modal.querySelector('.tool-card');
  card.addEventListener('click', async e => {
    if (e.target.closest('[data-uback]')) { u.phase = 'list'; u.flow = null; return renderUninstaller(); }
    if (e.target.closest('[data-ucancel]')) return api('/api/tools/signal', { id: f.job, cancel: true });
    if (e.target.closest('[data-uproceed]')) return api('/api/tools/signal', { id: f.job, proceed: true });
    if (e.target.closest('[data-ulog]')) return api('/api/tools/openlog', { path: f.res.log });
    if (e.target.closest('[data-ldel]')) return confirmLeftoverDelete();
  });
  card.addEventListener('change', e => {
    const row = e.target.closest('[data-lid]'); if (!row || !f.sel) return;
    e.target.checked ? f.sel.add(row.dataset.lid) : f.sel.delete(row.dataset.lid); renderUninstallFlow();
  });
}
function confirmLeftoverDelete() {
  const f = T.uninst.flow, picked = f.left.filter(x => f.sel.has(x.id));
  const foot = modal.querySelector('.tl-foot'); foot.classList.add('confirm');
  foot.innerHTML = `<div class="tl-total">Delete ${picked.length} item${picked.length === 1 ? '' : 's'} (${fmtBytes(picked.reduce((a, x) => a + (x.bytes || 0), 0))})? <span class="muted">This can't be undone.</span></div>
    <button class="btn" data-lback>Back</button><button class="btn danger tl-danger" data-lgo><svg><use href="#i-trash"/></svg>Delete</button>`;
  foot.querySelector('[data-lback]').onclick = e => { e.stopPropagation(); renderUninstallFlow(); };
  foot.querySelector('[data-lgo]').onclick = async e => {
    e.stopPropagation();
    const u = T.uninst; f.phase = 'deleting'; renderUninstallFlow();
    try {
      const id = await toolStart('leftover-delete', { scan: f.scan, ids: [...f.sel] });
      const j = await toolWait(id); if (j.status === 'error') throw new Error(j.error);
      f.res = j.result; f.phase = 'deleted';
    } catch (err) { f.phase = 'error'; f.error = err.message; }
    if (T.uninst === u && u.flow === f && toolOpen('uninstaller')) renderUninstallFlow();
  };
}
