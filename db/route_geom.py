"""Routes (#160): a corridor between a left and a right edge that riders
are guided to stay inside (#163), suggested from where good runs went
(#161) and from a route's track set (#162).

Left and right are as seen going the route's way, start to finish. Edges
and the centerline are lists of (lat, lon), start end first.

suggest() makes the centerline and edges from tracks: lists of (lat, lon)
in time order. The centerline starts as the straight line from the start
area to the finish and is pulled, bin by bin along it, to the tracks'
median; the edges are then the LOW and HIGH percentiles of how far left of
it the tracks were in each bin (each track counted once per bin, by its
mean there), never nearer it than MIN_HALF_M.

guide() is what the apps do with a fix (DwpFeed RouteGuide, the Android
feed's RouteGuide.kt), here for tests, tools and testcases/route-guide.json.
"""

import json
import math

M_PER_DEG = 111195.0
LOW, HIGH = 0.05, 0.95  # the spread of the good tracks the edges hold
MIN_HALF_M = 75.0       # an edge is never nearer the centerline than this
BIN_M = 500.0           # the shortest bin along the centerline
MAX_BINS = 40
MIN_TRACKS = 3          # a bin with fewer tracks takes its neighbours' widths


class Frame:
    """A flat projection near (lat0, lon0): x meters east, y meters north."""

    def __init__(self, lat0, lon0):
        self.lat0, self.lon0 = lat0, lon0
        self.k = math.cos(math.radians(lat0))

    def xy(self, lat, lon):
        return ((lon - self.lon0) * M_PER_DEG * self.k, (lat - self.lat0) * M_PER_DEG)

    def ll(self, x, y):
        return (self.lat0 + y / M_PER_DEG, self.lon0 + x / (M_PER_DEG * self.k))


def dist_m(a, b):
    k = math.cos(math.radians((a[0] + b[0]) / 2))
    return math.hypot((a[0] - b[0]) * M_PER_DEG, (a[1] - b[1]) * M_PER_DEG * k)


def percentile(xs, q):
    xs = sorted(xs)
    if not xs:
        return None
    i = q * (len(xs) - 1)
    lo = math.floor(i)
    hi = min(lo + 1, len(xs) - 1)
    return xs[lo] + (xs[hi] - xs[lo]) * (i - lo)


def cumulative(line):
    out = [0.0]
    for a, b in zip(line, line[1:]):
        out.append(out[-1] + math.hypot(b[0] - a[0], b[1] - a[1]))
    return out


def project(line, p, hint=None, window=6, cum=None):
    """(s, d, i) of point p on polyline line (all (x, y)): s meters along
    it, d meters to its left (negative: right), i the segment. Past either
    end, s runs on along the end segment's direction. With hint, only
    segments within window of it are tried."""
    lo, hi = 0, len(line) - 1
    if hint is not None:
        lo, hi = max(0, hint - window), min(len(line) - 1, hint + window + 1)
    best = None
    cum = cum or cumulative(line)
    for i in range(lo, hi):
        a, b = line[i], line[i + 1]
        dx, dy = b[0] - a[0], b[1] - a[1]
        L = math.hypot(dx, dy)
        if L == 0:
            continue
        t = ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / (L * L)
        tc = t
        if i > 0:
            tc = max(tc, 0.0)
        if i < len(line) - 2:
            tc = min(tc, 1.0)
        qx, qy = a[0] + tc * dx, a[1] + tc * dy
        gap = math.hypot(p[0] - qx, p[1] - qy)
        side = (dx * (p[1] - a[1]) - dy * (p[0] - a[0])) / L
        if best is None or gap < best[0]:
            best = (gap, cum[i] + tc * L, side, i)
    _, s, d, i = best
    return s, d, i


def smooth(vals, n=1):
    out = list(vals)
    for _ in range(n):
        out = [out[0]] + [(out[i - 1] + 2 * out[i] + out[i + 1]) / 4 for i in range(1, len(out) - 1)] + [out[-1]]
    return out


def resample(line, step):
    """Points every step meters along polyline line (x, y), ends kept."""
    out = [line[0]]
    carry = 0.0
    for a, b in zip(line, line[1:]):
        L = math.hypot(b[0] - a[0], b[1] - a[1])
        pos = step - carry
        while pos < L:
            t = pos / L
            out.append((a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])))
            pos += step
        carry = (carry + L) % step
    if out[-1] != line[-1]:
        out.append(line[-1])
    return out


def offsets(axis, tracks, nbins, length):
    """Per bin, each track's mean left offset there: [[d, ...], ...]."""
    per = [[] for _ in range(nbins)]
    cum = cumulative(axis)
    for tr in tracks:
        sums = {}
        hint = None
        for p in tr:
            s, d, hint = project(axis, p, hint, cum=cum)
            if s < 0 or s > length:
                continue
            b = min(nbins - 1, int(s / length * nbins))
            acc = sums.setdefault(b, [0.0, 0])
            acc[0] += d
            acc[1] += 1
        for b, (tot, n) in sums.items():
            per[b].append(tot / n)
    return per


