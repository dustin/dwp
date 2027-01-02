"""The watch app's feed: small per-spot JSON files next to live/wind.json.

live-wind writes, at most every WATCH_EVERY seconds:

    live/watch/kihei.json    Kīhei station (+ Wailea), rating, forecast, tide, surf alerts
    live/watch/maliko.json   Hoʻokipa (+ Kanaha), rating, forecast, tide, buoys, swell forecast
    live/watch/buoys.json    every live buoy: dominant swell, kJ and its trend,
                             swells, the last 24 h of kJ and the latest spectrum
    live/watch/summary.json  each spot's lead reading and the rating, for a
                             best-bet complication

The wind class (web/lib/data/wind-quality.json) and the forecast blend
(web/lib/data/wind-forecast.json, as web/lib/components/forecast.js does it)
are worked out here, so the watch only draws. Times are HST ISO strings;
speeds kn; directions degrees from; ratings out of 10.
"""

import csv
import io
import json
import math
import os
from datetime import date, datetime, timedelta, timezone

from mqtt_weather import HST

HOUR = 3600
DATA = os.environ.get("DWP_DATA") or os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "..", "web", "lib", "data")
RIDEABLE = {"magic", "good", "hard"}
FT = 3.2808399
BUOY_FRESH = 3 * HOUR  # a buoy with no report this recent is offline
FORECAST_DAYS = 3  # days after today with an hourly outlook
# NOAA CO-OPS tide stations (web/lib/components/tides.js STATIONS).
TIDE_STATIONS = {"kahului": ("1615680", "Kahului Harbor"), "kihei": ("TPT2797", "Kīhei (Maʻalaea Bay)")}
TREND_SPAN, TREND_STEP = 3600, 600
KJ_BACK = 6 * HOUR  # a buoy's kJ trend: now against this long ago
KJ_STEADY = 0.15  # within this share of then, the kJ is steady
KJ_HOURS = 24  # the kJ history in buoys.json
SPECTRUM_FREQ = (0.04, 0.35)  # Hz, the web's spectrum (spectrum.js FREQ_DOMAIN)  # the sparkline: last hour, every 10 min

# Each watch spot: its stations (the first leads), the forecast and rating
# keys, and where the sun is figured from (forecast.js SPOTS).
SPOTS = {
    "kihei": {"label": "Kīhei", "stations": ["kihei", "wailea"], "forecast": "kihei",
              "rating": "kihei", "at": (20.785, -156.466),
              "tide": ("kihei", "Kaipukaihina", 1.5), "buoys": [], "water": "wailea"},
    "maliko": {"label": "Maliko", "stations": ["hookipa", "kanaha"], "forecast": "hookipa",
               "rating": "ns", "at": (20.933, -156.357),
               "tide": ("kahului", "Kaʻa", None), "buoys": [("pauwela", "Pauwela"), ("waimea", "Waimea")],
               "swell": True, "stationForecasts": ["kanaha"]},
}


def forecast_sites():
    """The wind_forecast sites the feed reads: each spot's forecast, its other
    stations' forecasts and the sites their blends borrow models from."""
    sites = {s["forecast"] for s in SPOTS.values()} | \
        {site for s in SPOTS.values() for site in s.get("stationForecasts", [])}
    return sites | {f for site in sites for f in BLEND[site].get("modelsFrom", {}).values()}


def blend_rows(site, forecasts):
    """forecast.js blendRows: the rows a site's blend reads, each model from the
    site whose cell it uses (modelsFrom, else the site itself)."""
    frm = BLEND[site].get("modelsFrom", {})
    return [r for s, rows in forecasts.items() for r in rows or [] if frm.get(r["model"], site) == s]


# Every live buoy (web/lib/components/buoy-map.js LIVE_BUOYS), the North
# Shore's first (REGION_BUOYS), for live/watch/buoys.json: site, label,
# where, lat, lon.
BUOYS = [
    ("pauwela", "Pauwela", "off Maui's North Shore", 21.018, -156.421),
    ("waimea", "Waimea Bay", "off Oʻahu's North Shore", 21.671, -158.118),
    ("mokapu", "Mokapu Point", "off Oʻahu's windward side", 21.414, -157.681),
    ("n_hawaii", "N Hawaii", "245 nm northeast of Honolulu", 23.534, -153.752),
    ("nw_hawaii", "NW Hawaii", "188 nm northwest of Kauaʻi", 24.475, -162.03),
    ("hilo", "Hilo", "off Hawaiʻi Island's east side", 19.779, -154.97),
    ("barbers_point", "Barbers Point", "off Kalaeloa, Oʻahu's southwest corner", 21.323, -158.149),
    ("sw_hawaii", "SW Hawaii", "215 nm south-southwest of Hilo", 17.07, -157.755),
    ("se_hawaii", "SE Hawaii", "205 nm southeast of Hilo", 17.504, -152.197),
]


