#!/usr/bin/env python3
"""A backend for a Taa'a Yuku addon: a CSV position log served as GeoJSON.

The app only reads data. Anything an addon cannot describe on its own (a
feed in some other format, a login, a database, a window of time) belongs in
a small server like this one, which does the work and hands the app plain
GeoJSON. The addon is only the address.

This one reads a log of positions, the kind another app or a GPS logger
writes, and answers

    GET /positions.geojson?at=2026-05-06T21:45:00Z

with each unit's latest fix at or before `at`, if it is no older than
MAX_AGE. The app fills `at` from the addon's {time} token: the scan on screen
in replay, now when live. So the markers move with the radar as you step
through a replay.

    python3 server.py positions.csv              # listens on 127.0.0.1:8765
    python3 server.py positions.csv --host 0.0.0.0   # reachable from a phone

Standard library only. Edit freely: it is an example, not part of the app.
"""

import argparse
import csv
import json
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

MAX_AGE = timedelta(minutes=15)


def parse_time(s):
    """ISO 8601 (a trailing Z is UTC) or Unix seconds, as a UTC datetime."""
    s = s.strip()
    if s.isdigit():
        return datetime.fromtimestamp(int(s), tz=timezone.utc)
    t = datetime.fromisoformat(s.replace("Z", "+00:00"))
    return t if t.tzinfo else t.replace(tzinfo=timezone.utc)


def load_log(path):
    """The CSV as (time, row) pairs, oldest first. Read on every request,
    so whatever is appending to the file is always current."""
    with open(path, newline="", encoding="utf-8") as f:
        rows = [(parse_time(r["time"]), r) for r in csv.DictReader(f)]
    rows.sort(key=lambda p: p[0])
    return rows


def positions_at(rows, at):
    """Each unit's latest fix at or before `at`, as a FeatureCollection."""
    latest = {}
    for t, r in rows:
        if t <= at and at - t <= MAX_AGE:
            latest[r["unit"]] = (t, r)
    features = []
    for unit, (t, r) in sorted(latest.items()):
        moving = float(r["speed_mph"]) >= 1
        features.append({
            "type": "Feature",
            "geometry": {
                "type": "Point",
                # GeoJSON is longitude first.
                "coordinates": [float(r["lon"]), float(r["lat"])],
            },
            "properties": {
                "unit": unit,
                # The addon's "rotate": "heading" turns the arrow by this.
                # A parked unit has no heading worth drawing.
                "heading": float(r["heading"]) if moving else None,
                "speed_mph": float(r["speed_mph"]),
                "fix": t.strftime("%Y-%m-%dT%H:%M:%SZ"),
                # Parked: a pin instead of the addon's default arrow.
                **({} if moving else {"marker-symbol": "pin"}),
            },
        })
    return {"type": "FeatureCollection", "features": features}


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("log", help="CSV with time,unit,lat,lon,heading,speed_mph")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8765)
    args = ap.parse_args()

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            url = urlparse(self.path)
            if url.path != "/positions.geojson":
                self.send_error(404)
                return
            q = parse_qs(url.query)
            try:
                at = parse_time(q["at"][0]) if "at" in q else datetime.now(timezone.utc)
            except ValueError:
                self.send_error(400, "at: ISO 8601 or Unix seconds")
                return
            body = json.dumps(positions_at(load_log(args.log), at)).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/geo+json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    print(f"serving {args.log} on http://{args.host}:{args.port}/positions.geojson")
    ThreadingHTTPServer((args.host, args.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
