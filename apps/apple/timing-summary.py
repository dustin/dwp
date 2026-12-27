"""Per-screen timing table from the app's timing logs (Timing in DwpFeed):
  python3 timing-summary.py DIR
DIR holds one <pid>.jsonl per app launch (apps/apple/timing, or the walk in
apps/apple/test). A visit to a screen runs from its appear to the next
screen's appear. For each kind of screen (the .screenName before any ":",
so every run page is "run"):

- visits   how many times it came up
- draw     ms from appear to the first frame (median)
- data     ms from appear until its last file arrived (median, max); only
           the first burst, files each within 3 s of the one before, so a
           refresh every 30 s while you stay isn't counted as loading
- ready    ms from appear to the first frame after that (median, max)
- stall    longest the main thread went without a frame, in any visit
- net      requests per visit and kB per visit (medians)
- disk     cached copies read per visit and kB per visit (medians)

Then the slowest visits by name, and the files fetched most.
"""

import collections
import glob
import json
import os
import statistics
import sys

QUIET = 3000


def load(path):
    events = []
    with open(path) as f:
        for line in f:
            try:
                events.append(json.loads(line))
            except ValueError:
                pass  # a line cut short when the app was closed
    return sorted(events, key=lambda e: e.get("t", 0))


def visits(events):
    out, cur = [], None
    for e in events:
        kind = e.get("e")
        if kind == "appear":
            if cur:
                out.append(cur)
            cur = {"screen": e["screen"], "t0": e["t"], "first": None, "frames": [],
                   "net": [], "disk": [], "stall": 0.0}
            continue
        if cur is None:
            continue
        if kind == "frame":
            if cur["first"] is None:
                cur["first"] = e["t"]
            cur["frames"].append(e["t"])
        elif kind == "net":
            cur["net"].append(e)
        elif kind == "disk":
            cur["disk"].append(e)
        elif kind == "stall":
            cur["stall"] = max(cur["stall"], e["ms"])
    if cur:
        out.append(cur)
    for v in out:
        t0 = v["t0"]
        # The screen's own loading: files that come in a burst from appear,
        # each within QUIET ms of the one before. Later ones are refreshes
        # (every 30 s, say) and still count in net/disk, not in data/ready.
        data, last = [], t0
        for t in sorted(e["t"] for e in v["net"] + v["disk"]):
            if t - last > QUIET:
                break
            data.append(t)
            last = t
        v["draw"] = v["first"] - t0 if v["first"] is not None else None
        v["data"] = max(data) - t0 if data else 0.0
        last = max(data) if data else t0
        after = [t for t in v["frames"] if t >= last]
        v["ready"] = after[0] - t0 if after else None
    return out


def med(xs):
    xs = [x for x in xs if x is not None]
    return statistics.median(xs) if xs else None


def top(xs):
    xs = [x for x in xs if x is not None]
    return max(xs) if xs else None


def ms(x):
    return "-" if x is None else "%.0f" % x


def kb(x):
    return "-" if x is None else "%.0f" % (x / 1024)


def main():
    d = sys.argv[1]
    files = sorted(glob.glob(os.path.join(d, "*.jsonl")))
    if not files:
        print("no timing logs in %s" % d)
        return
    vs = [v for f in files for v in visits(load(f))]
    if not vs:
        print("no screens in %s" % d)
        return
    by = collections.defaultdict(list)
    for v in vs:
        by[v["screen"].split(":")[0]].append(v)

    head = ("screen", "visits", "draw", "data", "max", "ready", "max", "stall", "net", "kB", "disk", "kB")
    fmt = "%-16s %6s %6s %6s %6s %6s %6s %6s %5s %6s %5s %6s"
    print(fmt % head)
    rows = []
    for name, group in by.items():
        rows.append((med([v["ready"] for v in group]) or 0, name, group))
    for _, name, group in sorted(rows, key=lambda r: r[0], reverse=True):
        print(fmt % (
            name[:16], len(group),
            ms(med([v["draw"] for v in group])),
            ms(med([v["data"] for v in group])), ms(top([v["data"] for v in group])),
            ms(med([v["ready"] for v in group])), ms(top([v["ready"] for v in group])),
            ms(top([v["stall"] for v in group])),
            "%.0f" % med([len(v["net"]) for v in group]),
            kb(med([sum(e["bytes"] for e in v["net"]) for v in group])),
            "%.0f" % med([len(v["disk"]) for v in group]),
            kb(med([sum(e["bytes"] for e in v["disk"]) for v in group]))))

    print()
    print("slowest visits (ready ms, screen, net requests / kB, longest stall ms):")
    slow = sorted((v for v in vs if v["ready"] is not None), key=lambda v: v["ready"], reverse=True)[:10]
    for v in slow:
        print("  %6.0f  %-28s %3d / %5s kB  stall %s" % (
            v["ready"], v["screen"][:28], len(v["net"]), kb(sum(e["bytes"] for e in v["net"])), ms(v["stall"] or None)))

    print()
    print("files fetched most (times, kB in all, slowest ms, statuses):")
    fetched = collections.defaultdict(list)
    for v in vs:
        for e in v["net"]:
            fetched[e["url"].split("?")[0]].append(e)
    for url, es in sorted(fetched.items(), key=lambda kv: (len(kv[1]), sum(e["bytes"] for e in kv[1])), reverse=True)[:12]:
        statuses = ",".join(sorted({str(e["status"]) for e in es}))
        short = url.replace("https://d2qwe1xndvncw9.cloudfront.net/", "cdn/")
        print("  %4d  %6s  %6.0f  %-8s %s" % (len(es), kb(sum(e["bytes"] for e in es)), max(e["ms"] for e in es), statuses, short))


main()