LABELS = {"kihei": "Kīhei", "wailea": "Wailea", "hookipa": "Hoʻokipa", "kanaha": "Kanaha"}


def _load(name):
    with open(os.path.join(DATA, name)) as f:
        return json.load(f)


QUALITY = _load("wind-quality.json")
BLEND = _load("wind-forecast.json")["stations"]


def hst(t):
    return datetime.fromtimestamp(t, HST).isoformat(timespec="seconds")


def wind_class(site, wavg, wdir):
    """wind-quality.js windClass: a class key, or None (no table or no direction)."""
    q = QUALITY["stations"].get(site)
    if not q or wdir is None:
        return None
    deg = round(wdir) % 360
    for r in q["ranges"]:
        lo, hi = r["from"], r["to"]
        if (lo <= deg <= hi) if lo <= hi else (deg >= lo or deg <= hi):
            break
    else:
        return "nogo"
    if wavg is not None and wavg < q["floor"]:
        return "light"
    return r["class"]


def sun_times(day, lat, lon):
    """forecast.js sunTimes: (rise, set) epoch seconds for a Hawaii day."""
    rad = math.pi / 180
    noon = datetime(day.year, day.month, day.day, 22, tzinfo=timezone.utc).timestamp()
    n = round(noon / 86400 + 2440587.5 - 2451545 + lon / 360)
    j = n - lon / 360
    m = (357.5291 + 0.98560028 * j) % 360
    c = 1.9148 * math.sin(m * rad) + 0.02 * math.sin(2 * m * rad) + 0.0003 * math.sin(3 * m * rad)
    lam = (m + c + 180 + 102.9372) % 360
    transit = 2451545 + j + 0.0053 * math.sin(m * rad) - 0.0069 * math.sin(2 * lam * rad)
    decl = math.asin(math.sin(lam * rad) * math.sin(23.4397 * rad))
    w = math.acos((math.sin(-0.833 * rad) - math.sin(lat * rad) * math.sin(decl))
                  / (math.cos(lat * rad) * math.cos(decl))) / rad
    to_t = lambda jd: (jd - 2440587.5) * 86400  # noqa: E731
    return to_t(transit - w / 360), to_t(transit + w / 360)


def _ts(s):
    """A DuckDB CSV timestamp ('2026-11-30 00:00:00-10') as epoch seconds."""
    s = s.strip().replace(" ", "T", 1)
    if len(s) >= 3 and s[-3] in "+-" and s[-3:].lstrip("+-").isdigit():
        s += ":00"
    return datetime.fromisoformat(s).timestamp()


def parse_forecast(text):
    """wind_forecast rows from a published data.csv."""
    out = []
    for row in csv.DictReader(io.StringIO(text)):
        try:
            out.append({"model": row["model"], "issued": _ts(row["issued"]) if row["issued"] else None,
                        "ts": _ts(row["ts"]), "wavg": float(row["wavg"]),
                        "wdir": float(row["wdir"]) if row["wdir"] else None})
        except (KeyError, ValueError):
            continue
    return out


def _mean_dir(ds):
    s = sum(math.sin(d * math.pi / 180) for d in ds) / len(ds)
    c = sum(math.cos(d * math.pi / 180) for d in ds) / len(ds)
    return (math.atan2(s, c) * 180 / math.pi + 360) % 360


def _newest_runs(rows):
    """Each model's newest run, by hour: [(ts, {model: row})], oldest first."""
    newest = {}
    for r in rows:
        if r["issued"] is not None and r["issued"] > newest.get(r["model"], -math.inf):
            newest[r["model"]] = r["issued"]
    by = {}
    for r in rows:
        if r["issued"] is not None and r["issued"] == newest.get(r["model"]):
            by.setdefault(r["ts"], {})[r["model"]] = r
    return sorted(by.items())


def _blend_hour(site, models):
    cfg = BLEND[site]
    if not all(m in models and models[m]["wdir"] is not None for m in cfg["models"]):
        return None
    avg = sum(models[m]["wavg"] for m in cfg["models"]) / len(cfg["models"])
    dm = cfg["directionModel"]
    wdir = models[dm]["wdir"] if dm else _mean_dir([models[m]["wdir"] for m in cfg["models"]])
    return avg, wdir


def _hst_hour(t):
    return datetime.fromtimestamp(t, HST).hour


def _hst_day(t):
    return datetime.fromtimestamp(t, HST).date()


