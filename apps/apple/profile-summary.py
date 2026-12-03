"""Summarize an Instruments trace (apps/apple/profile): for each table of
interest in its table of contents, export it and print the top rows.

- time-profile: samples by function, ours first (DwpWatch, DwpFeed), then all.
- SwiftUI tables (view body updates and the like): rows counted by the
  first text column that names a view, with total duration when there is one.
- hitches / hangs: how many, and the longest.

Instruments' export is XML where a value seen before is written once with an
id and later as ref="id"; this resolves those.
"""

import collections
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

trace, out = sys.argv[1], sys.argv[2]
# The app's pid, still running: addresses the trace couldn't name are named
# by atos from the live process (a trace attached to a simulator app comes
# without symbols, and symbolicate won't take our dSYM for it).
PID = sys.argv[3] if len(sys.argv) > 3 else None
ADDR = re.compile(r"^0x[0-9a-f]+$")


def atos(addrs):
    """{address: (name, image)} for the addresses atos can name."""
    if not PID or not addrs:
        return {}
    addrs = sorted(addrs)
    got = {}
    for i in range(0, len(addrs), 500):
        chunk = addrs[i:i + 500]
        r = subprocess.run(["xcrun", "atos", "-p", PID, *chunk], capture_output=True, text=True)
        for a, line in zip(chunk, r.stdout.splitlines()):
            m = re.match(r"^(.*?) \(in ([^)]+)\)", line)
            if m:
                got[a] = (m.group(1), m.group(2))
    return got
toc = ET.parse(f"{out}/toc.xml").getroot()
OURS = re.compile(r"DwpWatch|DwpFeed|DwpUI")


def export(schema):
    path = f"{out}/{schema}.xml"
    xp = f'/trace-toc/run[@number="1"]/data/table[@schema="{schema}"]'
    subprocess.run(["xcrun", "xctrace", "export", "--input", trace, "--xpath", xp, "--output", path],
                   check=True, capture_output=True)
    return ET.parse(path).getroot()


def rows(root):
    """Each row as {column mnemonic: element}, with refs resolved."""
    ids = {}
    for e in root.iter():
        if "id" in e.attrib:
            ids[e.attrib["id"]] = e
    cols = [c.findtext("mnemonic") for c in root.iter("col")]
    for row in root.iter("row"):
        vals = {}
        for name, e in zip(cols, list(row)):
            vals[name] = ids.get(e.attrib.get("ref"), e)
        yield vals, ids


def text(e):
    return (e.attrib.get("fmt") or e.text or "").strip() if e is not None else ""


def nanos(e):
    try:
        return int(e.text)
    except (TypeError, ValueError, AttributeError):
        return None


def time_profile(root):
    ours, leaf, incl = collections.Counter(), collections.Counter(), collections.Counter()
    n = 0
    samples = []
    for r, ids in rows(root):
        bt = next((v for k, v in r.items() if v is not None and v.tag in ("backtrace", "tagged-backtrace")), None)
        if bt is None:
            continue
        n += 1
        frames = [ids.get(f.attrib.get("ref"), f) for f in bt.iter("frame")]
        names = []
        for f in frames:
            b = f.find("binary")
            b = ids.get(b.attrib.get("ref"), b) if b is not None else None
            names.append((f.attrib.get("name", "?"), b.attrib.get("name", "") if b is not None else ""))
        t = next((nanos(v) for k, v in r.items() if k and "time" in k.lower() and nanos(v) is not None), None)
        samples.append((t, names))
    named = atos({nm for _, names in samples for nm, _ in names if ADDR.match(nm)})
    if named:
        print(f"(atos named {len(named)} addresses)")
    per_s, conf_s = collections.Counter(), collections.Counter()
    t0 = min((t for t, _ in samples if t is not None), default=None)
    for t, names in samples:
        if t is not None:
            sec = int((t - t0) / 1e9)
            per_s[sec] += 1
            if names and "conformsToProtocol" in names[0][0]:
                conf_s[sec] += 1
        names = [named.get(nm, (nm, b)) if ADDR.match(nm) else (nm, b) for nm, b in names]
        if names:
            leaf[names[0][0]] += 1
        mine = next((nm for nm, b in names if OURS.search(b or "") or OURS.search(nm)), None)
        if mine:
            ours[mine] += 1
        for nm in {nm for nm, b in names if OURS.search(b or "")}:
            incl[nm] += 1
    print(f"\n== Time profile: {n} samples")
    print("-- our code on the stack (innermost frame of ours):")
    for nm, c in ours.most_common(15):
        print(f"{c:7d}  {nm[:110]}")
    print("-- our functions anywhere on the stack (time in them and what they call):")
    for nm, c in incl.most_common(25):
        print(f"{c:7d}  {nm[:110]}")
    print("-- where the CPU was (innermost frame):")
    for nm, c in leaf.most_common(10):
        print(f"{c:7d}  {nm[:110]}")
    if per_s:
        print("-- samples per second of the recording (protocol-conformance lookups in brackets):")
        print("  " + " ".join(f"{sec}s:{per_s[sec]}[{conf_s[sec]}]" for sec in range(max(per_s) + 1)))


def grouped(root, title):
    count, dur = collections.Counter(), collections.Counter()
    key = None
    for r, _ in rows(root):
        if key is None:
            # The first column with view-like text names the row.
            key = next((k for k, v in r.items() if k and re.search(r"view|name|description|type|label", k, re.I)),
                       next(iter(r), None))
        name = text(r.get(key)) or "?"
        count[name] += 1
        d = next((nanos(v) for k, v in r.items() if k and re.search(r"duration", k, re.I)), None)
        if d:
            dur[name] += d
    total = sum(count.values())
    print(f"\n== {title}: {total} rows (by {key})")
    for nm, c in count.most_common(15):
        extra = f"  {dur[nm] / 1e6:9.1f} ms" if dur[nm] else ""
        print(f"{c:7d}{extra}  {nm[:100]}")


def hitches(root, title):
    ds = []
    for r, _ in rows(root):
        d = next((nanos(v) for k, v in r.items() if k and re.search(r"duration", k, re.I)), None)
        if d:
            ds.append(d)
    ds.sort(reverse=True)
    print(f"\n== {title}: {len(ds)}" + (", longest " + ", ".join(f"{d / 1e6:.0f} ms" for d in ds[:5]) if ds else ""))


schemas = sorted({t.attrib["schema"] for t in toc.iter("table") if "schema" in t.attrib})
print("tables:", ", ".join(schemas))
for s in schemas:
    try:
        if s == "time-profile":
            time_profile(export(s))
        elif re.search(r"hitch|hang", s):
            hitches(export(s), s)
        elif re.search(r"swiftui", s):
            grouped(export(s), s)
    except Exception as e:  # one odd table shouldn't hide the rest
        print(f"\n== {s}: couldn't read ({e})")
