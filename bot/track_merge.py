"""One run from several recordings of it (dwp #149): a rider who records
on a watch and a phone at once sends both, and the import makes one run.

Positions come from the rider's preferred device (riders.track_source:
'watch' unless they've said 'phone'), and only from it where it has
them. Where it has none for longer than GAP_S -- out of signal, a crash,
a flat battery before the end -- the other device's points fill in, ends
included (auto-trim.sql takes the walk on the beach off afterwards).
Heart rate comes from a watch's nearest fix within HR_GAP_S on every
point that lacks one. Nothing else in the preferred file changes: its
metadata (what the run was, what its recorder saw) is kept as it is, and
a dwp:event kind="merged" says what was taken from where.

The same rule as db/drive-sync's MERGE_PHONE, for app uploads; drive-sync
pairs by file name, these by time.
"""

import bisect
import copy
import xml.etree.ElementTree as ET
from datetime import datetime, timezone

GPX = "http://www.topografix.com/GPX/1/1"
TPX = "http://www.garmin.com/xmlschemas/TrackPointExtension/v1"
DWP = "https://downwind.pro/xmlschemas/recorder/v1"
for _p, _u in (("", GPX), ("gpxtpx", TPX), ("dwp", DWP)):
    ET.register_namespace(_p, _u)

GAP_S = 15  # longer than this with no fix from the preferred device: fill it
HR_GAP_S = 10  # as db/drive-sync
KINDS = ("watch", "phone")


class Track:
    """A recording: its device kind, its parsed tree and its points as
    (t, element, hr), sorted by time."""

    def __init__(self, data, name=""):
        self.name = name
        self.tree = ET.ElementTree(ET.fromstring(data))
        root = self.tree.getroot()
        self.kind = device_kind(root.get("creator") or "")
        pts = []
        for el in root.iter(f"{{{GPX}}}trkpt"):
            t = el.find(f"{{{GPX}}}time")
            if t is None or not (t.text or "").strip() or el.get("lat") is None:
                continue
            pts.append((when(t.text), el, heart(el)))
        pts.sort(key=lambda p: p[0])
        self.points = pts

    @property
    def start(self):
        return self.points[0][0] if self.points else None

    @property
    def end(self):
        return self.points[-1][0] if self.points else None


def device_kind(creator):
    """'watch', 'phone' or None from the apps' creator, "Downwind Pro
    watch/1.4.2" (Apple Watch), "Downwind Pro wear/..." (Wear OS),
    "Downwind Pro phone/..." (either phone)."""
    c = creator.strip().lower()
    if not c.startswith("downwind pro "):
        return None
    app = c[len("downwind pro "):]
    if app.startswith(("watch", "wear")):
        return "watch"
    if app.startswith("phone"):
        return "phone"
    return None


def when(text):
    return datetime.fromisoformat(text.strip().replace("Z", "+00:00")).astimezone(timezone.utc).timestamp()


def iso(t):
    return datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def heart(el):
    for x in el.iter():
        if x.tag.rsplit("}", 1)[-1] == "hr" and (x.text or "").strip():
            try:
                return int(float(x.text))
            except ValueError:
                return None
    return None


def primary(tracks, prefer):
    """The track whose positions win: the longest of the preferred kind,
    else the longest of any."""
    prefer = prefer if prefer in KINDS else "watch"
    mine = [t for t in tracks if t.kind == prefer] or tracks
    return max(mine, key=lambda t: (len(t.points), t.end - t.start if t.points else 0))


def uncovered(times, gap=GAP_S):
    """A test of whether time t is outside every stretch of the sorted
    times with no hole over gap seconds (so before the first and after
    the last are outside)."""
    def out(t):
        if not times or t < times[0] or t > times[-1]:
            return True
        i = bisect.bisect_left(times, t)
        if i < len(times) and times[i] == t:
            return False
        return times[i] - times[i - 1] > gap
    return out


def spans(ts, gap=GAP_S):
    """Sorted times as [(first, last)] runs with no hole over gap."""
    out = []
    for t in ts:
        if out and t - out[-1][1] <= gap:
            out[-1][1] = t
        else:
            out.append([t, t])
    return [tuple(s) for s in out]


