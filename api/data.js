// Serves the latest data bundle stored by /api/refresh.
// Flagging is open to everyone, like the other sets; its blob name is still derived from CRON_SECRET.
import { head } from '@vercel/blob';
import { createHash, timingSafeEqual } from 'node:crypto';

const digest = (s) => createHash('sha256').update(String(s)).digest();

async function sendBlob(res, path, cache) {
  const info = await head(path);
  const upstream = await fetch(info.url, { cache: 'no-store' });
  if (!upstream.ok) throw new Error(`Blob fetch failed (${upstream.status})`);
  const text = await upstream.text();
  res.setHeader('content-type', 'application/json');
  res.setHeader('cache-control', cache);
  return res.status(200).send(text);
}

export default async function handler(req, res) {
  try {
    const set = req.query && req.query.set;
    if (set === 'flagging' || set === 'flagging_r') {
      if (!process.env.CRON_SECRET) return res.status(503).json({ error: 'Flagging is not set up yet.' });
      res.setHeader('access-control-allow-origin', '*');
      const name = createHash('sha256').update(process.env.CRON_SECRET + ':' + set).digest('hex').slice(0, 24);
      return await sendBlob(res, `ts-tracker/flagging-${name}.json`, 'public, s-maxage=60, stale-while-revalidate=300');
    }
    res.setHeader('access-control-allow-origin', '*'); // public sets only, so the page can also be embedded elsewhere
    return await sendBlob(res, ({ arr: 'ts-tracker/arr.json', arrdaily: 'ts-tracker/arrdaily.json', mgmt: 'ts-tracker/mgmt.json', nps: 'ts-tracker/nps.json', cohorts: 'ts-tracker/cohorts.json', scaling: 'ts-tracker/scaling.json', standup: 'ts-tracker/standup.json', standupg: 'ts-tracker/standupg.json', standupr: 'ts-tracker/standupr.json', scaleup: 'ts-tracker/scaleup.json', retention: 'ts-tracker/retention.json', diwali: 'ts-tracker/diwali.json', diwali2: 'ts-tracker/diwali2.json', data_r: 'ts-tracker/data_r.json', arrdaily_r: 'ts-tracker/arrdaily_r.json', mgmt_r: 'ts-tracker/mgmt_r.json', nps_r: 'ts-tracker/nps_r.json' })[set] || 'ts-tracker/data.json', 'public, s-maxage=60, stale-while-revalidate=300');
  } catch (err) {
    const notYet = /not.*found|does not exist/i.test(String(err.message || err));
    return res.status(notYet ? 404 : 500).json({ error: notYet ? 'No data yet. Run /api/refresh once.' : String(err.message || err) });
  }
}
