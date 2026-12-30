"""Saves the lines streamed back by /api/refresh as files in the repo.

Each line is {"path": ..., "json": ...} (a file to write), {"summary": ...} (the final report) or {"error": ...}.
Dashboard data goes to public/data/, small caches (Metabase session, manager names, Diwali history) to sql/cache/.
Exits with an error if the stream has an error line or never reached the summary line, so a broken refresh fails the workflow.
"""
import json
import os
import sys

ALLOWED = ("public/data/", "sql/cache/", "arr-cohort/data/")
written, summary, error, bad = [], None, None, 0
with open(sys.argv[1], encoding="utf-8") as f:
    for line in f:
        line = line.strip()
        if not line:
            continue
        try:
            o = json.loads(line)
        except ValueError:
            bad += 1
            continue
        if "path" in o:
            p = o["path"]
            if not p.startswith(ALLOWED) or ".." in p or not p.endswith(".json"):
                print("skipped unexpected path", p)
                continue
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w", encoding="utf-8") as out:
                json.dump(o["json"], out, ensure_ascii=False, separators=(",", ":"))
            written.append(p)
        elif "summary" in o:
            summary = o["summary"]
        elif "error" in o:
            error = o["error"]
print("files written:", len(written))
for p in written:
    print(" ", p, os.path.getsize(p))
if summary is not None:
    print(json.dumps(summary)[:2500])
if bad:
    print("unreadable lines:", bad)
if error:
    print("ERROR from refresh:", error)
    sys.exit(1)
if summary is None:
    print("ERROR: the refresh stream ended without a summary line")
    sys.exit(1)
