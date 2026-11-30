# HITs TS Tracker (Vercel)

A static dashboard (`public/index.html`) plus two serverless functions:

- `api/refresh.js` runs the three queries in `sql/` against Metabase (database 23), bundles the rows and stores them in Vercel Blob.
- `api/data.js` serves the latest bundle to the page.

Vercel Cron calls `/api/refresh` every 4 hours: 07:00, 11:00, 15:00, 19:00, 23:00 and 03:00 IST
(`30 1,5,9,13,17,21 * * *` in UTC).

## Deploy

1. Put this folder in a GitHub repository and push it.
2. In Vercel, choose Add New, then Project, and import the repository. Leave the framework preset as "Other".
3. In the project, open Storage, create a Blob store and connect it to the project. This adds `BLOB_READ_WRITE_TOKEN`.
4. Open Settings, then Environment Variables, and add:
   - `METABASE_URL`: `https://metabase.kaip.in`
   - `METABASE_API_KEY`: a Metabase API key (Admin, Settings, Authentication, API keys) whose group can run native queries on database 23. Use a read-only group.
   - `METABASE_DB_ID`: `23`
   - `CRON_SECRET`: any long random string. Vercel sends it as `Authorization: Bearer <value>` on each cron call.
5. Redeploy so the variables apply.
6. Fill the first data: `curl -H "Authorization: Bearer <CRON_SECRET>" https://<your-app>.vercel.app/api/refresh`
   It can take about a minute. A reply of `{"ok":true,...}` means the data is stored. Then open the app URL.

## Plan limits

- Vercel Hobby only allows cron jobs that run once a day, so a 4-hourly schedule needs Pro.
- On Hobby, use the GitHub Actions workflow in `.github/workflows/refresh.yml` instead. Delete the `crons` block in `vercel.json`
  and add the repository secrets `APP_URL` (for example `https://your-app.vercel.app`) and `CRON_SECRET`.
- Metabase must be reachable from the internet. If it is behind a VPN or an IP allow-list, Vercel cannot reach it.

## Local preview

Serve `public/` with any static server and open `/?data=/sample-data.json`. The sample file is the 30 Nov 2026 snapshot.