def fill(vals):
    """None entries take the nearest known value; all None stays all None."""
    known = [i for i, v in enumerate(vals) if v is not None]
    if not known:
        return vals
    return [vals[min(known, key=lambda k: abs(k - i))] if v is None else v for i, v in enumerate(vals)]


def suggest(tracks, start, finish, iterations=3):
    """{'center', 'left', 'right'} (lists of (lat, lon)) from tracks (lists
    of (lat, lon)) going from start to finish ((lat, lon) each)."""
    tracks = [t for t in tracks if len(t) >= 2]
    if not tracks:
        raise ValueError("no tracks to suggest a route from")
    f = Frame((start[0] + finish[0]) / 2, (start[1] + finish[1]) / 2)
    txy = [[f.xy(*p) for p in t] for t in tracks]
    a, b = f.xy(*start), f.xy(*finish)
    length = math.hypot(b[0] - a[0], b[1] - a[1])
    if length < 2 * BIN_M:
        raise ValueError("the start and finish are too close for a route")
    nbins = max(4, min(MAX_BINS, int(length / BIN_M)))
    axis = [(a[0] + (b[0] - a[0]) * (i + 0.5) / nbins, a[1] + (b[1] - a[1]) * (i + 0.5) / nbins) for i in range(nbins)]
    axis = [a] + axis + [b]

    def normals(line):
        out = []
        for i in range(len(line)):
            p, q = line[max(0, i - 1)], line[min(len(line) - 1, i + 1)]
            dx, dy = q[0] - p[0], q[1] - p[1]
            L = math.hypot(dx, dy) or 1.0
            out.append((-dy / L, dx / L))  # to the left
        return out

    def lengths(line):
        return sum(math.hypot(q[0] - p[0], q[1] - p[1]) for p, q in zip(line, line[1:]))

    for _ in range(iterations):
        L = lengths(axis)
        per = offsets(axis, txy, nbins, L)
        med = fill([percentile(v, 0.5) if len(v) >= MIN_TRACKS else None for v in per])
        if med[0] is None:
            break
        med = smooth(med, 4)
        ns = normals(axis)
        inner = [(axis[i + 1][0] + ns[i + 1][0] * med[i], axis[i + 1][1] + ns[i + 1][1] * med[i]) for i in range(nbins)]
        axis = [a] + inner + [b]
    L = lengths(axis)
    per = offsets(axis, txy, nbins, L)
    lo = fill([percentile(v, LOW) if len(v) >= MIN_TRACKS else None for v in per])
    hi = fill([percentile(v, HIGH) if len(v) >= MIN_TRACKS else None for v in per])
    if lo[0] is None:
        lo, hi = [-MIN_HALF_M] * nbins, [MIN_HALF_M] * nbins
    hi = smooth([max(MIN_HALF_M, v) for v in hi], 4)
    lo = smooth([min(-MIN_HALF_M, v) for v in lo], 4)
    ns = normals(axis)
    # The ends take the nearest bin's widths.
    his, los = [hi[0]] + hi + [hi[-1]], [lo[0]] + lo + [lo[-1]]
    left = [(p[0] + n[0] * w, p[1] + n[1] * w) for p, n, w in zip(axis, ns, his)]
    right = [(p[0] + n[0] * w, p[1] + n[1] * w) for p, n, w in zip(axis, ns, los)]

    def out(line):
        return [tuple(round(v, 6) for v in f.ll(*p)) for p in line]

    return {"center": out(axis), "left": out(left), "right": out(right)}


# What guide() says, as the apps show it (#163).
ON, NEAR, OFF = "on", "near", "off"


