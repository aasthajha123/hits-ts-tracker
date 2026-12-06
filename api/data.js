// Serves the latest data bundle stored by /api/refresh.
import { head } from '@vercel/blob';

export default async function handler(req, res) {
  try {
    const info = await head(({ arr: 'ts-tracker/arr.json', arrdaily: 'ts-tracker/arrdaily.json', mgmt: 'ts-tracker/mgmt.json', nps: 'ts-tracker/nps.json', cohorts: 'ts-tracker/cohorts.json', scaling: 'ts-tracker/scaling.json' })[req.query && req.query.set] || 'ts-tracker/data.json');
    const upstream = await fetch(info.url, { cache: 'no-store' });
    if (!upstream.ok) throw new Error(`Blob fetch failed (${upstream.status})`);
    const text = await upstream.text();
    res.setHeader('content-type', 'application/json');
    res.setHeader('cache-control', 'public, s-maxage=60, stale-while-revalidate=300');
    return res.status(200).send(text);
  } catch (err) {
    const notYet = /not.*found|does not exist/i.test(String(err.message || err));
    return res.status(notYet ? 404 : 500).json({ error: notYet ? 'No data yet. Run /api/refresh once.' : String(err.message || err) });
  }
}
