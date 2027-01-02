// Runs the Metabase queries and streams the results back, one JSON line per file ({"path":..., "json":...}) plus a final {"summary":...} line.
// The GitHub workflow saves each line as a file in the repo (dashboard data in public/data/, small caches in sql/cache/) and commits them, so no Vercel Blob is used.
// Called by GitHub Actions (or a manual curl) with the CRON_SECRET.
// Metabase login: either METABASE_API_KEY, or METABASE_USERNAME + METABASE_PASSWORD.
import { readFileSync, existsSync } from 'node:fs';
import { join } from 'node:path';
import { buildCompare, bucketOf } from '../lib/arr_compare.js';
import { createHash, createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';

// Storage without Vercel Blob. put() streams the file back to the caller; head() finds a cache file that was committed to the repo and bundled with this function (sql/cache/).
let sink = () => {};
const CACHE_RE = /^(mbs|managers|diwali2?-oct3?)\.json$/;
const fileFor = (p) => { const n = String(p).replace(/^ts-tracker\//, ''); if (n.startsWith('arr-cohort/data/')) return n; return (CACHE_RE.test(n) ? 'sql/cache/' : 'public/data/') + n; };
async function put(path, body) { sink(fileFor(path), typeof body === 'string' ? body : JSON.stringify(body)); return { url: '' }; }
async function head(path) { const f = join(process.cwd(), fileFor(path)); if (!existsSync(f)) throw new Error('not found'); return { path: f }; }

const METABASE_URL = (process.env.METABASE_URL || '').replace(/\/$/, '');
const METABASE_API_KEY = process.env.METABASE_API_KEY;
const MB_PASSWORD = process.env.Metabase_password || process.env.METABASE_PASSWORD;
const METABASE_DB_ID = Number(process.env.METABASE_DB_ID || 23);

// GM comes from analytics.current_seller_manager_mapping (growth_manager) on every tab. Wherever a query reads nushop.seller_managers,
// the growth_manager rows are swapped for the table's; sellers the table has no GM for keep their seller_managers row. GL is unchanged (the table has none).
const GM_MAP = '`blitzscale-prod-project.analytics.current_seller_manager_mapping`';
const SELLER_MANAGERS = "(SELECT seller_id, manager_type, manager_id FROM nushop.seller_managers WHERE manager_type != 'growth_manager' OR seller_id NOT IN (SELECT seller_id FROM " + GM_MAP + " WHERE growth_manager_id IS NOT NULL AND seller_id IS NOT NULL) UNION ALL SELECT seller_id, 'growth_manager', growth_manager_id FROM " + GM_MAP + " WHERE growth_manager_id IS NOT NULL AND seller_id IS NOT NULL)";
const sqlRaw = (name) => {
  const t = readFileSync(join(process.cwd(), 'sql', name), 'utf8');
  return name.endsWith('.sql') ? t.replace(/\b(FROM|JOIN)\s+`?nushop\.seller_managers`?/g, (m, k) => k + ' ' + SELLER_MANAGERS) : t;
};
// GM from the mapping table for the Moved from Revenue sellers (their list carries its own GM, which the table replaces).
let TABLE_GM = new Map();
// Who counts as HITS (1k-5k): hit_master_data team = HITS and no good-seller tag, plus the accounts in sql/hits_extra.tsv (HITS in practice, not tagged so in the master data), minus every account in sql/revenue_sellers.tsv (moved from Revenue, which has its own dashboards).
// The seller set on every tab (set by the user, 25 Dec 2026): 1k-5k HITS as above, plus Moved from Revenue = exactly the seller list inside Metabase card 19838.
// sql/revenue_sellers.tsv now only supplies GL / GM for sellers on that list; rows not on the card are ignored. Google Standup's Enterprise section is the one exception.
// Moved-from-Revenue accounts paused for 15+ days go under GM Anshika Satpathy (hypercare) for as long as they stay paused: sql/paused15.sql finds them every refresh and revText() swaps their GM (GL kept).
let DYN_REV = [];
let CARD_IDS = new Set();
let PAUSED_HC = new Set();
const revText = () => {
  const base = sqlRaw('revenue_sellers.tsv').split('\n').map((l) => l.replace(/\r$/, '')).filter((l) => CARD_IDS.has(l.split('\t')[0].trim()));
  const have = new Set(base.map((l) => l.split('\t')[0].trim()));
  const txt = base.concat(DYN_REV.filter((x) => !have.has(x[0])).map((x) => x.join('\t'))).join('\n') + '\n';
  if (!PAUSED_HC.size && !TABLE_GM.size) return txt;
  return txt.split('\n').map((l) => { const c = l.split('\t'); const id = (c[0] || '').trim(), gm = TABLE_GM.get(id) || (PAUSED_HC.has(id) ? 'Anshika Satpathy' : null); return (c.length >= 4 && gm) ? c.slice(0, 3).concat([gm], c.slice(4)).join('\t') : l; }).join('\n');
};
// Stops the whole run if the card cannot be read, so tabs are never published with a different seller set.
async function loadDynamicRevenue(headers) {
  const cr = await fetch(METABASE_URL + '/api/card/19838', { headers });
  if (!cr.ok) throw new Error('card 19838 could not be read: HTTP ' + cr.status);
  const ids = [...new Set(JSON.stringify((await cr.json()).dataset_query || {}).match(/\b[0-9a-f]{24}\b/g) || [])];
  if (ids.length < 100) throw new Error('card 19838 returned only ' + ids.length + ' seller ids');
  CARD_IDS = new Set(ids);
  const nm = "REGEXP_REPLACE(TRIM(CONCAT(u.first_name, ' ', IFNULL(u.last_name, ''))), r'\\s+', ' ')";
  const rows = await runQuery(headers, "SELECT c.sid seller_id, ANY_VALUE(su.billing_address_company_name) name, ANY_VALUE(IF(sm.manager_type = 'growth_consultant', " + nm + ", NULL)) gl, ANY_VALUE(IF(sm.manager_type = 'growth_manager', " + nm + ", NULL)) gm FROM (SELECT sid FROM UNNEST([" + idLit(ids) + "]) sid) c LEFT JOIN nushop.users su ON su._id = c.sid LEFT JOIN " + SELLER_MANAGERS + " sm ON sm.seller_id = c.sid AND sm.manager_type IN ('growth_manager', 'growth_consultant') LEFT JOIN nushop.users u ON u._id = sm.manager_id GROUP BY 1");
  const clean = (v, d) => String(v || d).replace(/[\t\r\n]+/g, ' ').trim();
  DYN_REV = rows.map((x) => [String(x.seller_id), clean(x.name, x.seller_id), clean(x.gl, 'Unassigned'), clean(x.gm, 'Unassigned')]);
  TABLE_GM = new Map();
  try {
    const q = 'SELECT t.seller_id, REGEXP_REPLACE(TRIM(CONCAT(u.first_name, \' \', IFNULL(u.last_name, \'\'))), r\'\\s+\', \' \') gm FROM ' + GM_MAP + ' t JOIN nushop.users u ON u._id = t.growth_manager_id WHERE t.seller_id IN (' + idLit(idsIn('revenue_sellers.tsv')) + ')';
    TABLE_GM = new Map((await runQuery(headers, q)).filter((x) => x.gm).map((x) => [String(x.seller_id), x.gm]));
  } catch (e) { console.error(e); TABLE_GM = new Map(); }
  PAUSED_HC = new Set();
  try {
    const pr = await runQuery(headers, sqlRaw('paused15.sql').replace('__IDS__', idLit(idsIn('revenue_sellers.tsv'))));
    PAUSED_HC = new Set(pr.map((x) => String(x.seller_id)));
  } catch (e) { console.error(e); PAUSED_HC = new Set(); }
}
const idsIn = (file) => { try { return (file === 'revenue_sellers.tsv' ? revText() : sqlRaw(file)).split('\n').map((l) => l.replace(/\r$/, '').split('\t')[0].trim()).filter((x) => /^[0-9a-f]{24}$/.test(x)); } catch (e) { return []; } };
const idLit = (a) => a.length ? a.map((x) => "'" + x + "'").join(',') : "''";
const sql = (name) => {
  const extra = idsIn('hits_extra.tsv'), moved = idsIn('revenue_sellers.tsv');
  return sqlRaw(name).replace(/WHERE UPPER\(team\) = 'HITS' AND good_seller IS NULL/g, () => "WHERE ((UPPER(team) = 'HITS' AND good_seller IS NULL) OR CAST(seller_id AS STRING) IN (" + idLit(extra) + ")) AND CAST(seller_id AS STRING) NOT IN (" + idLit(moved) + ")");
};

// A Metabase session lasts days, so it is reused between runs instead of logging in every time (each login attempt can feed the login throttle).
// It is stored encrypted with a key derived from CRON_SECRET, so the public blob is useless without that secret.
const sessKey = () => createHash('sha256').update('mbsession:' + (process.env.CRON_SECRET || '')).digest();
async function cachedSession() {
  try {
    if (!process.env.CRON_SECRET) return null;
    const h = await head('ts-tracker/mbs.json');
    const j = JSON.parse(readFileSync(h.path, 'utf8'));
    const d = createDecipheriv('aes-256-gcm', sessKey(), Buffer.from(j.iv, 'hex'));
    d.setAuthTag(Buffer.from(j.tag, 'hex'));
    const id = Buffer.concat([d.update(Buffer.from(j.data, 'hex')), d.final()]).toString('utf8');
    const r = await fetch(METABASE_URL + '/api/user/current', { headers: { 'x-metabase-session': id } });
    return r.ok ? id : null;
  } catch (e) { return null; }
}
async function saveSession(id) {
  try {
    if (!process.env.CRON_SECRET) return;
    const iv = randomBytes(12);
    const c = createCipheriv('aes-256-gcm', sessKey(), iv);
    const data = Buffer.concat([c.update(id, 'utf8'), c.final()]);
    await put('ts-tracker/mbs.json', JSON.stringify({ iv: iv.toString('hex'), tag: c.getAuthTag().toString('hex'), data: data.toString('hex') }), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 0 });
  } catch (e) { console.error(e); }
}

// Metabase throttles logins ("Too many attempts! You must wait N seconds"). Wait it out and retry instead of failing the whole refresh.
async function authHeaders() {
  const t0 = Date.now();
  for (let attempt = 0; ; attempt++) {
    try { return await authHeadersOnce(); } catch (e) {
      const msg = String((e && e.message) || e);
      if (!/Too many attempts/i.test(msg) || attempt >= 2) throw e;
      const secs = Number((/wait (\d+) seconds/.exec(msg) || [])[1]);
      // Every attempt during a throttle makes the next wait longer, so only retry once the stated wait has fully passed, and only if it is short.
      if (!(secs > 0)) throw e; // no countdown given: a long lockout, so do not add more attempts
      const wait = secs + 3;
      if (wait > 100 || Date.now() - t0 + wait * 1000 > 170000) throw e;
      console.error('Metabase login throttled, waiting ' + wait + 's before retry ' + (attempt + 1));
      await new Promise((r) => setTimeout(r, wait * 1000));
    }
  }
}

async function authHeadersOnce() {
  if (METABASE_API_KEY) return { 'x-api-key': METABASE_API_KEY };
  const cs = await cachedSession();
  if (cs) return { 'x-metabase-session': cs };
  const res = await fetch(`${METABASE_URL}/api/session`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ username: process.env.METABASE_USERNAME, password: MB_PASSWORD }),
  });
  const body = await res.json().catch(() => ({}));
  if (!res.ok || !body.id) {
    throw new Error(`Metabase login failed (${res.status}): ${typeof (body.message || body.errors) === 'string' ? (body.message || body.errors) : JSON.stringify(body.message || body.errors || 'check METABASE_USERNAME and METABASE_PASSWORD')}`);
  }
  await saveSession(body.id);
  return { 'x-metabase-session': body.id };
}

