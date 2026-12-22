"""The land at each beach, for the apps to tell when a rider has come
ashore (#141): publish writes it to runs/beach-land.json.

The beach shapes are rough and run out into the water, so they only say
where to look and what to call it. Where the land is comes from the
coastline (coastline.parquet, as nearest_land.py reads it): every coast
edge near the beach (within MARGIN_M of its shape's bounding box, plus
EXTRA_M so a point near the box's side still sees its nearest coast),
turned so the land is on its left.

    {"v": 1, "margin_m": 300,
     "beaches": [{"name": "Ka'a", "box": [south, west, north, east],
                  "edges": [lat1, lon1, lat2, lon2, lat1, lon1, ...]}]}

The apps (BeachLand in DwpFeed and the Android shared feed) look only at
beaches whose box holds the point: its nearest edge says how far it is from
the shore, and which side of that edge it's on says land or water.
"""

import json
import math

import nearest_land

VERSION = 1
MARGIN_M = 300   # around a beach's shape: the car park, the walk up the beach
EXTRA_M = 150    # edges this much further out too, for points near the box's side
M_PER_DEG = 111195.0


def area2(ring):
    """Twice the signed area of a ring of (lat, lon), as (x = lon, y = lat):
    positive when it runs counterclockwise."""
    return sum(a[1] * b[0] - b[1] * a[0] for a, b in zip(ring, ring[1:] + ring[:1]))


def land_edges(islands):
    """Every coast edge as (lat1, lon1, lat2, lon2) with land on the left:
    each island's outer ring counterclockwise, its holes clockwise."""
    out = []
    for rings in islands:
        for i, ring in enumerate(rings):
            ccw = area2(ring) > 0
            if ccw != (i == 0):
                ring = ring[::-1]
            out += [(a[0], a[1], b[0], b[1]) for a, b in zip(ring, ring[1:] + ring[:1])]
    return out


def grow(box, meters):
    s, w, n, e = box
    dlat = meters / M_PER_DEG
    dlon = meters / (M_PER_DEG * math.cos(math.radians((s + n) / 2)))
    return (s - dlat, w - dlon, n + dlat, e + dlon)


def touches(edge, box):
    s, w, n, e = box
    la1, lo1, la2, lo2 = edge
    return not (max(la1, la2) < s or min(la1, la2) > n or max(lo1, lo2) < w or min(lo1, lo2) > e)


def build(beaches, islands):
    """The JSON's dict from beaches [(name, wkb bytes)] and islands (as
    nearest_land.load_islands gives them)."""
    edges = land_edges(islands)
    out = []
    for name, wkb in beaches:
        pts = [(y, x) for _, shape in nearest_land.wkb_parts(wkb)
               for line in (shape if _ == "polygon" else [shape]) for x, y in line]
        if not pts:
            continue
        box = grow((min(p[0] for p in pts), min(p[1] for p in pts),
                    max(p[0] for p in pts), max(p[1] for p in pts)), MARGIN_M)
        near = grow(box, EXTRA_M)
        flat = [round(v, 6) for e in edges if touches(e, near) for v in e]
        out.append({"name": name, "box": [round(v, 6) for v in box], "edges": flat})
    return {"v": VERSION, "margin_m": MARGIN_M, "beaches": out}


def write(path, beaches, islands=None):
    with open(path, "w") as f:
        json.dump(build(beaches, islands or nearest_land.load_islands()), f,
                  ensure_ascii=False, separators=(",", ":"))


SHORE_M = 25  # within this of the coast it's neither: a fix on the sand, or GPS wobble


def classify(data, lat, lon):
    """("land", beach), ("water", beach), ("shore", beach) or ("away", None)
    for a point: what the apps do (BeachLand), here for tests and tools."""
    best = None  # (meters, -facing, side, name)
    k = math.cos(math.radians(lat))
    for b in data["beaches"]:
        s, w, n, e = b["box"]
        if not (s <= lat <= n and w <= lon <= e):
            continue
        es = b["edges"]
        found = False
        for i in range(0, len(es), 4):
            ax, ay = (es[i + 1] - lon) * k, es[i] - lat
            bx, by = (es[i + 3] - lon) * k, es[i + 2] - lat
            dx, dy = bx - ax, by - ay
            L = dx * dx + dy * dy
            t = 0.0 if L == 0 else max(0.0, min(1.0, -(ax * dx + ay * dy) / L))
            px, py = ax + t * dx, ay + t * dy
            d = math.hypot(px, py) * M_PER_DEG
            cross = dx * (-ay) - dy * (-ax)   # (b - a) x (p - a), p at the origin
            # Of edges equally near (a shared corner), the one facing the point most.
            facing = abs(cross) / math.sqrt(L) if L else 0.0
            key = (round(d, 3), -facing)
            if best is None or key < best[:2]:
                best = (key[0], key[1], cross > 0, b["name"])
            found = True
        if not found and best is None:
            best = (math.inf, 0, False, b["name"])
    if best is None:
        return ("away", None)
    d, _, left, name = best
    if d <= SHORE_M:
        return ("shore", name)
    return ("land" if left else "water", name)
