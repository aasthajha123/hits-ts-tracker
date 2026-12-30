// ARR cohort page: totals for the "18 vs 30 December" and "After Diwali" sections (arr-cohort/data/arr_compare.json).
// Only totals by bucket and GM are written, no seller-level rows.
export const HYPERCARE_GM = 'Anshika Satpathy';
// Same buckets as the page: meta = [name, hit month, 0 HITS / 1 Moved from Revenue / 2 hypercare].
export const bucketOf = (m) => (m[2] === 2 ? 'hc' : m[2] === 1 ? 'rev' : (m[1] >= '202612' ? 'new' : 'hits'));
const avg = (a, from, to) => { let t = 0; for (let i = from; i < to; i++) t += a[i] || 0; return t / (to - from); };

// meta: Map id -> [name, hit month, flag]; gm: Map id -> GM name; dec: [{seller_id, a: 'v,v,...'}] from 1 Dec; orders: [{seller_id, wk: 'yyyyww:orders,...'}];
// codes: {id: 'yyyyww:code,...'} (2 = BH, 1 = BE, 0 = loss, the rules of Metabase cards 12081 and 19838); diwali: rows of sql/arr_diwali.sql.
export function buildCompare({ meta, gm, dec, orders, codes, diwali }) {
  if (!dec.length || !orders.length || !diwali.length) throw new Error('no rows');
  const days = Math.min(30, dec[0].a.split(',').length);
  if (days < 19) throw new Error('December has no days after the 18th yet');
  // Profitability is weekly in the cards. 18 Dec is in week 202651; the other side is the latest completed week up to the one holding 30 Dec (202653).
  let w2 = '';
  Object.values(codes).forEach((s) => String(s || '').split(',').forEach((p) => { const w = p.slice(0, 6); if (w > w2 && w <= '202653') w2 = w; }));
  if (w2 <= '202651') throw new Error('no completed week after 202651');
  // Monday to Sunday weeks, the same two as the profitability: 202651 starts on 14 Dec, day 13 counting from 1 Dec as 0.
  const s1 = 13, s2 = 13 + 7 * (Number(w2) - 202651);
  if (dec[0].a.split(',').length < s2 + 7) throw new Error('ARR does not cover all of week ' + w2);
  const ord = new Map(orders.map((r) => [r.seller_id, Object.fromEntries(String(r.wk || '').split(',').map((p) => p.split(':')))]));
  const rows = new Map();
  dec.forEach((r) => {
    const m = meta.get(r.seller_id); if (!m) return;
    const g = bucketOf(m), who = g === 'hc' ? HYPERCARE_GM : (gm.get(r.seller_id) || 'Unassigned'), k = g + '|' + who;
    if (!rows.has(k)) rows.set(k, { g, gm: who, n: 0, m: [0, 0], w: [0, 0], o: [0, 0], p: [[0, 0, 0], [0, 0, 0]] });
    const o = rows.get(k), a = r.a.split(',').map(Number);
    o.n += 1;
    o.m[0] += avg(a, 0, 18); o.m[1] += avg(a, 0, days);
    o.w[0] += avg(a, s1, s1 + 7); o.w[1] += avg(a, s2, s2 + 7);
    ['202651', w2].forEach((w, i) => { o.o[i] += Number((ord.get(r.seller_id) || {})[w]) || 0; });
    String(codes[r.seller_id] || '').split(',').forEach((p) => { const c = p.split(':'), i = c[0] === '202651' ? 0 : c[0] === w2 ? 1 : -1; if (i >= 0) o.p[i][2 - Number(c[1])] += 1; }); // [BH, BE, loss]
  });
  const round = (v) => v.map(Math.round);
  return {
    generated_at: new Date().toISOString(),
    dec: { day: days, weeks: ['202651', w2], rows: [...rows.values()].map((o) => ({ ...o, m: round(o.m), w: round(o.w) })) },
    diwali: diwali.map((r) => ({ g: r.g, y: String(r.y), n: Number(r.sellers), a: r.a.split(',').map((p) => p.split(':').map(Number)) })),
  };
}
