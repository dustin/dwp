#!/usr/bin/env python3
"""Writes web/lib/data/islands.json: the Hawaiian island outlines from
db/coastline.parquet (which also has land elsewhere runs went, e.g. Hood
River, left out here), simplified (Douglas-Peucker, ~30 m) so they're small
enough to ship to the browser. The run page uses them to bow an
approximate route (a run with no GPS track) out to sea rather than over
land; see approximateRoute in web/src/components/data.js.

usage: db/islands/islands-geojson.py   (needs the duckdb CLI, as in db's dev shell)
"""
import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
from nearest_land import wkb_parts  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, '..', 'coastline.parquet')
OUT = os.path.join(HERE, '..', '..', 'web', 'lib', 'data', 'islands.json')
# The same file bundled in the apps for the run screen's Land field (#119);
# the Android apps read it from there too.
APPS = os.path.join(HERE, '..', '..', 'apps', 'apple', 'DwpFeed', 'Sources', 'DwpFeed', 'Resources', 'islands.json')
HAWAII = (-160.6, 18.7, -154.6, 22.4)  # W, S, E, N, as in db/update-coastline
TOLERANCE = 0.0003  # degrees, about 30 m
MIN_SQMI = 1  # skip islets and ponds


def simplify(points, tol):
    """Douglas-Peucker, iterative (coastlines run to tens of thousands of points)."""
    keep = [False] * len(points)
    keep[0] = keep[-1] = True
    stack = [(0, len(points) - 1)]
    while stack:
        a, b = stack.pop()
        (x1, y1), (x2, y2) = points[a], points[b]
        dx, dy = x2 - x1, y2 - y1
        norm = (dx * dx + dy * dy) ** 0.5
        best, idx = 0, None
        for i in range(a + 1, b):
            px, py = points[i]
            if norm:
                d = abs(dy * px - dx * py + x2 * y1 - y2 * x1) / norm
            else:
                d = ((px - x1) ** 2 + (py - y1) ** 2) ** 0.5
            if d > best:
                best, idx = d, i
        if idx is not None and best > tol:
            keep[idx] = True
            stack += [(a, idx), (idx, b)]
    return [p for p, k in zip(points, keep) if k]


def outer_ring(hexwkb):
    """The polygon's outer ring, (lon, lat) rounded to 5 places."""
    (kind, rings), = wkb_parts(bytes.fromhex(hexwkb))
    return [[round(x, 5), round(y, 5)] for x, y in rings[0]]


def hawaiian(ring):
    w, s, e, n = HAWAII
    return all(w <= x <= e and s <= y <= n for x, y in ring)


features = []
q = (f"select isle, hex(geom::blob) from read_parquet('{SRC}') "
     f"where water = 0 and sqmi >= {MIN_SQMI} order by isle")
out = subprocess.run(["duckdb", "-noheader", "-csv", "-c", q], check=True,
                     capture_output=True, text=True).stdout
for line in out.splitlines():
    isle, hexwkb = line.rsplit(',', 1)
    ring = outer_ring(hexwkb.strip('"'))
    if not hawaiian(ring):
        continue
    # A closed ring starts and ends on the same point, which leaves
    # Douglas-Peucker no baseline; simplify it as two halves.
    half = len(ring) // 2
    simple = simplify(ring[: half + 1], TOLERANCE)[:-1] + simplify(ring[half:], TOLERANCE)
    features.append({
        'type': 'Feature',
        'properties': {'isle': isle},
        'geometry': {'type': 'Polygon', 'coordinates': [simple]},
    })
    print(f'{isle}: {len(ring)} -> {len(simple)} points')

for dest in (OUT, APPS):
    with open(dest, 'w') as f:
        json.dump({'type': 'FeatureCollection', 'features': features}, f, separators=(',', ':'))
    print(f'wrote {dest} ({os.path.getsize(dest)} bytes)')