def forecast(site, rows, obs, now, at):
    """forecast.js hourlyForecast + todayWindow + outlook, for the watch:
    today's daylight hours ahead, the rideable window, coming afternoons.
    obs are the station's readings ({t, wavg, wdir}), oldest first."""
    cfg = BLEND[site]
    runs = _newest_runs(rows)
    hours = []
    for ts, models in runs:
        b = _blend_hour(site, models)
        if b:
            k = str(min(18, max(7, _hst_hour(ts))))
            hours.append((ts, cfg["hourly"][k]["a"] + cfg["hourly"][k]["b"] * b[0], b[1]))
    offset = 0.0
    if obs and now - obs[-1]["t"] < HOUR and hours:
        last = obs[-1]
        recent = [d["wavg"] for d in obs if last["t"] - d["t"] <= HOUR / 2]
        near = min(hours, key=lambda h: abs(h[0] - last["t"]))
        if abs(near[0] - last["t"]) <= HOUR:
            offset = sum(recent) / len(recent) - near[1]
    adj = []
    for ts, wavg, wdir in hours:
        lead = (ts - now) / HOUR
        if lead > -1:
            wavg += offset * math.exp(-max(0, lead) / cfg["nowcastHours"])
        wavg = max(0.0, wavg)
        adj.append((ts, wavg, wdir))
    hour = lambda ts, wavg, wdir: {"ts": hst(ts), "avg": round(wavg, 1), "dir": round(wdir),  # noqa: E731
                                   "class": wind_class(site, wavg, wdir)}
    rise, sunset = sun_times(_hst_day(now), *at)
    ahead = [hour(*h) for h in adj if rise - HOUR / 2 <= h[0] <= sunset and h[0] >= now - HOUR / 2]
    window = _window(ahead)
    days = {}
    for ts, models in runs:
        if 12 <= _hst_hour(ts) <= 16:
            b = _blend_hour(site, models)
            if b:
                days.setdefault(_hst_day(ts), []).append(b)
    afternoons = {}
    today = _hst_day(now)
    for day, bs in sorted(days.items()):
        if len(bs) < 4 or day < today or (day == today and _hst_hour(now) >= 16):
            continue
        wavg = cfg["afternoon"]["a"] + cfg["afternoon"]["b"] * sum(b[0] for b in bs) / len(bs)
        wdir = _mean_dir([b[1] for b in bs])
        afternoons[day] = {"day": day.isoformat(), "avg": round(wavg, 1), "dir": round(wdir),
                           "class": wind_class(site, wavg, wdir)}
    # The coming days: each one's daylight hours, rideable window and afternoon.
    coming = []
    for i in range(1, FORECAST_DAYS + 1):
        day = today + timedelta(days=i)
        r, st = sun_times(day, *at)
        hs = [hour(*h) for h in adj if r - HOUR / 2 <= h[0] <= st]
        if not hs:
            continue
        coming.append({"day": day.isoformat(), "sunrise": hst(r), "sunset": hst(st), "hours": hs,
                       "window": _window(hs), "afternoon": afternoons.get(day)})
    return {"sunrise": hst(rise), "sunset": hst(sunset), "offset": round(offset, 1),
            "typicalError": cfg["typicalError"]["hourly"], "hours": ahead, "window": window,
            "afternoons": list(afternoons.values())[:FORECAST_DAYS + 1], "days": coming}


def _window(hours):
    """The first to last rideable hour, with the peak, or None."""
    ok = [h for h in hours if h["class"] in RIDEABLE]
    if not ok:
        return None
    peak = max(ok, key=lambda h: h["avg"])
    return {"from": ok[0]["ts"], "to": ok[-1]["ts"], "peak": peak["avg"], "peakAt": peak["ts"]}


# MARK: water

CARRIES_DX = -2  # Wailea cam px/s toward Mākena where the finish usually carries (kihei.md)


def water(site, mo, cam):
    """A cam's latest water motion and vision read, as the Kīhei page's cam
    card shows them: dx px/s, < 0 toward Mākena (down the coast, with the
    run), > 0 toward Kīhei (up the coast, against it). None without either."""
    if not mo and not cam:
        return None
    obj = {"site": site, "motion": None, "read": None}
    if mo:
        down = mo.get("down_since")
        if mo.get("good"):
            # The cam is down: its last measured reading, with when it went down.
            mo = {**mo["good"], "skipped": mo["skipped"]}
        dx = mo.get("dx")
        obj["motion"] = {"stamp": hst(mo["t"]), "skipped": mo.get("skipped") or None,
                         "down": hst(down) if down else None,
                         "dx": None if dx is None else round(dx, 1),
                         "toward": None if dx is None else ("Mākena" if dx < 0 else "Kīhei"),
                         "share": None if dx is None else round(100 * (mo["left"] if dx < 0 else 1 - mo["left"])),
                         "carries": None if dx is None else dx <= CARRIES_DX,
                         "opposed": None if dx is None else dx > 0,
                         "whitecaps": mo.get("whitecaps")}
    if cam:
        obj["read"] = {"stamp": hst(cam["t"]), "sea": cam.get("sea") or None,
                       "shorebreak": cam.get("shorebreak") or None,
                       "daylight": cam.get("daylight", True), "description": cam.get("description") or None}
    return obj


