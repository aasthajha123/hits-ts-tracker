// Runs the Metabase queries, bundles the results and stores them in Vercel Blob.
// Called by Vercel Cron (or by GitHub Actions / a manual curl) with the CRON_SECRET.
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { put } from '@vercel/blob';

const METABASE_URL = (process.env.METABASE_URL || '').replace(/\/$/, '');
const METABASE_API_KEY = process.env.METABASE_API_KEY;
const METABASE_DB_ID = Number(process.env.METABASE_DB_ID || 23);

const sql = (name) => readFileSync(join(process.cwd(), 'sql', name), 'utf8');

async function runQuery(query) {
  const res = await fetch(`${METABASE_URL}/api/dataset`, {
    method: 'POST',
    headers: { 'x-api-key': METABASE_API_KEY, 'content-type': 'application/json' },
    body: JSON.stringify({ database: METABASE_DB_ID, type: 'native', native: { query } }),
  });
  const body = await res.json().catch(() => ({}));
  if (!res.ok || body.error || body.status === 'failed' || !body.data) {
    throw new Error(`Metabase query failed (${res.status}): ${body.error || body.message || 'no data'}`);
  }
  const cols = body.data.cols.map((c) => c.name);
  return body.data.rows.map((row) => Object.fromEntries(cols.map((c, i) => [c, row[i]])));
}

export default async function handler(req, res) {
  const secret = process.env.CRON_SECRET;
  if (!secret || req.headers.authorization !== `Bearer ${secret}`) {
    return res.status(401).json({ error: 'Unauthorized' });
  }
  if (!METABASE_URL || !METABASE_API_KEY) {
    return res.status(500).json({ error: 'METABASE_URL and METABASE_API_KEY must be set' });
  }
  try {
    const [meta, sellers, priority] = await Promise.all([
      runQuery(sql('meta.sql')),
      runQuery(sql('sellers.sql')),
      runQuery(sql('priority.sql')),
    ]);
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
    return res.status(200).json({ ok: true, generated_at: data.generated_at, sellers: sellers.length, priority: priority.length, url: blob.url });
  } catch (err) {
    console.error(err);
    return res.status(500).json({ error: String(err.message || err) });
  }
}