def guide(route, lat, lon, warn_m=None):
    """What to tell a rider at (lat, lon) on route (a routes.json entry:
    center, left, right as [[lat, lon], ...], warn_m):

        {"state": "on" | "near" | "off",
         "side": "left" | "right",     the edge nearest (or crossed)
         "edge_m": meters to that edge (outside: how far past it),
         "pos": -1..1 across the corridor, left edge -1, right edge 1
                (beyond them when off),
         "along": 0..1 along the centerline,
         "back": bearing (degrees true) toward the corridor's middle}

    Across is measured along the centerline's normal at the fix's place on
    it, where the edges are found by projecting the fix onto each."""
    warn = route.get("warn_m") or 100.0 if warn_m is None else warn_m
    f = Frame(lat, lon)
    center = [f.xy(*p) for p in route["center"]]
    left = [f.xy(*p) for p in route["left"]]
    right = [f.xy(*p) for p in route["right"]]
    me = (0.0, 0.0)
    s, d, i = project(center, me)
    total = sum(math.hypot(q[0] - p[0], q[1] - p[1]) for p, q in zip(center, center[1:]))
    _, dl, _ = project(left, me)    # > 0: left of the left edge, outside
    _, dr, _ = project(right, me)   # < 0: right of the right edge, outside
    # The corridor's width here: from the fix's offset to each edge.
    wl, wr = d - dl, d - dr          # the edges' offsets from the centerline, left positive
    mid = (wl + wr) / 2
    half = max(1.0, (wl - wr) / 2)
    pos = -(d - mid) / half          # left edge -1, right edge +1
    if dl > 0:
        state, side, edge = OFF, "left", dl
    elif dr < 0:
        state, side, edge = OFF, "right", -dr
    else:
        side, edge = ("left", -dl) if -dl <= dr else ("right", dr)
        state = NEAR if edge <= warn else ON
    # The way back: toward the middle, a little ahead along the centerline.
    seg = center[min(i, len(center) - 2)], center[min(i + 1, len(center) - 1)]
    tx, ty = seg[1][0] - seg[0][0], seg[1][1] - seg[0][1]
    tl = math.hypot(tx, ty) or 1.0
    tx, ty = tx / tl, ty / tl
    nx, ny = -ty, tx
    ahead = max(50.0, abs(d - mid))
    gx, gy = tx * ahead + nx * (mid - d), ty * ahead + ny * (mid - d)
    back = math.degrees(math.atan2(gx, gy)) % 360
    return {"state": state, "side": side, "edge_m": round(edge, 1), "pos": round(pos, 3),
            "along": round(max(0.0, min(1.0, s / total)) if total else 0.0, 3), "back": round(back, 1)}


def picks_up(route, lat, lon, course=None, pickup_m=None):
    """Whether a run at (lat, lon), going course (degrees true, or None),
    takes route up: within pickup_m (default the route's, else 2 km) of its
    start area, and if moving, heading within 60 degrees of the finish."""
    st = route["start"]
    reach = (pickup_m if pickup_m is not None else route.get("pickup_m") or 2000.0) + st.get("r", 0)
    if dist_m((lat, lon), (st["lat"], st["lon"])) > reach:
        return False
    if course is None:
        return True
    fin = route["finish"]
    f = Frame(lat, lon)
    x, y = f.xy(fin["lat"], fin["lon"])
    to = math.degrees(math.atan2(x, y)) % 360
    return abs((course - to + 180) % 360 - 180) <= 60


def along(line, n):
    """n points spread evenly along line ((lat, lon)s), ends included."""
    f = Frame(*line[0])
    xy = [f.xy(*p) for p in line]
    cum = cumulative(xy)
    total = cum[-1] or 1.0
    out, j = [], 0
    for i in range(n):
        s = total * i / (n - 1)
        while j < len(xy) - 2 and cum[j + 1] < s:
            j += 1
        L = (cum[j + 1] - cum[j]) or 1.0
        t = max(0.0, min(1.0, (s - cum[j]) / L))
        out.append(f.ll(xy[j][0] + t * (xy[j + 1][0] - xy[j][0]), xy[j][1] + t * (xy[j + 1][1] - xy[j][1])))
    return out


def middle(left, right, n=60):
    """A centerline halfway between two edges, for drawn edges without one."""
    return [(round((a[0] + b[0]) / 2, 6), round((a[1] + b[1]) / 2, 6))
            for a, b in zip(along(left, n), along(right, n))]


VERSION = 1


def coords_of(v):
    """route_edges.coords as read: JSON, which a query gives as the list
    itself, or its text."""
    return json.loads(v) if isinstance(v, str) else v


def routes_json(routes, edges):
    """runs/routes.json's dict from the routes rows and route_edges rows
    (each with route, side, source, coords): drawn edges win over
    suggested; a route without both edges is left out."""
    by = {}
    for e in edges:
        by.setdefault(e["route"], {}).setdefault(e["source"], {})[e["side"]] = coords_of(e["coords"])
    out = []
    for r in sorted(routes, key=lambda r: r["route"]):
        srcs = by.get(r["route"], {})
        es = srcs.get("drawn") if {"left", "right"} <= set(srcs.get("drawn", {})) else srcs.get("suggested")
        if not es or not {"left", "right"} <= set(es):
            continue
        center = es.get("center") or middle(es["left"], es["right"])
        out.append({
            "route": r["route"], "name": r["name"] or r["route"],
            "start": {"lat": r["start_lat"], "lon": r["start_lon"], "r": r["start_r"]},
            "finish": {"lat": r["finish_lat"], "lon": r["finish_lon"], "r": r["finish_r"],
                       "name": r["finish_name"] or r["name"] or r["route"]},
            "warn_m": r["warn_m"] or 100.0, "pickup_m": r["pickup_m"] or 2000.0,
            "center": [list(p) for p in center], "left": [list(p) for p in es["left"]],
            "right": [list(p) for p in es["right"]]})
    return {"v": VERSION, "routes": out}