def merge(tracks, prefer="watch"):
    """(GPX bytes, note) of one run from tracks (Track, at least one with
    points), or (None, why) when there's nothing to merge."""
    tracks = [t for t in tracks if t.points]
    if not tracks:
        return None, "no points"
    main = primary(tracks, prefer)
    others = sorted((t for t in tracks if t is not main),
                    key=lambda t: (t.kind != ("phone" if main.kind == "watch" else "watch"), -len(t.points)))
    pts = [(t, el, hr, main) for t, el, hr in main.points]
    filled = {}
    for o in others:
        out = uncovered(sorted(p[0] for p in pts))
        add = [(t, el, hr, o) for t, el, hr in o.points if out(t)]
        if add:
            filled.setdefault(o, []).extend(t for t, *_ in add)
            pts.extend(add)
    pts.sort(key=lambda p: p[0])

    beats = sorted((t, hr) for tr in tracks if tr.kind == "watch" for t, _, hr in tr.points if hr is not None)
    if not beats:
        beats = sorted((t, hr) for tr in tracks for t, _, hr in tr.points if hr is not None)
    bt = [b[0] for b in beats]

    def hr_at(t):
        i = bisect.bisect_left(bt, t)
        near = [beats[j] for j in (i - 1, i) if 0 <= j < len(beats)]
        best = min(near, key=lambda b: abs(b[0] - t), default=None)
        return best[1] if best and abs(best[0] - t) <= HR_GAP_S else None

    tree = copy.deepcopy(main.tree)
    root = tree.getroot()
    trk = root.find(f"{{{GPX}}}trk")
    if trk is None:
        trk = ET.SubElement(root, f"{{{GPX}}}trk")
    for seg in trk.findall(f"{{{GPX}}}trkseg"):
        trk.remove(seg)
    seg = ET.SubElement(trk, f"{{{GPX}}}trkseg")
    hr_added = 0
    for t, el, hr, src in pts:
        e = copy.deepcopy(el)
        if hr is None:
            h = hr_at(t)
            if h is not None:
                set_hr(e, h)
                hr_added += 1
        seg.append(e)

    parts = [f"positions from the {main.kind or 'recording'}"]
    for o, ts in filled.items():
        ranges = ", ".join(f"{iso(a)[11:19]}-{iso(b)[11:19]}" for a, b in spans(sorted(ts)))
        parts.append(f"{len(ts)} points from the {o.kind or 'other recording'} ({ranges} UTC)")
    if hr_added:
        parts.append(f"heart rate added on {hr_added} points")
    pins = add_pins(root, trk, others)
    if pins:
        parts.append(f"{pins} pin{'s' if pins > 1 else ''} from the other recording")
    note = "; ".join(parts)
    mark(root, pts[0][0], note)
    body = ET.tostring(root, encoding="unicode")
    return ('<?xml version="1.0" encoding="UTF-8"?>\n' + body + "\n").encode(), note


def add_pins(root, trk, others):
    """Copies the other recordings' pins (<wpt> with <type>pin</type>, the
    watch's Action button) into root ahead of trk, leaving out any at a
    time root already has. Returns how many were added."""
    def t(w):
        return (w.findtext(f"{{{GPX}}}time") or "").strip()
    have = {t(w) for w in root.findall(f"{{{GPX}}}wpt")}
    added = 0
    for o in others:
        for w in o.tree.getroot().findall(f"{{{GPX}}}wpt"):
            if (w.findtext(f"{{{GPX}}}type") or "").strip() != "pin" or t(w) in have:
                continue
            have.add(t(w))
            root.insert(list(root).index(trk), copy.deepcopy(w))
            added += 1
    return added


def set_hr(el, hr):
    ext = el.find(f"{{{GPX}}}extensions")
    if ext is None:
        ext = ET.SubElement(el, f"{{{GPX}}}extensions")
    tpx = ext.find(f"{{{TPX}}}TrackPointExtension")
    if tpx is None:
        tpx = ET.SubElement(ext, f"{{{TPX}}}TrackPointExtension")
    h = tpx.find(f"{{{TPX}}}hr")
    if h is None:
        h = ET.SubElement(tpx, f"{{{TPX}}}hr")
    h.text = str(hr)


def mark(root, t, note):
    """A dwp:event kind="merged" in the metadata's dwp:recorder, which
    db/recorder.py reads into run_recorder (the bot's !diag shows it)."""
    meta = root.find(f"{{{GPX}}}metadata")
    if meta is None:
        meta = ET.Element(f"{{{GPX}}}metadata")
        root.insert(0, meta)
    ext = meta.find(f"{{{GPX}}}extensions")
    if ext is None:
        ext = ET.SubElement(meta, f"{{{GPX}}}extensions")
    rec = ext.find(f"{{{DWP}}}recorder")
    if rec is None:
        rec = ET.SubElement(ext, f"{{{DWP}}}recorder")
    ev = ET.SubElement(rec, f"{{{DWP}}}event", {"time": iso(t), "kind": "merged"})
    ev.text = note
