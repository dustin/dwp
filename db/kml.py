"""Placemarks from KML as WKT, for update-beaches, apps/apple/beaches-json
and strava/triage.py.

Coordinates stay lon/lat as the KML has them; a Placemark's folder is the
name of the innermost Folder it's in.

A KML source is a local path or an http(s) URL, KML or KMZ. The beaches
come from every source listed in db/beach-sources.txt (#58), so different
people can keep different areas, e.g. a Google My Maps map shared by link:
https://www.google.com/maps/d/kml?mid=<map id>&forcekml=1 (its layers are
folders, so regions).
"""

import io
import os
import re
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

# A timing line's name (#138): "start: Maliko", "finish: Kahului Harbor, Ka'a",
# "start, finish: Kanaha". Any other placemark is a beach.
LINE = re.compile(r"\s*(start|finish)(?:\s*,\s*(start|finish))?\s*:\s*(.*\S)\s*", re.IGNORECASE)

SOURCES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "beach-sources.txt")


def local(tag):
    return tag.rsplit("}", 1)[-1]


def child(el, name):
    return next((c for c in el if local(c.tag) == name), None)


def coords(el):
    """'lon lat, lon lat, ...' from a <coordinates> under el."""
    c = next((c for c in el.iter() if local(c.tag) == "coordinates"), None)
    if c is None or not (c.text or "").strip():
        raise ValueError("no coordinates")
    pts = []
    for t in c.text.split():
        lon, lat = t.split(",")[:2]
        pts.append(f"{float(lon)!r} {float(lat)!r}")
    return ", ".join(pts)


def wkt(g):
    """WKT for a KML geometry element."""
    kind = local(g.tag)
    if kind == "Point":
        return f"POINT ({coords(g)})"
    if kind == "LineString":
        return f"LINESTRING ({coords(g)})"
    if kind == "Polygon":
        rings = [f"({coords(b)})" for t in ("outerBoundaryIs", "innerBoundaryIs")
                 for b in g if local(b.tag) == t]
        return f"POLYGON ({', '.join(rings)})"
    if kind == "MultiGeometry":
        parts = [wkt(c) for c in g if local(c.tag) in GEOMS]
        if not parts:
            raise ValueError("empty MultiGeometry")
        return f"GEOMETRYCOLLECTION ({', '.join(parts)})"
    raise ValueError(f"unsupported geometry {kind}")


GEOMS = {"Point", "LineString", "Polygon", "MultiGeometry"}


def read(src):
    """The KML text of a path or URL; a KMZ gives its first .kml."""
    if src.startswith(("http://", "https://")):
        req = urllib.request.Request(src, headers={"User-Agent": "dwp-beaches"})
        with urllib.request.urlopen(req, timeout=60) as r:
            data = r.read()
    else:
        with open(src, "rb") as f:
            data = f.read()
    if data[:2] == b"PK":
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            name = next((n for n in z.namelist() if n.lower().endswith(".kml")), None)
            if name is None:
                raise ValueError(f"{src}: a KMZ with no .kml in it")
            data = z.read(name)
    return data


def sources(path=SOURCES):
    """The sources listed in beach-sources.txt: one per line, lines starting
    with # are comments;
    relative paths are from the file's directory."""
    base = os.path.dirname(os.path.abspath(path))
    out = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#"):
                out.append(line if line.startswith(("http://", "https://")) else os.path.join(base, line))
    return out


def beaches(srcs=None):
    """[(name, folder, wkt)] of the beaches in every source (default:
    beach-sources.txt), leaving out the timing lines (lines()). A name in two
    sources is an error naming both."""
    return split(placemarks_all(srcs))[0]


def lines(srcs=None):
    """[(name, kinds, beach names, wkt)] of the timing lines (#138) in every
    source: placemarks named like LINE, which must be lines. kinds is a
    sorted tuple of 'start' and/or 'finish'."""
    return split(placemarks_all(srcs))[1]


def split(marks):
    """(beaches, lines) from placemarks_all(): as beaches() and lines() give them."""
    bs, ls = [], []
    for name, folder, w in marks:
        m = LINE.fullmatch(name)
        if not m:
            bs.append((name, folder, w))
            continue
        if not w.startswith("LINESTRING"):
            raise ValueError(f"{name}: a timing line must be a line")
        kinds = tuple(sorted({k.lower() for k in m.group(1, 2) if k}))
        names = [b.strip() for b in m.group(3).split(",") if b.strip()]
        ls.append((name, kinds, names, w))
    return bs, ls


def placemarks_all(srcs=None):
    """[(name, folder, wkt)] of every placemark in every source."""
    out, seen = [], {}
    for src in srcs or sources():
        try:
            marks = placemarks(src)
        except (OSError, ET.ParseError) as e:
            raise ValueError(f"{src}: {e}") from None
        for m in marks:
            if m[0] in seen:
                raise ValueError(f"{m[0]} is in both {seen[m[0]]} and {src}")
            seen[m[0]] = src
        out += marks
    return out


def placemarks(src):
    """[(name, folder, wkt)] for every Placemark in one KML source."""
    out = []

    def walk(el, folder):
        for c in el:
            t = local(c.tag)
            if t == "Folder":
                n = child(c, "name")
                walk(c, (n.text or "").strip() if n is not None else folder)
            elif t == "Placemark":
                n = child(c, "name")
                name = (n.text or "").strip() if n is not None else ""
                g = next((g for g in c if local(g.tag) in GEOMS), None)
                if not name or g is None:
                    raise ValueError(f"a Placemark with no {'name' if not name else 'geometry'}"
                                     f"{' (' + name + ')' if name else ''}")
                try:
                    out.append((name, folder, wkt(g)))
                except ValueError as e:
                    raise ValueError(f"{name}: {e}") from None
            else:
                walk(c, folder)

    walk(ET.fromstring(read(src)), None)
    dups = sorted({n for n, _, _ in out if sum(1 for m, _, _ in out if m == n) > 1})
    if dups:
        raise ValueError(f"names used more than once: {', '.join(dups)}")
    return out