# MARK: buoys

def parse_swell(text):
    """swell rows (the buoy's significant wave): {t, height m, period, dir}."""
    out = []
    for row in csv.DictReader(io.StringIO(text)):
        try:
            out.append({"t": _ts(row["ts"]), "height": float(row["wave_height"]),
                        "period": float(row["wave_period"]) if row.get("wave_period") else None,
                        "dir": float(row["wave_direction"]) if row.get("wave_direction") else None})
        except (KeyError, ValueError):
            continue
    return out


def parse_partitions(text):
    """swell_partition rows: {t, rank, height m, period, dir, energy, kj}.
    kj is the reading's Surfline-style kJ (on every rank), None when the
    buoy had no spectrum near it."""
    out = []
    for row in csv.DictReader(io.StringIO(text)):
        try:
            out.append({"t": _ts(row["ts"]), "rank": int(row["rank"]), "height": float(row["height"]),
                        "period": float(row["period"]), "dir": float(row["direction"]),
                        "energy": float(row["energy"]) if row.get("energy") else None,
                        "kj": float(row["surfline_kj"]) if row.get("surfline_kj") else None})
        except (KeyError, ValueError):
            continue
    return out


def parse_spectrum(text):
    """swell_spectrum rows: {t, freq Hz, energy m²/Hz, dir}."""
    out = []
    for row in csv.DictReader(io.StringIO(text)):
        try:
            out.append({"t": _ts(row["ts"]), "freq": float(row["freq"]), "energy": float(row["energy"]),
                        "dir": float(row["direction"])})
        except (KeyError, ValueError):
            continue
    return out


def _kj_by_time(parts):
    """{t: the reading's kJ} from swell_partition rows."""
    return {p["t"]: p["kj"] for p in parts if p["rank"] == 1 and p.get("kj") is not None}


def kj_trend(kjs, t):
    """(kJ KJ_BACK before t, "up" | "down" | "steady"), from the reading
    nearest then (within an hour), or (None, None) with none."""
    then = min((u for u in kjs if abs(u - (t - KJ_BACK)) <= HOUR),
               key=lambda u: abs(u - (t - KJ_BACK)), default=None)
    if then is None or t not in kjs or not kjs[then]:
        return None, None
    was, ratio = kjs[then], kjs[t] / kjs[then]
    return round(was), "up" if ratio > 1 + KJ_STEADY else "down" if ratio < 1 - KJ_STEADY else "steady"


def _swell_kjs(top, kj, parts):
    """Each swell's share of its reading's kJ, as swellKJShares (web
    spectral-partitions.js) does it: energy × period², scaled so all that
    reading's swells (ranks past 1) add up to its kJ. Rank 1, the whole
    sea, gets kj."""
    def share(p):
        same = [q for q in parts if q["t"] == p["t"] and q["rank"] > 1 and q.get("energy") is not None]
        total = sum(q["energy"] * q["period"] ** 2 for q in same)
        if p["rank"] == 1 or p.get("energy") is None or p.get("kj") is None or total <= 0:
            return None
        return round(p["kj"] * p["energy"] * p["period"] ** 2 / total)
    return [(None if kj is None else round(kj)) if p["rank"] == 1 else share(p) for p in top]