async function runQuery(headers, query, db = METABASE_DB_ID) {
  // Saved-question references like {{#7643}} need a card template tag.
  const tags = {};
  for (const m of query.matchAll(/[{][{]#([0-9]+)[^}]*[}][}]/g)) {
    tags['#' + m[1]] = { type: 'card', 'card-id': Number(m[1]), name: '#' + m[1], 'display-name': '#' + m[1] };
  }
  const native = Object.keys(tags).length ? { query, 'template-tags': tags } : { query };
  const res = await fetch(`${METABASE_URL}/api/dataset`, {
    method: 'POST',
    headers: { ...headers, 'content-type': 'application/json' },
    body: JSON.stringify({ database: db, type: 'native', native }),
  });
  const body = await res.json().catch(() => ({}));
  if (!res.ok || body.error || body.status === 'failed' || !body.data) {
    throw new Error(`Metabase query failed (${res.status}): ${body.error || body.message || 'no data'}`);
  }
  const cols = body.data.cols.map((c) => c.name);
  return body.data.rows.map((row) => Object.fromEntries(cols.map((c, i) => [c, row[i]])));
}

// Manual GM overrides: GL (lower case) -> GM.
const GM_OVERRIDE = {}; // the GM now comes from the mapping table; add GL (lower case) -> GM here only to pin one against it
const fixGm = (rows, glKey = 'gc') => { for (const r of rows) { const g = GM_OVERRIDE[String(r[glKey] || '').toLowerCase()]; if (g) r.gm = g; } return rows; };

// TS day rule for the manual TS: Monday = the top 10% of each GL's accounts by W-1 S/GMV (highest first); Tuesday = profitable accounts that are potentials (W-1 spend >= 28,000); Wednesday = the other profitable accounts; Thursday/Friday = everything else.
function tsDays(sellers) {
  const num = (v) => (v == null || v === '' ? null : Number(v));
  const byGl = {};
  sellers.forEach((s) => { (byGl[s.gc] = byGl[s.gc] || []).push(s); });
  Object.values(byGl).forEach((list) => {
    const n = Math.ceil(list.length * 0.1);
    list.filter((s) => num(s.w1_sgmv) != null).sort((a, b) => num(b.w1_sgmv) - num(a.w1_sgmv)).slice(0, n).forEach((s) => { s.ts_day = 'Mon'; });
  });
  sellers.forEach((s) => {
    if (s.ts_day) return;
    const pnl = num(s.w1_pnl);
    s.ts_day = pnl != null && pnl > 0 ? ((num(s.w1_spend) || 0) >= 28000 ? 'Tue' : 'Wed') : 'Thu/Fri';
  });
  return sellers;
}

// Manager id -> name lookup, cached in Blob so the expensive users table is only scanned when a new manager id appears.
async function managerNames(headers, ids) {
  let map = {};
  try {
    const h = await head('ts-tracker/managers.json');
    map = JSON.parse(readFileSync(h.path, 'utf8'));
  } catch (e) { map = {}; }
  const missing = ids.filter((i) => i && !map[i]);
  if (missing.length) {
    const list = missing.map((i) => "'" + String(i).replace(/[^0-9a-zA-Z]/g, '') + "'").join(',');
    const rows = await runQuery(headers, "SELECT CAST(_id AS STRING) id, TRIM(CONCAT(IFNULL(first_name, ''), ' ', IFNULL(last_name, ''))) name FROM nushop.users WHERE CAST(_id AS STRING) IN (" + list + ")");
    rows.forEach((r) => { map[r.id] = String(r.name || '').replace(/ {2,}/g, ' '); });
    await put('ts-tracker/managers.json', JSON.stringify(map), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
  }
  return map;
}

// The same dashboards for the accounts moved from Revenue: each HITS query is reused with its HITS account list swapped for the list in sql/revenue_sellers.tsv (GL and GM from that list). Run by the workflow as /api/refresh?part=r.
// Macro view: daily (spend, ARR, orders, budget) and weekly (BH, S/GMV, RTO, AOV, cancellation, logistics) totals for one account list. runFn(file) runs a sql/ file for that list.
async function macroBuild(runFn) {
  const [daily, weekly] = await Promise.all([runFn('macro_daily.sql'), runFn('macro_weekly.sql')]);
  // GM view: the same numbers per GM (daily for the last 14 days, weekly BH for the last 6 weeks). Own try/catch, so the totals still publish if this part fails.
  let gmDaily = null, gmWeekly = null, gmAssigned = null;
  try {
    const [gd, gw] = await Promise.all([runFn('macro_gm_daily.sql'), runFn('macro_gm_weekly.sql')]);
    fixGm(gd); fixGm(gw); // the GM override works on the GL name, so it is applied before the GLs are added up per GM
    const n = (v) => Number(v) || 0;
    const seen = {}; gmAssigned = {};
    gd.forEach((r) => { const k = r.gm + '|' + r.gc; if (!seen[k]) { seen[k] = 1; gmAssigned[r.gm] = (gmAssigned[r.gm] || 0) + n(r.assigned); } });
    const dm = {};
    gd.forEach((r) => { const k = r.gm + '|' + r.d; const o = dm[k] || (dm[k] = { gm: r.gm, d: r.d, sp: 0, arr: 0, orders: 0, budget: null }); o.sp += n(r.sp); o.arr += n(r.arr); o.orders += n(r.orders); if (r.budget != null) o.budget = (o.budget || 0) + n(r.budget); });
    gmDaily = Object.keys(dm).sort().map((k) => dm[k]);
    const wm = {};
    gw.forEach((r) => { const k = r.gm + '|' + r.w; const o = wm[k] || (wm[k] = { gm: r.gm, w: r.w, ws: r.ws, act: 0, bh: 0, be: 0, sp: 0 }); o.act += n(r.act); o.bh += n(r.bh); o.be += n(r.be); o.sp += n(r.sp); });
    gmWeekly = Object.keys(wm).sort().map((k) => wm[k]);
  } catch (e) { console.error(e); gmDaily = gmWeekly = gmAssigned = null; }
  return { generated_at: new Date().toISOString(), daily, weekly, gmDaily, gmWeekly, gmAssigned };
}

async function refreshRevenue(headers, fast, macroOn) {
  const sql = sqlRaw; // the revenue runs swap the HITS list for the revenue list themselves, so they read the queries unchanged
  const out = {};
  const putJson = (path, obj) => put(path, JSON.stringify(obj), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
  const rv = revText().split('\n').map((l) => l.replace(/\r$/, '').split('\t')).filter((a) => /^[0-9a-f]{24}$/.test((a[0] || '').trim()));
  const q = (s) => "'" + String(s || '').replace(/[^A-Za-z0-9 ._-]/g, '') + "'";
  const rows = rv.map((a) => '(' + q(a[0].trim()) + ', ' + q(a[2]) + ', ' + q(a[3]) + ')').join(', ');
  const LIST = "(SELECT r.seller_id AS seller_id, r.gl AS gl, r.gm AS gm, 2025 AS hit_year, 1 AS hit_month, 0 AS hit2, 'HITS' AS team, CAST(NULL AS STRING) AS good_seller FROM UNNEST(ARRAY<STRUCT<seller_id STRING, gl STRING, gm STRING>>[" + rows + "]) r)";
  const swap = (t) => t
    .replace(/FROM `blitzscale-prod-project\.csv_upload\.hit_master_data`(\s+)WHERE UPPER\(team\) = 'HITS' AND good_seller IS NULL/g, (m, ws) => 'FROM ' + LIST + ' hm' + ws + "WHERE UPPER(hm.team) = 'HITS' AND hm.good_seller IS NULL")
    .replace(/mgr AS \(\s*SELECT CAST\(sm\.seller_id AS STRING\) seller_id,[\s\S]*?GROUP BY 1\s*\)/, () => 'mgr AS (SELECT l.seller_id AS seller_id, l.gm AS gm, l.gl AS gl, l.gl AS gc FROM ' + LIST + ' l)');
  const run = (file, db) => runQuery(headers, swap(sql(file)), db);
  out.list = rv.length;
  try {
    const [meta, sellers, priority] = await Promise.all([run('meta.sql'), run('sellers.sql'), run('priority.sql')]);
    tsDays(sellers);
    await putJson('ts-tracker/data_r.json', { generated_at: new Date().toISOString(), week_start: meta[0].week_start, week_end: meta[0].week_end, total_sellers: meta[0].total_sellers, sellers, priority });
    out.ts = { sellers: sellers.length, priority: priority.length, total: meta[0].total_sellers };
  } catch (e) { console.error(e); out.ts = { error: String(e.message || e).slice(0, 300) }; }
  try {
    if (fast) throw new Error('skipped (fast run)');
    const dRows = await run('arr_daily.sql');
    const dgms = [...new Set(dRows.map((r) => r.gm))].sort();
    const dgcs = [...new Set(dRows.map((r) => r.gc))].sort();
    const daily = { asof: dRows.length ? dRows[0].asof : null, start: dRows.length ? dRows[0].start_date : null, gms: dgms, gcs: dgcs, sel: dRows.map((r) => [r.name, dgms.indexOf(r.gm), dgcs.indexOf(r.gc), JSON.parse(r.a)]) };
    await putJson('ts-tracker/arrdaily_r.json', daily);
    out.arrdaily = { sellers: daily.sel.length };
  } catch (e) { console.error(e); out.arrdaily = { error: String(e.message || e).slice(0, 300) }; }
  try {
    if (fast) throw new Error('skipped (fast run)');
    const mRows = await run('mgmt.sql', Number(process.env.METABASE_MGMT_DB_ID || 6));
    await putJson('ts-tracker/mgmt_r.json', { generated_at: new Date().toISOString(), rows: mRows.map((r) => ({ id: r.seller_id, name: r.name, gl: r.gl, gm: r.gm, best: r.best, w1: r.w1, w1spend: r.w1_spend, spend7: r.spend7, s7: r.s7, prior: r.prior, hit5k: Number(r.hit2) === 1 })) });
    out.mgmt = { accounts: mRows.length };
  } catch (e) { console.error(e); out.mgmt = { error: String(e.message || e).slice(0, 300) }; }
  try {
    if (fast) throw new Error('skipped (fast run)');
    const flRows = await run('flagging.sql');
    let flNeg = null;
    try { flNeg = await run('negremit.sql'); } catch (nErr) { console.error(nErr); }
    await putJson('ts-tracker/flagging_r.json', { generated_at: new Date().toISOString(), rows: flRows, neg_rows: flNeg });
    out.flagging = { accounts: flRows.length, negative: flNeg ? flNeg.length : null };
  } catch (e) { console.error(e); out.flagging = { error: String(e.message || e).slice(0, 300) }; }
  try {
    if (fast) throw new Error('skipped (fast run)');
    const nDb = Number(process.env.METABASE_NPS_DB_ID || 3);
    const [eRows, sRows] = await Promise.all([runQuery(headers, swap(sql('nps_entities.sql')), nDb), runQuery(headers, swap(sql('nps_sellers.sql')), nDb)]);
    const nDays = [...new Set(eRows.flatMap((r) => JSON.parse(r.days).map((x) => x.d)))].sort();
    const npsR = {
      asof: eRows.length ? eRows[0].asof : null,
      days: nDays,
      entities: eRows.map((r) => {
        const byDay = Object.fromEntries(JSON.parse(r.days).map((x) => [x.d, [x.p, x.w, x.x, x.n]]));
        return { level: r.level, name: r.name, gm: r.gm, d: nDays.map((d) => byDay[d] || [0, 0, 0, 0]), lm: [r.lmp, r.lmd, r.lmn] };
      }),
      sellers: sRows.map((r) => ({ gl: r.gl, list: JSON.parse(r.sellers) })),
    };
    await putJson('ts-tracker/nps_r.json', npsR);
    out.nps = { entities: npsR.entities.length, gls_with_sellers: npsR.sellers.length, asof: npsR.asof };
  } catch (e) { console.error(e); out.nps = { error: String(e.message || e).slice(0, 300) }; }
  try {
    if (fast && !macroOn) throw new Error('skipped (fast run)');
    const m = await macroBuild((f) => run(f));
    await putJson('ts-tracker/macro_r.json', m);
    out.macro = { daily: m.daily.length, weekly: m.weekly.length, gm: m.gmDaily ? m.gmDaily.length : 'failed' };
  } catch (e) { console.error(e); out.macro = { error: String(e.message || e).slice(0, 300) }; }
  return out;
}

// Bucket view: the Scaleup data (spend, budget, orders, P&L per seller). Also runs on its own with tier=bucket, so the hourly Bucket view refresh does not rebuild every other tab.
let AC_HC = null; // Anshika's hypercare ids from the latest Bucket view step (HITS team and Moved from Revenue), for the ARR cohort page
let AC_GM = new Map(); // seller id -> GM from the same step
async function bucketRefresh(headers) {
    AC_HC = null;
    AC_GM = new Map();
    let upInfo = null;
    try {
      const rv2 = revText().split('\n').map((l) => l.replace(/\r$/, '').split('\t')).filter((a) => /^[0-9a-f]{24}$/.test((a[0] || '').trim()));
      const lit2 = (s) => "'" + String(s || '').trim().replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'";
      const rvRows2 = rv2.map((a) => '(' + lit2(a[0]) + ', ' + lit2(a[2]) + ', ' + lit2(a[3]) + ')').join(', ');
      const upRaw = await runQuery(headers, sql('scaleup.sql').replace('__ROWS__', rvRows2));
      const upRev = upRaw.filter((r) => r.src === 'revenue' && r.gm !== 'Anshika Satpathy');
      const upStd = fixGm(upRaw.filter((r) => r.src === 'standup'), 'gl').filter((r) => r.gm !== 'Anshika Satpathy');
      const nn = (x) => (x == null ? null : Number(x));
      const mapUp = (r) => ({ i: r.seller_id, n: r.name, gl: r.gl, gm: r.gm, src: r.src, p1: nn(r.p1), p2: nn(r.p2), b: nn(r.budget), a: Number(r.arr) || 0, ys: nn(r.ys), ys2: nn(r.ys2), th: nn(r.th), h7: nn(r.h7), f7: nn(r.f7), hw: nn(r.hw), fw: nn(r.fw), o1: nn(r.o1), ot: nn(r.ot), om: nn(r.om), tsp: nn(r.tsp), yb: nn(r.yb), ysm: nn(r.ysm), sy: r.sb_y || null, st: r.sb_t || null, sw: r.sb_w || null, s3: nn(r.s3), s7: nn(r.s7), be: nn(r.be) });
      const upRows = upRev.concat(upStd).map(mapUp);
      const hcRows = upRaw.filter((r) => r.src === 'revenue' && r.gm === 'Anshika Satpathy').concat(fixGm(upRaw.filter((r) => r.src === 'standup'), 'gl').filter((r) => r.gm === 'Anshika Satpathy')).map((r) => Object.assign(mapUp(r), { hc: 1 }));
      AC_HC = new Set(hcRows.map((r) => String(r.i)));
      upRows.concat(hcRows).forEach((r) => AC_GM.set(String(r.i), r.gm || 'Unassigned'));
      await put('ts-tracker/scaleup_hc.json', JSON.stringify({ generated_at: new Date().toISOString(), hs: upRaw.length ? nn(upRaw[0].hs) : null, sbh: upRaw.length ? nn(upRaw[0].sbh) : null, rows: hcRows }), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
      await put('ts-tracker/scaleup.json', JSON.stringify({ generated_at: new Date().toISOString(), w1: upRaw.length ? Number(upRaw[0].w1) : null, w2: upRaw.length ? Number(upRaw[0].w2) : null, hs: upRaw.length ? nn(upRaw[0].hs) : null, sbh: upRaw.length ? nn(upRaw[0].sbh) : null, bt: upRaw.length ? (upRaw[0].btime || null) : null, rows: upRows }), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
      // Budget tab: daily budget and spend for last week and the running week (sql/budget_week.sql).
      try {
        const bw = await runQuery(headers, sql('budget_week.sql').replace('__ROWS__', rvRows2));
        // bw is one row per seller; the totals by day, bucket and GM are added up here.
        const agg = new Map(), sellers = [];
        for (const r of bw) {
          sellers.push({ i: r.seller_id, n: r.name, b: r.bucket, g: r.gm, l: r.gl, d: r.days });
          for (const part of String(r.days || '').split(';')) {
            if (!part) continue;
            const [d, budget, spend, nocap, maxh] = part.split(':');
            const key = d + '|' + r.bucket + '|' + r.gm;
            if (!agg.has(key)) agg.set(key, { d, bucket: r.bucket, gm: r.gm, budget: null, spend: 0, nocap: 0, maxh: 0 });
            const x = agg.get(key);
            if (budget !== '') x.budget = (x.budget || 0) + Number(budget);
            x.spend += Number(spend); x.nocap += Number(nocap); x.maxh = Math.max(x.maxh, Number(maxh));
          }
        }
        const stamp = new Date().toISOString();
        const rows = [...agg.values()].sort((p, q) => p.d.localeCompare(q.d));
        await put('ts-tracker/budget_sellers.json', JSON.stringify({ generated_at: stamp, sellers }), { access: 'public', contentType: 'application/json' });
        await put('ts-tracker/budget.json', JSON.stringify({ generated_at: stamp, rows }), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
      } catch (bwErr) { console.error(bwErr); }
      upInfo = { revenue: upRev.length, standup: upStd.length, with_pnl1: upRows.filter((r) => r.p1 != null).length, with_budget: upRows.filter((r) => r.b != null).length };
    } catch (uErr2) { console.error(uErr2); upInfo = { error: String(uErr2.message || uErr2).replace(/\s+/g, ' ').slice(0, 900) }; }
  return upInfo;
}

// Peak accounts tab: the highest single-day Meta spend ever reached by each Moved from Revenue seller (sql/peak.sql). Runs in the full refresh, or on demand with peak=1 on the Bucket-only run.
async function peakRefresh(headers) {
  let info = null;
  try {
    const rows = await runQuery(headers, sql('peak.sql').replace('__IDS__', idLit(idsIn('revenue_sellers.tsv'))));
    await put('ts-tracker/peak.json', JSON.stringify({ generated_at: new Date().toISOString(), rows: rows.map((r) => ({ i: String(r.seller_id), pk: Number(r.pk) || 0, pd: r.pd ? String(r.pd) : null })) }), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
    info = { sellers: rows.length };
  } catch (pkErr) { console.error(pkErr); info = { error: String(pkErr.message || pkErr).replace(/\s+/g, ' ').slice(0, 900) }; }
  return info;
}

export default async function handler(req, res) {
  const secret = process.env.CRON_SECRET;
  if (!secret || req.headers.authorization !== `Bearer ${secret}`) {
    return res.status(401).json({ error: 'Unauthorized' });
  }
  const hasLogin = METABASE_API_KEY || (process.env.METABASE_USERNAME && MB_PASSWORD);
  if (!METABASE_URL || !hasLogin) {
    return res.status(500).json({ error: 'Set METABASE_URL and either METABASE_API_KEY or METABASE_USERNAME and METABASE_PASSWORD' });
  }
  res.status(200);
  res.setHeader('content-type', 'application/x-ndjson');
  res.setHeader('cache-control', 'no-store');
  const emitLine = (o) => res.write(JSON.stringify(o) + '\n');
  sink = (path, body) => { res.write('{"path":' + JSON.stringify(path) + ',"json":' + body + '}\n'); };
  try {
    const headers = await authHeaders();
    await loadDynamicRevenue(headers);
    if (req.query && req.query.tier === 'bucket') { const bk = await bucketRefresh(headers); const pkb = req.query.peak === '1' ? await peakRefresh(headers) : 'not requested'; emitLine({ summary: { ok: true, bucket: bk, peak: pkb } }); return res.end(); }
    // Fast runs (tier=fast) skip the slow-changing, heavy datasets; the first run of the day does everything.
    const fast = !!(req.query && req.query.tier === 'fast');
    if (req.query && req.query.part === 'r') { emitLine({ summary: { ok: true, revenue: await refreshRevenue(headers, fast, !!(req.query && req.query.macro === '1')) } }); return res.end(); }
    const [meta, sellers, priority] = await Promise.all([
      runQuery(headers, sql('meta.sql')),
      runQuery(headers, sql('sellers.sql')),
      runQuery(headers, sql('priority.sql')),
    ]);
    fixGm(sellers); fixGm(priority); tsDays(sellers);
    const data = {
      generated_at: new Date().toISOString(),
      week_start: meta[0].week_start,
      week_end: meta[0].week_end,
      total_sellers: meta[0].total_sellers,
      sellers,
      priority,
    };
    const blob = await put('ts-tracker/data.json', JSON.stringify(data), {
      access: 'public',
      contentType: 'application/json',
      addRandomSuffix: false,
      allowOverwrite: true,
      cacheControlMaxAge: 60,
    });
    // ARR section: its own try/catch so an ARR problem never blocks the TS data above.
    let arrInfo = null;
    try {
      if (fast) throw new Error('skipped (fast run)');
      const arrRows = fixGm(await runQuery(headers, sql('arr.sql')));
      const gms = [...new Set(arrRows.map((r) => r.gm))].sort();
      const gcs = [...new Set(arrRows.map((r) => r.gc))].sort();
      const arr = { asof: arrRows.length ? arrRows[0].asof : null, gms, gcs, sel: [], rows: [] };
      arrRows.forEach((r, i) => {
        arr.sel.push([r.name, Number(r.handover), gms.indexOf(r.gm), gcs.indexOf(r.gc), 0]);
        for (const m of JSON.parse(r.months)) arr.rows.push([i, m.ym, m.arr]);
      });
      await put('ts-tracker/arr.json', JSON.stringify(arr), {
        access: 'public',
        contentType: 'application/json',
        addRandomSuffix: false,
        allowOverwrite: true,
        cacheControlMaxAge: 60,
      });
      const dRows = fixGm(await runQuery(headers, sql('arr_daily.sql')));
      const dgms = [...new Set(dRows.map((r) => r.gm))].sort();
      const dgcs = [...new Set(dRows.map((r) => r.gc))].sort();
      const daily = {
        asof: dRows.length ? dRows[0].asof : null,
        start: dRows.length ? dRows[0].start_date : null,
        gms: dgms,
        gcs: dgcs,
        sel: dRows.map((r) => [r.name, dgms.indexOf(r.gm), dgcs.indexOf(r.gc), JSON.parse(r.a)]),
      };
      await put('ts-tracker/arrdaily.json', JSON.stringify(daily), {
        access: 'public',
        contentType: 'application/json',
        addRandomSuffix: false,
        allowOverwrite: true,
        cacheControlMaxAge: 60,
      });
      arrInfo = { sellers: arr.sel.length, asof: arr.asof, daily_sellers: daily.sel.length };
    } catch (arrErr) {
      console.error(arrErr);
      arrInfo = { error: String(arrErr.message || arrErr) };
    }
    // Management board: own try/catch too. It reads saved questions, so it runs on the database those questions belong to.
    let mgmtInfo = null;
    try {
      if (fast) throw new Error('skipped (fast run)');
      const mRows = fixGm(await runQuery(headers, sql('mgmt.sql'), Number(process.env.METABASE_MGMT_DB_ID || 6)), 'gl');
      const mgmt = {
        generated_at: new Date().toISOString(),
        rows: mRows.map((r) => ({
          id: r.seller_id, name: r.name, gl: r.gl, gm: r.gm, best: r.best, w1: r.w1,
          w1spend: r.w1_spend, spend7: r.spend7, s7: r.s7, prior: r.prior, hit5k: Number(r.hit2) === 1,
        })),
      };
      await put('ts-tracker/mgmt.json', JSON.stringify(mgmt), {
        access: 'public',
        contentType: 'application/json',
        addRandomSuffix: false,
        allowOverwrite: true,
        cacheControlMaxAge: 60,
      });
      mgmtInfo = { accounts: mgmt.rows.length };
    } catch (mErr) {
      console.error(mErr);
      mgmtInfo = { error: String(mErr.message || mErr) };
    }
    // Scaling opportunity: profitable HITS accounts vs their breakeven S/GMV and budgets. Own try/catch.
    let scInfo = null;
    try {
      if (fast) throw new Error('skipped (fast run)');
      const scHits = fixGm(await runQuery(headers, sql('scaling.sql')), 'gl'); scHits.forEach((r) => { r.src = 'hits'; });
      // Same logic for the accounts moved from Revenue: list and GL / GM from sql/revenue_sellers.tsv (not the manager table).
      let scRev = [], scRevErr = null;
      try {
        const rvS = revText().split('\n').map((l) => l.replace(/\r$/, '').split('\t')).filter((a) => /^[0-9a-f]{24}$/.test((a[0] || '').trim()));
        const q = (s) => "'" + String(s || '').replace(/[^A-Za-z0-9 ._-]/g, '') + "'";
        const rowsLit = rvS.map((a) => '(' + q(a[0].trim()) + ', ' + q(a[2]) + ', ' + q(a[3]) + ')').join(', ');
        scRev = await runQuery(headers, sql('scaling_r.sql').replace('__ROWS__', rowsLit));
        const have = new Set(scHits.map((r) => r.seller_id));
        scRev = scRev.filter((r) => !have.has(r.seller_id)); scRev.forEach((r) => { r.src = 'revenue'; });
      } catch (rErr) { console.error(rErr); scRevErr = String(rErr.message || rErr); }
      const scRows = scHits.concat(scRev);
      await put('ts-tracker/scaling.json', JSON.stringify({ generated_at: new Date().toISOString(), rows: scRows }), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
      scInfo = { accounts: scRows.length, hits: scHits.length, revenue: scRev.length, revError: scRevErr };
    } catch (sErr) { console.error(sErr); scInfo = { error: String(sErr.message || sErr) }; }

    // Standup: GL / GM wise daily numbers for HITS accounts. Own try/catch.
    let suInfo = null;
    try {
      const suAcc = fixGm(await runQuery(headers, sql('standup.sql')), 'gl');
      const suMap = {};
      suAcc.forEach((a) => {
        const k = a.gl + '||' + a.gm;
        const o = suMap[k] || (suMap[k] = { gl: a.gl, gm: a.gm, assigned: 0, spend3500: 0, y_live: 0, t_live: 0, arr_y: 0, paused: 0, calls: 0, called: 0, bh_den: 0, bh_num: 0, be_num: 0 });
        o.assigned++;
        if (a.w1_spend >= 3000) { o.bh_den++; if (a.w1_pnl != null && a.w1_pnl >= 5) o.bh_num++; if (a.w1_pnl != null && a.w1_pnl > 0) o.be_num++; }
        if (a.mg7 >= 3500) o.spend3500++;
        if (a.y_sp > 10) o.y_live++;
        if (a.t_sp > 10) o.t_live++;
        o.arr_y += Math.round(a.arr_y || 0);
        if (a.was_live == 1 && a.y_sp <= 10 && a.d2_sp <= 10) o.paused++;
        o.calls += Number(a.calls) || 0;
        if (a.calls > 0) o.called++;
      });
      const suRows = Object.values(suMap);
      const suAccounts = suAcc.map((a) => ({ i: a.seller_id, n: a.name, gl: a.gl, gm: a.gm, s7: Math.round(a.mg7), ys: Math.round(a.y_sp), ts: Math.round(a.t_sp), p: (a.was_live == 1 && a.y_sp <= 10 && a.d2_sp <= 10) ? 1 : 0, arr: Math.round(a.arr_y || 0), c: Number(a.calls) || 0, d2: Math.round(a.d2_sp || 0), w1: Math.round(a.w1_spend || 0), wp: a.w1_pnl == null ? null : Math.round(a.w1_pnl * 10) / 10 }));
      await put('ts-tracker/standup.json', JSON.stringify({ generated_at: new Date().toISOString(), rows: suRows, accounts: suAccounts }), {
        access: 'public',
        contentType: 'application/json',
        addRandomSuffix: false,
        allowOverwrite: true,
        cacheControlMaxAge: 60,
      });
      suInfo = { rows: suRows.length };
    } catch (uErr) {
      console.error(uErr);
      suInfo = { error: String(uErr.message || uErr) };
    }
    // Standup for the accounts moved from Revenue (list and new GL / GM in sql/revenue_sellers.tsv). Same numbers and rollup as the HITS standup. Own try/catch.
    let surInfo = null;
    try {
      const rv = revText().split('\n').map((l) => l.replace(/\r$/, '').split('\t')).filter((a) => /^[0-9a-f]{20,24}$/.test((a[0] || '').trim()));
      const lit = (s) => "'" + String(s || '').trim().replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'";
      const rvRows = rv.map((a) => '(' + lit(a[0]) + ', ' + lit(a[2]) + ', ' + lit(a[3]) + ')').join(', ');
      const surAcc = await runQuery(headers, sql('standup_r.sql').replace('__ROWS__', rvRows));
      const surMap = {};
      surAcc.forEach((a) => {
        const k = a.gl + '||' + a.gm;
        const o = surMap[k] || (surMap[k] = { gl: a.gl, gm: a.gm, assigned: 0, spend3500: 0, y_live: 0, t_live: 0, arr_y: 0, paused: 0, calls: 0, called: 0, bh_den: 0, bh_num: 0, be_num: 0 });
        o.assigned++;
        if (a.w1_spend >= 3000) { o.bh_den++; if (a.w1_pnl != null && a.w1_pnl >= 5) o.bh_num++; if (a.w1_pnl != null && a.w1_pnl > 0) o.be_num++; }
        if (a.mg7 >= 3500) o.spend3500++;
        if (a.y_sp > 10) o.y_live++;
        if (a.t_sp > 10) o.t_live++;
        o.arr_y += Math.round(a.arr_y || 0);
        if (a.was_live == 1 && a.y_sp <= 10 && a.d2_sp <= 10) o.paused++;
        o.calls += Number(a.calls) || 0;
        if (a.calls > 0) o.called++;
      });
      const surRows = Object.values(surMap);
      const surAccounts = surAcc.map((a) => ({ i: a.seller_id, n: a.name, gl: a.gl, gm: a.gm, s7: Math.round(a.mg7), ys: Math.round(a.y_sp), ts: Math.round(a.t_sp), p: (a.was_live == 1 && a.y_sp <= 10 && a.d2_sp <= 10) ? 1 : 0, arr: Math.round(a.arr_y || 0), c: Number(a.calls) || 0, d2: Math.round(a.d2_sp || 0), w1: Math.round(a.w1_spend || 0), wp: a.w1_pnl == null ? null : Math.round(a.w1_pnl * 10) / 10 }));
      await put('ts-tracker/standupr.json', JSON.stringify({ generated_at: new Date().toISOString(), rows: surRows, accounts: surAccounts }), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
      surInfo = { listed: rv.length, accounts: surAcc.length, rows: surRows.length };
    } catch (rErr) { console.error(rErr); surInfo = { error: String(rErr.message || rErr).replace(/\s+/g, ' ').slice(0, 900) }; }

    // Core view: days since the last spend of every standup account (1k-5k HITS and moved from Revenue), for the Core view section of the Standup tab. Own try/catch.
    let lsInfo = null;
    try {
      const lsRows = await runQuery(headers, sql('lastspend.sql').replace('__IDS__', idLit(idsIn('revenue_sellers.tsv'))));
      await put('ts-tracker/lastspend.json', JSON.stringify({ generated_at: new Date().toISOString(), rows: lsRows.map((r) => [String(r.seller_id), r.last_spend ? String(r.last_spend) : '', r.paused_days == null ? null : Number(r.paused_days), Math.round(Number(r.arr15) || 0), Math.round(Number(r.arr21) || 0)]) }), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
      lsInfo = { accounts: lsRows.length, paused15: lsRows.filter((r) => Number(r.paused_days) >= 15).length };
    } catch (lsErr) { console.error(lsErr); lsInfo = { error: String(lsErr.message || lsErr).replace(/\s+/g, ' ').slice(0, 900) }; }

    let upInfo = await bucketRefresh(headers);
    const pkInfo = fast ? { skipped: 'fast run' } : await peakRefresh(headers);

    // Nov HITS cohort (Scaleup tab, "Nov HITS" section): sellers whose first HIT month is Nov 2026 (team HITS, no good-seller tag), with budget, 15-day average spend and ARR, P&L of the last two weeks and S/GMV over 7 days, 3 days and today. Own try/catch; runs on every refresh like Scaleup.
    let novInfo = null;
    try {
      const nvRaw = await runQuery(headers, sql('nov.sql'));
      const nn3 = (x) => (x == null ? null : Number(x));
      const nvRows = fixGm(nvRaw, 'gl').map((r) => ({ i: r.seller_id, n: r.name, gl: r.gl, gm: r.gm, p1: nn3(r.p1), p2: nn3(r.p2), b: nn3(r.budget), sp15: nn3(r.sp15), a15: nn3(r.arr15), s7: nn3(r.s7), s3: nn3(r.s3), s0: nn3(r.s0), tsp: nn3(r.tsp), be: nn3(r.be) }));
      await put('ts-tracker/nov.json', JSON.stringify({ generated_at: new Date().toISOString(), w1: nvRaw.length ? Number(nvRaw[0].w1) : null, w2: nvRaw.length ? Number(nvRaw[0].w2) : null, rows: nvRows }), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
      novInfo = { sellers: nvRows.length, with_breakeven: nvRows.filter((r) => r.be != null).length, with_today_sgmv: nvRows.filter((r) => r.s0 != null).length };
    } catch (nvErr) { console.error(nvErr); novInfo = { error: String(nvErr.message || nvErr).replace(/\s+/g, ' ').slice(0, 900) }; }

    // Retention recovery: accounts (HITS and moved from Revenue) once at high spend and ARR but paused for 15 days. Heavy, so it only runs on full runs.
    let retInfo = null;
    try {
      if (fast) throw new Error('skipped (fast run)');
      const rv3 = revText().split('\n').map((l) => l.replace(/\r$/, '').split('\t')).filter((a) => /^[0-9a-f]{24}$/.test((a[0] || '').trim()));
      const lit3 = (s) => "'" + String(s || '').trim().replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'";
      const rvRows3 = rv3.map((a) => '(' + lit3(a[0]) + ', ' + lit3(a[2]) + ', ' + lit3(a[3]) + ')').join(', ');
      const rtRaw = await runQuery(headers, sql('retention.sql').replace('__ROWS__', rvRows3));
      const rtRev = rtRaw.filter((r) => r.src === 'revenue');
      const rtHits = fixGm(rtRaw.filter((r) => r.src === 'hits'), 'gl');
      const rtRows = rtRev.concat(rtHits).map((r) => ({ i: r.seller_id, n: r.name, gl: r.gl, gm: r.gm, src: r.src, pk: Number(r.pk) || 0, pkw: r.pkw, pa: Number(r.pa) || 0, pam: Number(r.pam) || null, ca: Number(r.ca) || 0, lw: r.lw }));
      await put('ts-tracker/retention.json', JSON.stringify({ generated_at: new Date().toISOString(), rows: rtRows }), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
      retInfo = { revenue: rtRev.length, hits: rtHits.length };
    } catch (rtErr) { console.error(rtErr); retInfo = { error: String(rtErr.message || rtErr).replace(/\s+/g, ' ').slice(0, 900) }; }

    // Google standup (dashboard 837 Google 2 definitions): one row per 1k-5k seller, rolled up per GL / GM. Own try/catch.
    let sugInfo = null;
    try {
      if (fast && !(req.query && req.query.google === '1')) throw new Error('skipped (fast run)'); // the 3 pm run passes google=1
      // Moved from Revenue accounts shown in their own section: sql/google_revenue.tsv (seller_id, name, google_gl, meta_gl, meta_gm).
      const revG = {};
      readFileSync(join(process.cwd(), 'sql', 'google_revenue.tsv'), 'utf8').split('\n').forEach((l) => { const p = l.replace(/\r$/, '').split('\t'); if (/^[0-9a-f]{24}$/.test((p[0] || '').trim()) && p[2]) revG[p[0].trim()] = { n: (p[1] || '').trim(), gl: p[2].trim(), mgl: (p[3] || '').trim(), mgm: (p[4] || '').trim() }; });
      const sqlStr = (s) => "'" + String(s).replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'";
      const xRows = Object.keys(revG).map((id) => 'STRUCT(' + sqlStr(id) + ' AS sid, ' + sqlStr(revG[id].n) + ' AS sname)').join(', ');
      const sugRaw = await runQuery(headers, sql('google_standup.sql').replace('__XROWS__', () => xRows));
      const mgrMap = await managerNames(headers, [...new Set(sugRaw.flatMap((a) => [a.gl_id, a.gm_id, a.mgl_id, a.mgm_id]))]);
      const sugAcc = fixGm(sugRaw.map((a) => ({ ...a, gl: mgrMap[a.gl_id] || 'Unassigned', gm: mgrMap[a.gm_id] || 'Unassigned', mgl: mgrMap[a.mgl_id] || 'Unassigned', mgm: mgrMap[a.mgm_id] || 'Unassigned' })), 'gl');
      sugAcc.forEach((a) => { const g = GM_OVERRIDE[String(a.mgl || '').toLowerCase()]; if (g) a.mgm = g; }); // the Harsh Pratapsingh pin also applies to the Meta GM
      // Google GL / GM from the list in sql/google_map.tsv (seller_id, google_gl, google_gm). Sellers that are not in the list keep the manager-table mapping.
      const gMap = {};
      readFileSync(join(process.cwd(), 'sql', 'google_map.tsv'), 'utf8').split('\n').forEach((l) => { const p = l.replace(/\r$/, '').split('\t'); if (/^[0-9a-f]{24}$/.test((p[0] || '').trim()) && p[1]) gMap[p[0].trim()] = { gl: p[1].trim(), gm: (p[2] || '').trim() || 'Rajat Raghav' }; });
      let gListed = 0;
      const gUnlisted = [];
      sugAcc.forEach((a) => { const m = gMap[a.seller_id]; if (m) { a.gl = m.gl; a.gm = m.gm; gListed++; } else gUnlisted.push(a.seller_id); });
      // One spelling per Google GL, so the same person does not show twice.
      const G_NAME = { ishu: 'Ishu Kumar', 'ishu kumar': 'Ishu Kumar', utpal: 'Utpal Mishra', sangam: 'Sangam Chandra', 'sai prasad': 'Sai Prasad Shet', 'saiprasad shet': 'Sai Prasad Shet', 'sai prasad shet': 'Sai Prasad Shet', rishabh: 'Rishabh Jaiswal', himank: 'Himank Dhamaniya', 'himank dhamaniya': 'Himank Dhamaniya', eva: 'Eva Ambust', aisurya: 'Aisurya Priyadarshini', dhruv: 'Dhruv Garg', anish: 'Anish Dutta', nishant: 'Nishant Kumar', tejas: 'Tejas Mathurkar' };
      const gName = (s) => G_NAME[String(s || '').trim().toLowerCase()] || String(s || '').trim();
      // Enterprise GLs sit under Adarsh in their own section; the listed Moved from Revenue accounts sit in theirs.
      const ENT_GL = ['Anish Dutta', 'Nishant Kumar', 'Tejas Mathurkar'];
      sugAcc.forEach((a) => {
        const rv = CARD_IDS.has(a.seller_id) ? revG[a.seller_id] : null;
        a.sg = '';
        if (rv) { a.sg = 'rev'; a.gl = rv.gl; a.gm = 'Rajat Raghav'; a.mgl = rv.mgl || a.mgl; if (a.mgm === 'Unassigned') a.mgm = rv.mgm || a.mgm; if (rv.n) a.name = rv.n; }
        a.gl = gName(a.gl);
        if (!rv && ENT_GL.includes(a.gl)) { a.sg = 'ent'; a.gm = 'Adarsh Pandey'; }
      });
      // Only the agreed seller set (1k-5k HITS and the card 19838 list); the Enterprise section is kept as it is.
      const hitsSet = new Set((await runQuery(headers, sql('universe_hits.sql'))).map((x) => String(x.seller_id)));
      const sugKept = sugAcc.filter((a) => a.sg === 'ent' || CARD_IDS.has(a.seller_id) || hitsSet.has(a.seller_id));
      sugAcc.length = 0; sugKept.forEach((a) => sugAcc.push(a));
      const sugMap = {};
      const n1 = (v) => Number(v) || 0;
      sugAcc.forEach((a) => {
        const k = a.sg + '||' + a.gl + '||' + a.gm + '||' + a.mgl + '||' + a.mgm;
        const o = sugMap[k] || (sugMap[k] = { sg: a.sg, gl: a.gl, gm: a.gm, mgl: a.mgl, mgm: a.mgm, sellers: 0, golive: 0, y_live: 0, y_sp: 0, t_live: 0, t_sp: 0, ysp: 0, s35: 0, paused: 0 });
        o.sellers++;
        o.ysp += n1(a.y_amt);
        o.s35 += n1(a.mg7) >= 3500 ? 1 : 0;
        o.paused += n1(a.paused);
        o.golive += n1(a.golive);
        o.y_live += n1(a.y_live);
        o.y_sp += n1(a.y_spend);
        o.t_live += n1(a.t_live);
        o.t_sp += n1(a.t_spend);
      });
      const sugRows = Object.values(sugMap);
      const sugAccounts = sugAcc.map((a) => ({ sg: a.sg, i: a.seller_id, n: a.name, gl: a.gl, gm: a.gm, mgl: a.mgl, mgm: a.mgm, g: n1(a.golive), yl: n1(a.y_live), ys: n1(a.y_spend), tl: n1(a.t_live), ts: n1(a.t_spend), ya: Math.round(n1(a.y_amt) * 100) / 100, ta: Math.round(n1(a.t_amt) * 100) / 100, ls: Math.round(n1(a.life_amt)), s7: Math.round(n1(a.mg7)), p: n1(a.paused) }));
      await put('ts-tracker/standupg.json', JSON.stringify({ generated_at: new Date().toISOString(), rows: sugRows, accounts: sugAccounts }), {
        access: 'public',
        contentType: 'application/json',
        addRandomSuffix: false,
        allowOverwrite: true,
        cacheControlMaxAge: 60,
      });
      sugInfo = { rows: sugRows.length, sellers: sugAcc.length, enterprise: sugAcc.filter((a) => a.sg === 'ent').length, revenue_moved: sugAcc.filter((a) => a.sg === 'rev').length, google_map: { listed: gListed, not_listed: gUnlisted.length, not_listed_ids: gUnlisted.slice(0, 40) } };
    } catch (gErr) {
      console.error(gErr);
      sugInfo = { error: String(gErr.message || gErr) };
    }
    // Macro view (1k-5k HITS): daily and weekly totals. Built by full runs, or by a light run with macro=1. Own try/catch.
    let macroInfo = null;
    try {
      if (fast && !(req.query && req.query.macro === '1')) throw new Error('skipped (fast run)');
      const mac = await macroBuild((f) => runQuery(headers, sql(f)));
      // Visibility sub-section: the Moved from Revenue list is read from card 19838's own SQL, so it is not copied into the repo. Own try/catch, so Macro view still publishes.
      try {
        const ids = idsIn('revenue_sellers.tsv'); // the card 19838 list
        mac.visibility = await runQuery(headers, sql('macro_visibility.sql').replace('__IDS__', ids.map((i) => "'" + i + "'").join(', ')).replace('__EXTRA__', idLit(idsIn('hits_extra.tsv'))));
        mac.visibilityListed = ids.length;
      } catch (vErr) { console.error(vErr); mac.visibility = null; mac.visibilityError = String(vErr.message || vErr).slice(0, 200); }
      await put('ts-tracker/macro.json', JSON.stringify(mac));
      macroInfo = { daily: mac.daily.length, weekly: mac.weekly.length, gm: mac.gmDaily ? mac.gmDaily.length : 'failed', visibility: mac.visibility ? mac.visibility.length : mac.visibilityError };
    } catch (mErr) {
      console.error(mErr);
      macroInfo = { error: String(mErr.message || mErr).slice(0, 300) };
    }
    // Hit cohorts (M6 ARR view): one row per seller that hit since 2025, with early metrics and the ARR six months after the hit month. Built with the Macro view. Own try/catch.
    // The query runs once per hit year (2025, 2026, 2027+) so each result stays under Metabase's 2,000-row limit.
    let carrInfo = null;
    try {
      if (fast && !(req.query && req.query.macro === '1')) throw new Error('skipped (fast run)');
      const base = sql('cohort_arr.sql');
      const parts = ['AND hit_year_week < 202601', 'AND hit_year_week >= 202601 AND hit_year_week < 202701', 'AND hit_year_week >= 202701'];
      let cr = [];
      for (const p of parts) cr = cr.concat(await runQuery(headers, base.replace('/*PART*/', p)));
      const cols = ['id', 'nm', 'hw', 't5k', 'm6m', 'sp', 'tg', 'gmv', 'dl', 'rt', 'cn', 'o', 'nmv', 'pr', 'm6', 'cur', 'c1', 'c2'];
      const txt = new Set(['id', 'nm', 'c1', 'c2']);
      await put('ts-tracker/cohort_m6.json', JSON.stringify({ generated_at: new Date().toISOString(), cols, rows: cr.map((x) => cols.map((c) => (txt.has(c) ? String(x[c] == null ? '' : x[c]) : Number(x[c]) || 0))) }));
      carrInfo = { rows: cr.length };
    } catch (cErr) {
      console.error(cErr);
      carrInfo = { error: String(cErr.message || cErr).slice(0, 300) };
    }
    // Diwali Pause recovery: Meta budgets and spend for the sellers paused over Diwali. The 26 Oct budget is fixed history, so it is fetched once and cached in Blob. Own try/catch.
    const dpRun = async (dpFile, dpOut, dpC1, dpC2) => {
    try {
      const dpSellers = readFileSync(join(process.cwd(), 'sql', dpFile), 'utf8').split('\n').map((l) => l.replace(/\r$/, '').split('\t')).filter((a) => /^[0-9a-f]{24}$/.test((a[0] || '').trim())).map((a) => ({ i: a[0].trim(), n: (a[1] || '').trim() }));
      const dpIds = dpSellers.map((s) => "'" + s.i + "'").join(',');
      let oct = null;
      try { const oh = await head(dpC1); oct = JSON.parse(readFileSync(oh.path, 'utf8')); } catch (e) { oct = null; }
      let octRows = null;
      if (!oct) {
        const orows = await runQuery(headers, sql('diwali_oct.sql').replace(/__IDS__/g, dpIds));
        octRows = orows.length;
        oct = {}; orows.forEach((r) => { oct[r.seller_id] = r.b_oct26; });
        if (orows.length) await put(dpC1, JSON.stringify(oct), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
      }
      const dy = {}; (await runQuery(headers, sql('diwali.sql').replace(/__IDS__/g, dpIds))).forEach((r) => { dy[r.seller_id] = r; });
      // ARR and Orders sections: spend (Meta + Google), ARR, orders, GL and GM for 26 Oct (fetched once, cached) and yesterday. Own try/catch so the budget section never depends on it.
      const xInfo = {};
      const xOct = {}, xY = {};
      try {
        const mkq = (name, day) => sql(name).replace(/__IDS__/g, dpIds).replace(/__DAY__/g, day);
        const DY = "DATE_SUB(CURRENT_DATE('Asia/Kolkata'), INTERVAL 1 DAY)", DO = "DATE('2026-10-26')";
        const ordq = async (day) => {
          try { return await runQuery(headers, mkq('diwali_ord.sql', day)); }
          catch (e1) { xInfo.ord_fallback = String(e1.message || e1).slice(0, 200); return await runQuery(headers, mkq('diwali_ord.sql', day).replace('COUNT(DISTINCT oi.order_id)', 'COUNT(*)')); }
        };
        let x0 = null;
        try { const xh = await head(dpC2); x0 = JSON.parse(readFileSync(xh.path, 'utf8')); } catch (e) { x0 = null; }
        if (!x0) {
          const xs = await runQuery(headers, mkq('diwali_x.sql', DO));
          const os = await ordq(DO);
          x0 = {}; xs.forEach((r) => { x0[r.seller_id] = { s: Number(r.sp) || 0, a: Number(r.arr) || 0, o: 0 }; });
          os.forEach((r) => { if (x0[r.seller_id]) x0[r.seller_id].o = Number(r.ord) || 0; });
          if (xs.length) await put(dpC2, JSON.stringify(x0), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
        }
        Object.assign(xOct, x0);
        const ys = await runQuery(headers, mkq('diwali_x.sql', DY));
        ys.forEach((r) => { xY[r.seller_id] = { s: Number(r.sp) || 0, a: Number(r.arr) || 0, o: 0, gl: r.gl || null, gm: r.gm || null }; });
        (await ordq(DY)).forEach((r) => { if (xY[r.seller_id]) xY[r.seller_id].o = Number(r.ord) || 0; });
        xInfo.oct = Object.keys(xOct).length; xInfo.yday = Object.keys(xY).length;
      } catch (xErr) { console.error(xErr); xInfo.error = String(xErr.message || xErr).slice(0, 300); }
      const dpRows = dpSellers.map((s) => ({ i: s.i, n: s.n, b_oct: oct[s.i] == null ? null : oct[s.i], b_yday: dy[s.i] && dy[s.i].b_yday != null ? dy[s.i].b_yday : null, sp_yday: dy[s.i] ? dy[s.i].sp_yday : null,
        gl: xY[s.i] ? xY[s.i].gl : null, gm: xY[s.i] ? xY[s.i].gm : null,
        s0: xOct[s.i] ? xOct[s.i].s : null, a0: xOct[s.i] ? xOct[s.i].a : null, o0: xOct[s.i] ? xOct[s.i].o : null,
        s1: xY[s.i] ? xY[s.i].s : null, a1: xY[s.i] ? xY[s.i].a : null, o1: xY[s.i] ? xY[s.i].o : null }));
      fixGm(dpRows, 'gl'); await put(dpOut, JSON.stringify({ generated_at: new Date().toISOString(), rows: dpRows }), { access: 'public', contentType: 'application/json', addRandomSuffix: false, allowOverwrite: true, cacheControlMaxAge: 60 });
      return { sellers: dpRows.length, with_oct: dpRows.filter((r) => r.b_oct != null).length, with_yday: dpRows.filter((r) => r.b_yday != null).length, oct_query_rows: octRows, x: xInfo };
    } catch (dErr) { console.error(dErr); return { error: String(dErr.message || dErr) }; }
    };
    // Restart recovery: the 99 sellers paused over Diwali. Baseline recovery: the sellers that were in the 26 Oct baseline.
    const dpInfo = fast ? { skipped: 'fast run' } : await dpRun('diwali_sellers.tsv', 'ts-tracker/diwali.json', 'ts-tracker/diwali-oct.json', 'ts-tracker/diwali-oct3.json');
    const dpInfo2 = fast ? { skipped: 'fast run' } : await dpRun('baseline_sellers.tsv', 'ts-tracker/diwali2.json', 'ts-tracker/diwali2-oct.json', 'ts-tracker/diwali2-oct3.json');
    // Flagging (private): HITS accounts running only engagement campaigns. Stored under a name derived from CRON_SECRET; served only with the access code.
    let flInfo = null;
    try {
      if (fast) throw new Error('skipped (fast run)');
      const flRows = fixGm(await runQuery(headers, sql('flagging.sql')), 'gl');
      let flNeg = null;
      try { flNeg = fixGm(await runQuery(headers, sql('negremit.sql')), 'gl'); } catch (nErr) { console.error(nErr); }
      await put('ts-tracker/flagging.json', JSON.stringify({ generated_at: new Date().toISOString(), rows: flRows, neg_rows: flNeg }), {
        access: 'public',
        contentType: 'application/json',
        addRandomSuffix: false,
        allowOverwrite: true,
        cacheControlMaxAge: 60,
      });
      flInfo = { accounts: flRows.length, negative: flNeg ? flNeg.length : null };
    } catch (fErr) {
      console.error(fErr);
      flInfo = { error: String(fErr.message || fErr) };
    }
    // HIT1 seller ARR cohorts (Metabase card 11020 logic): own try/catch, runs on database 6.
    let cohInfo = null;
    let pfIds = [];
    const acMeta = new Map(); // id -> [name, hit month, 1 if Moved from Revenue]
    try {
      if (fast) throw new Error('skipped (fast run)');
      const cRows = await runQuery(headers, sql('cohorts.sql'), Number(process.env.METABASE_MGMT_DB_ID || 6));
      const MS = Array.from({ length: 13 }, (_, i) => i);
      const cohorts = { generated_at: new Date().toISOString(), latest: cRows.length ? cRows[0].latest : null,
        target: [1859, 4035, 4960, 5824, 6647, 6971, 7435, null, null, null, null, null, null],
        cohorts: cRows.map((r) => ({ k: r.hit_year_month, n: r.seller_count, m: MS.map((i) => r['m' + i]) })),
        sellers: cRows.flatMap((r) => JSON.parse(r.sellers).map((x) => ({ i: x.i, n: x.n, k: r.hit_year_month, t: x.t, a: MS.map((i) => x['a' + i]), o: x.o, g: x.g, c: x.c }))) };
      await put('ts-tracker/cohorts.json', JSON.stringify(cohorts), {
        access: 'public',
        contentType: 'application/json',
        addRandomSuffix: false,
        allowOverwrite: true,
        cacheControlMaxAge: 60,
      });
      pfIds = pfIds.concat(cohorts.sellers.map((x) => x.i));
      cohorts.sellers.forEach((x) => { if (!acMeta.has(x.i)) acMeta.set(x.i, [x.n || x.i, String(x.k || ''), 0]); });
      cohInfo = { cohorts: cohorts.cohorts.length, sellers: cohorts.sellers.length, latest: cohorts.latest };
    } catch (cErr) {
      console.error(cErr);
      cohInfo = { error: String(cErr.message || cErr) };
    }
    // Moved-from-Revenue ARR cohorts (Trajectory tab): same logic as card 11020 but for the accounts in sql/revenue_sellers.tsv, cohort = first HIT month. Own try/catch, database 6, full runs only.
    let rcInfo = null;
    try {
      if (fast) throw new Error('skipped (fast run)');
      const rRows = await runQuery(headers, sqlRaw('revcohort.sql').split('__IDS__').join(idLit(idsIn('revenue_sellers.tsv'))), Number(process.env.METABASE_MGMT_DB_ID || 6));
      const MSr = Array.from({ length: 13 }, (_, i) => i);
      const gmap = {};
      revText().split('\n').forEach((l) => { const c = l.replace(/\r$/, '').split('\t'); if (/^[0-9a-f]{24}$/.test((c[0] || '').trim())) gmap[c[0].trim()] = { gl: c[2] || '', gm: c[3] || '' }; });
      const rcs = { generated_at: new Date().toISOString(), latest: rRows.length ? rRows[0].latest : null,
        cohorts: rRows.map((r) => ({ k: r.hit_year_month, n: r.seller_count, m: MSr.map((i) => r['m' + i]) })),
        sellers: rRows.flatMap((r) => JSON.parse(r.sellers).map((x) => ({ i: x.i, n: x.n, k: r.hit_year_month, a: MSr.map((i) => x['a' + i]), o: x.o, g: x.g, c: x.c, gl: (gmap[x.i] || {}).gl || '', gm: (gmap[x.i] || {}).gm || '' }))) };
      fixGm(rcs.sellers, 'gl');
      await put('ts-tracker/revcohort.json', JSON.stringify(rcs), {
        access: 'public',
        contentType: 'application/json',
        addRandomSuffix: false,
        allowOverwrite: true,
        cacheControlMaxAge: 60,
      });
      pfIds = pfIds.concat(rcs.sellers.map((x) => x.i));
      rcs.sellers.forEach((x) => { if (!acMeta.has(x.i)) acMeta.set(x.i, [x.n || x.i, String(x.k || ''), x.gm === 'Anshika Satpathy' ? 2 : 1]); }); // 2 = hypercare
      rcInfo = { cohorts: rcs.cohorts.length, sellers: rcs.sellers.length, latest: rcs.latest };
    } catch (rcErr) {
      console.error(rcErr);
      rcInfo = { error: String(rcErr.message || rcErr) };
    }
    // ARR cohort page (arr-cohort/, its own Vercel project): monthly Total / Meta / Google ARR per seller for the last 12 months. Own try/catch, full runs only, database 23.
    let acInfo = null;
    try {
      if (fast) throw new Error('skipped (fast run)');
      if (!cohInfo || cohInfo.error || !rcInfo || rcInfo.error) throw new Error('skipped (a cohort list did not load)');
      if (!AC_HC || !AC_HC.size) throw new Error('skipped (hypercare list did not load)');
      acMeta.forEach((m, id) => { if (m[2] === 0 && m[1] < '202612' && AC_HC.has(id)) m[2] = 2; }); // HITS-team hypercare; December hits stay New hits
      const aRows = await runQuery(headers, sqlRaw('arr_cohort.sql').split('FROM UNNEST([__IDS__])').join('FROM UNNEST([' + idLit([...acMeta.keys()]) + '])'), 23);
      if (!aRows.length) throw new Error('no rows');
      await put('arr-cohort/data/arr_cohort.json', JSON.stringify({ generated_at: new Date().toISOString(), upto: String(aRows[0].upto), sellers: Object.fromEntries(aRows.map((x) => [x.seller_id, [Number(x.h2) || 0, x.mm || '', ...(acMeta.get(x.seller_id) || [x.seller_id, '', 0])]])) }));
      acInfo = { sellers: aRows.length, upto: String(aRows[0].upto) };
    } catch (acErr) {
      console.error(acErr);
      acInfo = { error: String(acErr.message || acErr).slice(0, 300) };
    }
    // Profitability by hit month (My view tab): weekly profit code per seller with the rules of Metabase card 12081, on the FB PnL SQL of card 11794. Own try/catch, full runs only.
    let pfInfo = null, pfRows = null;
    try {
      if (fast) throw new Error('skipped (fast run)');
      if (!cohInfo || cohInfo.error || !rcInfo || rcInfo.error) throw new Error('skipped (a cohort list did not load)');
      const cr = await fetch(METABASE_URL + '/api/card/11794', { headers });
      if (!cr.ok) throw new Error('card 11794 failed (' + cr.status + ')');
      const dq = (await cr.json()).dataset_query || {};
      const nat = dq.native || (dq.stages && dq.stages[0] && dq.stages[0].native);
      const cardSql = typeof nat === 'string' ? nat : nat && nat.query;
      if (!cardSql) throw new Error('card 11794 has no SQL');
      const clean = cardSql.replace(/\[\[[\s\S]*?\]\]/g, '').replace(/;\s*$/, '');
      const q = sqlRaw('profit_cohort.sql').split('__CARD__').join(clean).split('__IDS__').join(idLit([...new Set(pfIds)]));
      const pRows = await runQuery(headers, q, Number(process.env.METABASE_MGMT_DB_ID || 6));
      if (!pRows.length) throw new Error('no rows');
      await put('ts-tracker/profit_cohort.json', JSON.stringify({ generated_at: new Date().toISOString(), sellers: Object.fromEntries(pRows.map((x) => [x.seller_id, x.wk])) }));
      pfRows = pRows;
      pfInfo = { sellers: pRows.length };
    } catch (pfErr) {
      console.error(pfErr);
      pfInfo = { error: String(pfErr.message || pfErr) };
    }
    // NPS tracker (Seller Pulse, Metabase question 18504): own try/catch, runs on the database that holds poc_nps.
    let npsInfo = null;
    try {
      if (fast) throw new Error('skipped (fast run)');
      const nDb = Number(process.env.METABASE_NPS_DB_ID || 3);
      const [eRows, sRows] = await Promise.all([
        runQuery(headers, sql('nps_entities.sql'), nDb),
        runQuery(headers, sql('nps_sellers.sql'), nDb),
      ]);
      const nDays = [...new Set(eRows.flatMap((r) => JSON.parse(r.days).map((x) => x.d)))].sort();
      const nps = {
        asof: eRows.length ? eRows[0].asof : null,
        days: nDays,
        entities: eRows.map((r) => {
          const byDay = Object.fromEntries(JSON.parse(r.days).map((x) => [x.d, [x.p, x.w, x.x, x.n]]));
          return { level: r.level, name: r.name, gm: r.gm, d: nDays.map((d) => byDay[d] || [0, 0, 0, 0]), lm: [r.lmp, r.lmd, r.lmn] };
        }),
        sellers: sRows.map((r) => ({ gl: r.gl, list: JSON.parse(r.sellers) })),
      };
      await put('ts-tracker/nps.json', JSON.stringify(nps), {
        access: 'public',
        contentType: 'application/json',
        addRandomSuffix: false,
        allowOverwrite: true,
        cacheControlMaxAge: 60,
      });
      npsInfo = { entities: nps.entities.length, gls_with_sellers: nps.sellers.length, asof: nps.asof };
    } catch (nErr) {
      console.error(nErr);
      npsInfo = { error: String(nErr.message || nErr) };
    }
    // S/GMV trend tab: daily Meta S/GMV for the last 30 complete days. 1k-10k and Revenue returned from sql/sgmv_daily.sql; Enterprise from card 20776's own results. Own try/catch, full runs only.
    let sgInfo = null;
    try {
      if (fast) throw new Error('skipped (fast run)');
      if (!AC_HC || !AC_HC.size) throw new Error('skipped (hypercare list did not load)');
      const gq = sqlRaw('sgmv_groups.sql').split('FROM UNNEST([__REV__])').join('FROM UNNEST([' + idLit([...CARD_IDS]) + '])').split('FROM UNNEST([__EXTRA__])').join('FROM UNNEST([' + idLit(idsIn('hits_extra.tsv')) + '])').split('FROM UNNEST([__HC__])').join('FROM UNNEST([' + idLit([...AC_HC]) + '])');
      const grp = await runQuery(headers, gq, 23);
      const pairs = grp.filter((x) => x.b !== 'ent' && /^[0-9a-f]{24}$/.test(x.seller_id));
      if (!pairs.length) throw new Error('no sellers');
      const q = sqlRaw('sgmv_daily.sql').split('FROM UNNEST([__PAIRS__])').join('FROM UNNEST([' + pairs.map((x) => "STRUCT('" + x.seller_id + "' AS seller_id, '" + x.b + "' AS b)").join(',') + '])');
      const own = await runQuery(headers, q, 23);
      // Logo BH / BE BH by week, with card 12081's rules: running = Meta spend above 3,000 in the week; BH = net profit above 5% / running; BE BH = net profit 0% or more / running.
      const c2 = await fetch(METABASE_URL + '/api/card/11794', { headers });
      if (!c2.ok) throw new Error('card 11794 failed (' + c2.status + ')');
      const dq = (await c2.json()).dataset_query || {};
      const nat = dq.native || (dq.stages && dq.stages[0] && dq.stages[0].native);
      const cardSql = typeof nat === 'string' ? nat : nat && nat.query;
      if (!cardSql) throw new Error('card 11794 has no SQL');
      const pq = sqlRaw('profit_cohort.sql').split('__CARD__').join(cardSql.replace(/\[\[[\s\S]*?\]\]/g, '').replace(/;\s*$/, '')).split('__IDS__').join(idLit([...new Set(grp.map((x) => x.seller_id))]));
      const wkRows = await runQuery(headers, pq, Number(process.env.METABASE_MGMT_DB_ID || 6));
      const wk = new Map(wkRows.map((x) => [x.seller_id, x.wk]));
      const ist = new Date(Date.now() + 19800000), th = new Date(Date.UTC(ist.getUTCFullYear(), ist.getUTCMonth(), ist.getUTCDate() - ((ist.getUTCDay() + 6) % 7) + 3));
      const thisWeek = th.getUTCFullYear() * 100 + 1 + Math.floor((th - Date.UTC(th.getUTCFullYear(), 0, 1)) / 604800000);
      const tally = {};
      grp.forEach((x) => String(wk.get(x.seller_id) || '').split(',').forEach((p) => {
        const [y, c] = p.split(':');
        if (!c || Number(y) >= thisWeek) return;
        const t = tally[y + '|' + x.b] || (tally[y + '|' + x.b] = [Number(y), x.b, 0, 0, 0]);
        t[2]++; if (c === '2') t[3]++; if (c === '1') t[4]++;
      }));
      const weeks = [...new Set(Object.values(tally).map((t) => t[0]))].sort().slice(-8);
      // bh row = [ISO year-week, group, running, net profit above 5%, 0 to 5%]
      const bh = Object.values(tally).filter((t) => weeks.includes(t[0]));
      const cr = await fetch(METABASE_URL + '/api/card/20776/query', { method: 'POST', headers: Object.assign({ 'Content-Type': 'application/json' }, headers), body: '{}' });
      const card = await cr.json();
      const cols = ((card.data || {}).cols || []).map((c) => c.name);
      const at = (n) => cols.indexOf(n);
      if (!own.length || at('s_date') < 0 || at('spend') < 0 || at('meta_gmv') < 0) throw new Error('no rows (card 20776 HTTP ' + cr.status + ')');
      // row = [date, bucket, sellers, spend, gmv, orders, impressions, clicks, ad spend behind CPM / CPC]
      const rows = own.map((x) => [String(x.d), x.b, Number(x.sellers), Number(x.spend), Number(x.gmv), Number(x.orders), Number(x.impressions), Number(x.clicks), Number(x.ad_spend)])
        .concat(card.data.rows.map((x) => [String(x[at('s_date')]).slice(0, 10), 'ent', Number(x[at('sellers')]), Number(x[at('spend')]), Number(x[at('meta_gmv')]), Number(x[at('meta_orders')]), Number(x[at('impressions')]), Number(x[at('clicks')]), Math.round(Number(x[at('cpm')]) * Number(x[at('impressions')]) / 1000)]));
      await put('ts-tracker/sgmv.json', JSON.stringify({ generated_at: new Date().toISOString(), rows, bh }));
      sgInfo = { rows: rows.length, bh_weeks: weeks.length };
    } catch (sgErr) {
      console.error(sgErr);
      sgInfo = { error: String(sgErr.message || sgErr).slice(0, 300) };
    }
    // ARR cohort page, 18 vs 30 December and the Diwali comparison: totals only (lib/arr_compare.js). Runs last, own try/catch, full runs only, database 23.
    let cmpInfo = null;
    try {
      if (fast) throw new Error('skipped (fast run)');
      if (!acInfo || acInfo.error || !pfRows) throw new Error('skipped (ARR cohort or profitability did not load)');
      const structs = [...acMeta].map(([id, m]) => "STRUCT('" + id + "' AS sid, '" + bucketOf(m) + "' AS g, '" + m[1].replace(/[^0-9]/g, '') + "' AS k)").join(',');
      const [decRows, ordRows, dwRows] = await Promise.all([
        runQuery(headers, sqlRaw('arr_dec.sql').replace('FROM UNNEST([__IDS__])', () => 'FROM UNNEST([' + idLit([...acMeta.keys()]) + '])'), 23),
        runQuery(headers, sqlRaw('arr_orders_wk.sql').replace('FROM UNNEST([__IDS__])', () => 'FROM UNNEST([' + idLit([...acMeta.keys()]) + '])'), 23),
        runQuery(headers, sqlRaw('arr_diwali.sql').replace('FROM UNNEST([__ROWS__])', () => 'FROM UNNEST([' + structs + '])'), 23),
      ]);
      const cmp = buildCompare({ meta: acMeta, gm: AC_GM, dec: decRows, orders: ordRows, codes: Object.fromEntries(pfRows.map((x) => [x.seller_id, x.wk])), diwali: dwRows });
      await put('arr-cohort/data/arr_compare.json', JSON.stringify(cmp));
      cmpInfo = { rows: cmp.dec.rows.length, day: cmp.dec.day };
    } catch (cmpErr) {
      console.error(cmpErr);
      cmpInfo = { error: String(cmpErr.message || cmpErr).slice(0, 300) };
    }
    emitLine({ summary: { ok: true, sgmv: sgInfo, generated_at: data.generated_at, sellers: sellers.length, priority: priority.length, arr: arrInfo, mgmt: mgmtInfo, cohorts: cohInfo, revcohort: rcInfo, arr_cohort: acInfo, arr_compare: cmpInfo, profit_cohort: pfInfo, peak: pkInfo, scaling: scInfo, flagging: flInfo, standup: suInfo, standup_r: surInfo, lastspend: lsInfo, scaleup: upInfo, nov: novInfo, retention: retInfo, standupg: sugInfo, macro: macroInfo, cohort_arr: carrInfo, diwali: dpInfo, diwali2: dpInfo2, nps: npsInfo, url: blob.url } });
    return res.end();
  } catch (err) {
    console.error(err);
    emitLine({ error: String(err.message || err) });
    return res.end();
  }
}