def buoy(site, label, swell, parts, now):
    """A buoy's latest report (its dominant swell), kJ and its trend, and
    its top swells; offline when the last report is over BUOY_FRESH old
    (or there is none in what was read)."""
    last = max(swell, key=lambda r: r["t"], default=None)
    if not last:
        return {"site": site, "label": label, "offline": True, "stamp": None}
    # The swells come from the spectrum, which can lag the report: take
    # the latest reading that split into swells, if within BUOY_FRESH.
    split = max((p["t"] for p in parts if p["rank"] > 1 and last["t"] - p["t"] <= BUOY_FRESH), default=None)
    # First the whole sea, as the report has it (what the apps lead with).
    head = [{"t": last["t"], "rank": 1, "height": last["height"], "period": last["period"],
             "dir": last["dir"]}]
    rest = sorted((p for p in parts if p["t"] == split and p["rank"] > 1), key=lambda p: p["rank"])
    # Older apps need every swell's period and direction.
    top = [p for p in head + rest if p["period"] is not None and p["dir"] is not None][:3]
    kjs = _kj_by_time(parts)
    kj = kjs.get(last["t"])
    was, trend = kj_trend(kjs, last["t"])
    return {"site": site, "label": label, "offline": now - last["t"] > BUOY_FRESH,
            "stamp": hst(last["t"]), "heightFt": round(last["height"] * FT, 1),
            "period": _r1(last["period"]), "dir": None if last["dir"] is None else round(last["dir"]),
            "kj": None if kj is None else round(kj), "kjThen": was, "trend": trend,
            "swells": [{"heightFt": round(p["height"] * FT, 1), "period": _r1(p["period"]),
                        "dir": None if p["dir"] is None else round(p["dir"]), "kj": k} for p, k in zip(top, _swell_kjs(top, kj, parts))]}


def spectrum(rows):
    """The latest spectrum reading, {stamp, bins: [[freq, energy, dir]]}
    over SPECTRUM_FREQ, or None."""
    last = max((r["t"] for r in rows), default=None)
    if last is None:
        return None
    lo, hi = SPECTRUM_FREQ
    bins = sorted((r for r in rows if r["t"] == last and lo <= r["freq"] <= hi), key=lambda r: r["freq"])
    return {"stamp": hst(last), "bins": [[r["freq"], round(r["energy"], 3), round(r["dir"])] for r in bins]}


def buoy_detail(site, label, where, swell, parts, spec, now, at=None, forecast=None):
    """buoy() plus where it is (words, and lat, lon from at), its kJ over the last KJ_HOURS ([{stamp,
    kJ}]), its latest spectrum and forecast (swell_forecast's, or None): one entry of buoys.json."""
    out = buoy(site, label, swell, parts, now)
    out["where"] = where
    if at:
        out["lat"], out["lon"] = at
    out["kjHistory"] = [{"stamp": hst(t), "kj": round(k)} for t, k in sorted(_kj_by_time(parts).items())
                        if now - t <= KJ_HOURS * HOUR]
    out["spectrum"] = spectrum(spec)
    out["forecast"] = forecast
    return out


def buoy_forecast(site, swell, swell_buoys, now):
    """A buoy's swell forecast for buoys.json: Pauwela's is the north shore's
    (live/swell.json, heads-up and all), the rest live/swell-buoys.json's,
    with no heads-up and no "big"."""
    if site == "pauwela":
        return swell_forecast(swell, now)
    try:
        b = (swell_buoys or {})["buoys"][site]
        doc = {"updated": swell_buoys["updated"], "hours": b["hours"], "point": b.get("point"), "model": b.get("model")}
    except (KeyError, TypeError):
        return None
    return swell_forecast(doc, now)


# MARK: tides

def parse_tides(obj):
    """NOAA hilo predictions JSON (time_zone=gmt) as [(t, ft, high)]."""
    out = []
    for p in obj.get("predictions") or []:
        t = datetime.fromisoformat(p["t"].replace(" ", "T")).replace(tzinfo=timezone.utc).timestamp()
        out.append((t, float(p["v"]), p["type"] == "H"))
    return sorted(out)


def _tide_height(ex, t):
    """tides.js heightAt: half-cosine between the extremes either side."""
    for (ta, ha, _), (tb, hb, _) in zip(ex, ex[1:]):
        if ta <= t <= tb:
            f = (t - ta) / (tb - ta)
            return ha + (hb - ha) * (1 - math.cos(math.pi * f)) / 2, hb > ha
    return None, None


def _crossings(ex, level):
    """tides.js crossings: times the curve passes level."""
    out = []
    for (ta, ha, _), (tb, hb, _) in zip(ex, ex[1:]):
        if (level - ha) * (level - hb) >= 0:
            continue
        f = math.acos(1 - 2 * (level - ha) / (hb - ha)) / math.pi
        out.append(ta + f * (tb - ta))
    return out


def tide(station, spot, enough, ex, now):
    """Height now, rising or falling, the last turn and the next highs and
    lows (so a reader can work out the height later itself), and for a spot
    with an enough level when that changes. None without predictions."""
    h, rising = _tide_height(ex, now)
    if h is None:
        return None
    turn = lambda t, v, hi: {"ts": hst(t), "type": "H" if hi else "L", "ft": round(v, 2)}  # noqa: E731
    obj = {"spot": spot, "station": TIDE_STATIONS[station][1], "ft": round(h, 1), "rising": rising,
           "prev": turn(*[e for e in ex if e[0] <= now][-1]),
           "next": [turn(*e) for e in ex if e[0] > now][:4],
           "enough": enough, "enoughNow": None, "enoughChange": None}
    if enough is not None:
        obj["enoughNow"] = h >= enough
        nxt = next((t for t in _crossings(ex, enough) if t > now), None)
        obj["enoughChange"] = nxt and hst(nxt)
    return obj


def _r1(v):
    return None if v is None else round(v, 1)


def _station(site, readings, label, now):
    """A station's latest reading, class and last-hour trend, or None."""
    if not readings:
        return None
    r = readings[-1]
    trend = []
    for k in range(TREND_SPAN // TREND_STEP, -1, -1):
        edge = r["t"] - k * TREND_STEP
        near = [d["wavg"] for d in readings if edge - TREND_STEP < d["t"] <= edge]
        trend.append(round(sum(near) / len(near), 1) if near else None)
    return {"site": site, "label": LABELS.get(site) or label or site, "stamp": hst(r["t"]), "age": round(now - r["t"]),
            "avg": _r1(r["wavg"]), "gust": _r1(r["wgust"]), "lull": _r1(r["wlull"]),
            "dir": None if r["wdir"] is None else round(r["wdir"]),
            "class": wind_class(site, r["wavg"], r["wdir"]), "trend": trend}


def _rating(rating, side):
    if not rating:
        return None
    score = rating[side]
    other = rating["ns" if side == "kihei" else "kihei"]
    best = rating["rec"] != "no can" and not rating.get("dark") and score >= other
    return {"stamp": hst(rating["t"]), "score": round(score * 2.5), "best": best,
            "dark": bool(rating.get("dark")), "rec": rating["rec"]}


# The shores whose surf a spot's run starts or ends on: a surf alert for
# them counts against the spot in Today's pick (web/hub/index.md pickCard
# too; live/rating lowers the run rating the same way).
EXPOSED = {"maliko": {"north", "east"}, "kihei": {"south"}}
SURF_ADVISORY = 0.5  # what an advisory leaves of a spot's weight in the pick


def surfed_out(spot, alerts):
    """The surf alert events that keep `spot` out of the pick: those for
    its exposed shores (or for no shore in particular), each event once:
    an advisory for north and another for east is one "High Surf Advisory"."""
    return list(dict.fromkeys(a["event"] for a in alerts or []
                              if not a.get("shores") or EXPOSED[spot] & set(a["shores"])))


def pick(forecasts, now, alerts=None):
    """Today's pick, as the hub's Today's pick card makes it: the spot with
    the most rideable hours left today, each weighted by its class rank,
    halved for a surf advisory on its shores and last for a warning
    (alerts {spot: surf_alerts}). {stamp, dark, spot (None when
    nothing's rideable), label, from, to, peak, peakDir, peakClass, surf
    (the alerts it was picked despite, or []), others: [{spot, label,
    window or None, surf}]}."""
    rank = {k: v["rank"] for k, v in QUALITY["classes"].items()}
    alerts = alerts or {}
    opts = []
    for spot, fc in forecasts.items():
        hours = (fc or {}).get("hours") or []
        ok = [h for h in hours if h["class"] in RIDEABLE]
        opts.append((sum(rank[h["class"]] for h in ok), spot, fc, ok))
    # A surf advisory on a spot's shores halves its weight (still rideable
    # for some, not most); a warning puts it after every other spot.
    def weight(o):
        surf = surfed_out(o[1], alerts.get(o[1]))
        warned = any("warning" in (e or "").lower() for e in surf)
        return (warned, -o[0] * (SURF_ADVISORY if surf else 1))
    opts.sort(key=weight)
    sunset = [datetime.fromisoformat(fc["sunset"]).timestamp() for _, _, fc, _ in opts if fc]
    obj = {"stamp": hst(now), "dark": bool(sunset) and all(now > t for t in sunset), "spot": None,
           "others": []}

    def window(spot, fc, ok):
        surf = surfed_out(spot, alerts.get(spot))
        if not ok:
            return {"spot": spot, "label": SPOTS[spot]["label"], "window": None, "surf": surf}
        peak = max(ok, key=lambda h: h["avg"])
        return {"spot": spot, "label": SPOTS[spot]["label"],
                "window": {"from": ok[0]["ts"], "to": ok[-1]["ts"], "peak": peak["avg"], "peakAt": peak["ts"]},
                "peakDir": peak["dir"], "peakClass": peak["class"], "surf": surf}

    best = next((o for o in opts if o[0] > 0), None)
    if best:
        obj.update(window(*best[1:]))
        obj["others"] = [window(*o[1:]) for o in opts if o is not best]
    else:
        obj["others"] = [window(*o[1:]) for o in opts]
    return obj


def unwrap(text):
    """NWS text with its hard line wraps joined, paragraphs kept."""
    if not text:
        return text
    return "\n\n".join(" ".join(p.split("\n")).strip() for p in text.split("\n\n") if p.strip())


def surf_alerts(alerts, spot, now):
    """The NWS High Surf Advisories / Warnings in force for a spot (started
    and not ended), from
    live/alerts.json (live/surf-alerts): [{event, warning, headline, what,
    description, shores, sent, ends, url}], sent and ends as HST times or
    null, description the full NWS text unwrapped into paragraphs."""
    def stamp(s):
        try:
            return hst(datetime.fromisoformat(s).timestamp()) if s else None
        except ValueError:
            return None
    out = []
    for a in alerts or []:
        try:
            ends = datetime.fromisoformat(a["ends"]).timestamp() if a.get("ends") else None
        except ValueError:
            ends = None
        try:
            onset = datetime.fromisoformat(a["onset"]).timestamp() if a.get("onset") else None
        except ValueError:
            onset = None
        # ended, or not in effect yet (a warning from midnight tonight)
        if spot not in (a.get("spots") or []) or (ends is not None and ends <= now) \
                or (onset is not None and onset > now):
            continue
        out.append({"event": a.get("event"), "warning": "warning" in (a.get("event") or "").lower(),
                    "headline": a.get("headline"), "what": a.get("what"),
                    "description": unwrap(a.get("description")), "shores": a.get("shores") or [],
                    "sent": stamp(a.get("sent")), "ends": hst(ends) if ends is not None else None,
                    "url": a.get("url")})
    return out


SWELL_STEP_H = 3  # hours between the swell chart's points


def swell_forecast(doc, now):
    """The north shore swell forecast from live/swell.json (live/swell-forecast,
    the PacIOOS wave model off Pauwela) from now on, or None when it's
    missing or more than two days old: {updated, big (ft), headsUp (null or
    {text, short, from, to, through, peak {t, hs, tp, dp}, pulses [{t, tp,
    dp, hs}]}), days [{day, hs, tp, dp}] (each Hawaiʻi day's biggest hour
    06:00–18:00), hours [{t, hs, tp, dp}] every SWELL_STEP_H hours plus the
    biggest hour and each day's hour}. Times
    are HST; hs ft, tp s, dp degrees from."""
    def ts(s):
        return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()
    try:
        if not doc or now - ts(doc["updated"]) > 2 * 86400:
            return None
        hours = [{**h, "ts": ts(h["t"])} for h in doc["hours"]]
    except (KeyError, TypeError, ValueError):
        return None
    # The apps need all three in every hour; the model can leave one out.
    hours = [h for h in hours if h["ts"] >= now - HOUR and all(h.get(k) is not None for k in ("hs", "tp", "dp"))]
    if not hours:
        return None
    pick = lambda h: {"t": hst(h["ts"]), "hs": h["hs"], "tp": h.get("tp"), "dp": h.get("dp")}
    days = {}
    for h in hours:
        local = datetime.fromtimestamp(h["ts"], HST)
        if 6 <= local.hour <= 18 and (local.date() not in days or h["hs"] > days[local.date()]["hs"]):
            days[local.date()] = h
    # The chart's highest point and each day row's hour go in off the steps
    # too, so the chart's peak label says what the heads-up and the rows say.
    keep = {id(h) for h in days.values()} | {id(max(hours, key=lambda h: h["hs"]))}
    up = doc.get("headsUp")
    try:
        if up and ts(up["to"]) > now:
            up = {"text": up["text"], "short": up["short"], "from": hst(ts(up["from"])), "to": hst(ts(up["to"])),
                  "through": bool(up.get("through")), "peak": {**up["peak"], "t": hst(ts(up["peak"]["t"]))},
                  "pulses": [{**p, "t": hst(ts(p["t"]))} for p in up.get("pulses") or []]}
        else:
            up = None
    except (KeyError, TypeError, ValueError, AttributeError):
        up = None  # a heads-up we can't read: the chart without it, every other file as usual
    point = doc.get("point") or {}
    return {"updated": hst(ts(doc["updated"])), "big": doc.get("big"), "headsUp": up,
            "where": point.get("name"), "model": doc.get("model"),
            "days": [{"day": d.isoformat(), **{k: h.get(k) for k in ("hs", "tp", "dp")}} for d, h in sorted(days.items())],
            "hours": [pick(h) for h in hours
                      if datetime.fromtimestamp(h["ts"], HST).hour % SWELL_STEP_H == 0 or id(h) in keep]}


def build(recent, extra, rating, forecasts, now, buoys=None, tides=None, motion=None, cams=None, counts=None,
          alerts=None, swell=None, swell_buoys=None):
    """{key: object} for every watch file. recent is Weather.recent(),
    extra Weather.extra, rating Weather.rating, forecasts {site: rows},
    buoys {site: (swell rows, partition rows, spectrum rows)}, tides {station: extremes},
    motion and cams Weather.motion and Weather.cams, counts {spot:
    {runs: [...]}} (dwp-api GET /public/runs) for today's runs, alerts live/alerts.json's alerts,
    swell live/swell.json, swell_buoys live/swell-buoys.json."""
    buoys, tides, motion, cams, counts = buoys or {}, tides or {}, motion or {}, cams or {}, counts or {}
    files, summary = {}, {"updated": hst(now), "spots": {}}
    for spot, s in SPOTS.items():
        stations = [st for st in (_station(site, recent.get(site), (extra.get(site) or {}).get("label"), now)
                                  for site in s["stations"]) if st]
        lead = recent.get(s["stations"][0]) or []
        obj = {"spot": spot, "label": s["label"], "updated": hst(now), "stations": stations,
               "rating": _rating(rating, s["rating"]), "forecast": None}
        rows = blend_rows(s["forecast"], forecasts)
        if rows:
            obj["forecast"] = forecast(s["forecast"], rows, lead, now, s["at"])
        # The other stations' own forecasts (Kanaha), for the phones' wind page.
        if s.get("stationForecasts"):
            obj["stationForecasts"] = {
                site: forecast(site, rows, recent.get(site) or [], now, s["at"])
                for site in s["stationForecasts"] if (rows := blend_rows(site, forecasts))}
        station, tide_spot, enough = s["tide"]
        obj["tide"] = tide(station, tide_spot, enough, tides[station], now) if tides.get(station) else None
        obj["buoys"] = [buoy(site, label, *buoys.get(site, ([], [], []))[:2], now) for site, label in s["buoys"]]
        if s.get("water"):
            obj["water"] = water(s["water"], motion.get(s["water"]), cams.get(s["water"]))
        obj["counts"] = counts.get(spot) or {"runs": []}
        obj["alerts"] = surf_alerts(alerts, spot, now)
        if s.get("swell"):
            obj["swell"] = swell_forecast(swell, now)
        files[f"live/watch/{spot}.json"] = obj
        first = stations[0] if stations and stations[0]["site"] == s["stations"][0] else None
        summary["spots"][spot] = {
            "label": s["label"],
            "now": first and {k: first[k] for k in ("stamp", "avg", "gust", "dir", "class")},
            "rating": obj["rating"],
            "alerts": [a["event"] for a in obj["alerts"]],
            "swell": ((obj.get("swell") or {}).get("headsUp") or {}).get("short"),
        }
    summary["pick"] = pick({spot: files[f"live/watch/{spot}.json"]["forecast"] for spot in SPOTS}, now,
                           {spot: files[f"live/watch/{spot}.json"]["alerts"] for spot in SPOTS})
    summary["best"] = next((k for k, v in summary["spots"].items() if v["rating"] and v["rating"]["best"]), None)
    files["live/watch/summary.json"] = summary
    files["live/watch/buoys.json"] = {
        "updated": hst(now),
        "buoys": [buoy_detail(site, label, where, *buoys.get(site, ([], [], [])), now, at=(lat, lon),
                              forecast=buoy_forecast(site, swell, swell_buoys, now))
                  for site, label, where, lat, lon in BUOYS]}
    return files


def forecast_days(now, back=0, ahead=FORECAST_DAYS):
    """Hawaii days around today, as 'YYYY-MM-DD': back days before through ahead after."""
    today = _hst_day(now)
    return [(today + timedelta(days=i)).isoformat() for i in range(-back, ahead + 1)]


def _selftest():
    assert wind_class("kihei", 18, 340) == "magic"
    assert wind_class("kihei", 18, 5) == "good"
    assert wind_class("kihei", 10, 340) == "light"
    assert wind_class("kihei", 18, 90) == "nogo"
    assert wind_class("wailea", 18, 90) is None
    rise, sunset = sun_times(date(2026, 11, 30), 20.785, -156.466)
    assert datetime.fromtimestamp(sunset, HST).strftime("%H") == "17"
    assert _ts("2026-11-30 00:00:00-10") == datetime(2026, 11, 30, tzinfo=HST).timestamp()


if __name__ == "__main__":
    _selftest()
    print("ok")
