import Foundation

// The conditions pages' cams, wind history and tides on the phone (dwp
// #109): the same files the site reads (cam_motion and cam_images per day,
// the wind stations' days, NOAA's highs and lows), and the site's rules
// for reading them (tides.js, wind-quality.json). Mirrors
// apps/android/shared/.../feed/CamsWindTides.kt.

/** Where the cams', wind and NOAA files are. */
public enum ConditionsFiles {
    /** The CDN's root: cam_motion/, cam_images/ and the images (their keys). */
    public static let root = URL(string: "https://d2qwe1xndvncw9.cloudfront.net/")!
    /** wind-quality.json, the good-wind ranges, read where Node-RED reads it so there's one copy. */
    public static let windQuality = URL(string: "https://raw.githubusercontent.com/dustin/dwp/main/web/lib/data/wind-quality.json")!

    public static func camMotion(_ site: String, _ day: String) -> String { "cam_motion/site=\(site)/day=\(day)/data.csv" }
    public static func camImages(_ site: String, _ day: String) -> String { "cam_images/site=\(site)/day=\(day)/data.csv" }
}

/** A cam on a spot's page, as the site's pages list them (kihei.md, maliko.md). */
public struct CamSite: Sendable, Equatable, Identifiable {
    public var site: String
    public var name: String
    /// Which image to show: "flow" (motion arrows) for the motion cams, a crop for the panorama.
    public var kinds: [String]
    /// Where dx < 0 and > 0 go; nil for pictures only.
    public var left: String?
    public var right: String?
    /// Known ranges of dx and what they mean for a run (Wailea only); empty elsewhere.
    public var bands: [CamBand] = []
    /// The cam's own live page, as the site's pages link it (kihei.md, maliko.md).
    public var url: String? = nil
    public var id: String { site }

    static let downCoast = ("toward Mākena", "toward Kīhei")

    /// The cam a spot's Cams page opens on (Wailea for Kīhei: it shows the finish).
    public static func preferred(_ spot: Spot) -> String {
        switch spot {
        case .kihei: return "wailea"
        case .maliko: return "kahului_harbor"
        }
    }

    public static func of(_ spot: Spot) -> [CamSite] {
        switch spot {
        case .kihei: return [
            CamSite(site: "ulua", name: "Ulua", kinds: ["flow", "frame"], left: downCoast.0, right: downCoast.1, url: "https://www.ozolio.com/explore/GQRS00000091"),
            CamSite(site: "wailea", name: "Wailea", kinds: ["flow", "frame"], left: downCoast.0, right: downCoast.1, bands: CamBand.wailea, url: "https://www.grandwailea.com/grand-wailea-maui-webcam"),
            CamSite(site: "poolenalena", name: "Poʻolenalena", kinds: ["flow", "frame"], left: "offshore", right: "inshore", url: "https://makenasurf.org/makena-surf-beach-camera/"),
            CamSite(site: "wailea_pano", name: "Hillside", kinds: ["kihei", "wailea", "makena"], url: "https://alertwest.live/cam-console/15812"),
        ]
        case .maliko: return [
            CamSite(site: "kahului_harbor", name: "Kahului Harbor", kinds: ["flow", "frame"], left: "left", right: "right", url: "https://www.surfline.com/surf-report/kahului-harbor/5842041f4e65fad6a7708de6"),
        ]
        }
    }
}

/** A range of a cam's dx (px/s) and what it means for a run. */
public struct CamBand: Sendable, Equatable, Identifiable {
    /// dx from `lo` (exclusive) to `hi` (inclusive); infinite at the ends.
    public var lo: Double
    public var hi: Double
    public var label: String
    /// "#rrggbb".
    public var color: String
    /// How strongly to tint the chart behind it.
    public var opacity: Double
    public var id: String { label }

    public func contains(_ dx: Double) -> Bool { dx > lo && dx <= hi }

    /// The run rating's Wailea cam thresholds (live/rating finish(): CARRY_DX, LIVE_DX, LEFT_DX, STRONG_DX, UP_DX).
    /// Mirrors CamBand.WAILEA (Android) and WAILEA_BANDS (web/hub/kihei.md).
    public static let wailea: [CamBand] = [
        CamBand(lo: -.infinity, hi: -6, label: "Carries strongly", color: "#15803d", opacity: 0.35),
        CamBand(lo: -6, hi: -2, label: "Carries", color: "#22c55e", opacity: 0.25),
        CamBand(lo: -2, hi: -1.5, label: "Carries if Wailea has wind", color: "#86efac", opacity: 0.3),
        CamBand(lo: -1.5, hi: -1, label: "Doubtful", color: "#facc15", opacity: 0.25),
        CamBand(lo: -1, hi: 0, label: "Dies", color: "#9ca3af", opacity: 0.12),
        CamBand(lo: 0, hi: .infinity, label: "Opposed (up the coast)", color: "#ef4444", opacity: 0.1),
    ]
}

/** One moment of a cam: its pictures (kind → URL) and, for a motion cam, the water's reading. */
public struct CamShot: Sendable, Equatable, Identifiable {
    public var t: Double
    public var images: [String: URL]
    /// px/s, < 0 toward `left`; nil when it wasn't measured.
    public var dx: Double?
    /// The share of the moving water going the way dx says.
    public var share: Double?
    public var whitecaps: Int?
    /// Why it wasn't measured (too dark, too light), if it wasn't.
    public var skipped: String?
    public var id: Double { t }

    /// A day's cam_motion (may be empty, for pictures only) and cam_images, oldest first.
    public static func day(motion: String, images: String) -> [CamShot] {
        var shots: [Double: CamShot] = [:]
        let mrows = CSV.parse(motion)
        if let head = mrows.first {
            let col = Columns(head)
            for row in mrows.dropFirst() {
                guard let ts = col.text(row, "ts"), let t = StationWind.epoch(ts) else { continue }
                let dx = col.num(row, "dx")
                let share = dx.flatMap { col.num(row, $0 < 0 ? "left" : "right") }
                shots[t] = CamShot(t: t, images: [:], dx: col.text(row, "skipped") == nil ? dx : nil, share: share,
                                   whitecaps: col.num(row, "whitecaps").map { Int($0) }, skipped: col.text(row, "skipped"))
            }
        }
        let irows = CSV.parse(images)
        if let head = irows.first {
            let col = Columns(head)
            for row in irows.dropFirst() {
                guard let ts = col.text(row, "ts"), let t = StationWind.epoch(ts), let kind = col.text(row, "kind"),
                      let key = col.text(row, "key") else { continue }
                shots[t, default: CamShot(t: t, images: [:])].images[kind] = ConditionsFiles.root.appendingPathComponent(key)
            }
        }
        return shots.values.sorted { $0.t < $1.t }
    }
}

/** wind-quality.json: each station's good-wind ranges (degrees, clockwise, inclusive) and floor (kn). */
public struct WindQuality: Sendable, Equatable {
    public struct Range: Sendable, Equatable {
        public var from: Double
        public var to: Double
        public var cls: String
    }

    public struct Station: Sendable, Equatable {
        public var floor: Double?
        public var ranges: [Range]
    }

    public var colors: [String: String]
    public var stations: [String: Station]

    public static func from(json: Data) -> WindQuality? {
        guard let o = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let st = o["stations"] as? [String: Any] else { return nil }
        let classes = o["classes"] as? [String: [String: Any]] ?? [:]
        return WindQuality(
            colors: classes.compactMapValues { $0["color"] as? String },
            stations: st.compactMapValues { v in
                guard let s = v as? [String: Any] else { return nil }
                return Station(floor: (s["floor"] as? NSNumber)?.doubleValue,
                               ranges: (s["ranges"] as? [[String: Any]] ?? []).compactMap { r in
                                   guard let f = (r["from"] as? NSNumber)?.doubleValue, let t = (r["to"] as? NSNumber)?.doubleValue,
                                         let c = r["class"] as? String else { return nil }
                                   return Range(from: f, to: t, cls: c)
                               })
            })
    }

    /// The class of a direction at a station: the first range holding it (wrapping through north), else "nogo".
    public func cls(_ site: String, dir: Double) -> String? {
        guard let s = stations[site] else { return nil }
        let d = (dir.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        for r in s.ranges where r.from <= r.to ? (d >= r.from && d <= r.to) : (d >= r.from || d <= r.to) {
            return r.cls
        }
        return "nogo"
    }
}

/** The wind history page's stations and how far back it looks. */
public enum WindHistory {
    public enum Span: String, CaseIterable, Sendable {
        case sixHours = "6 h", today = "Today", threeDays = "3 days"
    }

    /// A station's newest reading older than this (s) no longer shows as current.
    public static let staleAfter: Double = 15 * 60

    /// How old a reading is, for people: "8 min", "1 h 21 min", "3 h".
    public static func age(_ seconds: Double) -> String {
        let m = max(0, Int((seconds / 60).rounded(.down)))
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    /// Epoch s as an HST 24-hour clock, "09:26" (Hawaii has no DST).
    public static func clock(_ t: Double) -> String {
        let m = Int(((t - 10 * 3600).truncatingRemainder(dividingBy: 86400) + 86400).truncatingRemainder(dividingBy: 86400) / 60)
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    /// (site, name) for a spot's page, top of the run first.
    public static func stations(_ spot: Spot) -> [(site: String, name: String)] {
        switch spot {
        case .kihei: return [("kihei", "Kīhei station"), ("wailea", "Wailea")]
        case .maliko: return [("hookipa", "Hoʻokipa"), ("kanaha", "Kanaha")]
        }
    }

    /// The window (epoch s) and the HST days it covers, oldest first.
    public static func window(_ span: Span, now: Double) -> (from: Double, to: Double, days: [String]) {
        let cal = FeedTime.hawaiiCalendar
        let midnight = cal.startOfDay(for: Date(timeIntervalSince1970: now)).timeIntervalSince1970
        let from: Double
        switch span {
        case .sixHours: from = now - 6 * 3600
        case .today: from = midnight
        case .threeDays: from = cal.date(byAdding: .day, value: -2, to: Date(timeIntervalSince1970: midnight))!.timeIntervalSince1970
        }
        var days: [String] = []
        var d = from
        while d <= now {
            let k = StationWind.day(d)
            if days.last != k { days.append(k) }
            d += 3600
        }
        let last = StationWind.day(now)
        if days.last != last { days.append(last) }
        return (from, now, days)
    }

    /// One forecast hour on the wind page (epoch s).
    public struct ForecastPoint: Sendable, Equatable {
        public var t: Double
        public var avg: Double
        public var dir: Double
        public var cls: WindClass?
    }

    /// Where the window ends with the forecast shown: 6 h ahead for 6 h,
    /// sunset (and a half hour) for Today, the end of the third day ahead for
    /// 3 days. Never before now.
    public static func ahead(_ span: Span, now: Double, sunset: Double?) -> Double {
        let cal = FeedTime.hawaiiCalendar
        switch span {
        case .sixHours: return now + 6 * 3600
        case .today: return max(now, (sunset ?? now) + 1800)
        case .threeDays:
            let midnight = cal.startOfDay(for: Date(timeIntervalSince1970: now))
            return cal.date(byAdding: .day, value: 4, to: midnight)!.timeIntervalSince1970
        }
    }

    /// The forecast's hours (today's and the coming days', daylight only)
    /// after now and up to `to`, oldest first.
    public static func forecastPoints(_ fc: Forecast?, now: Double, to: Double) -> [ForecastPoint] {
        guard let fc else { return [] }
        let hours = fc.hours + (fc.days ?? []).flatMap(\.hours)
        var seen = Set<Double>()
        return hours.compactMap { h -> ForecastPoint? in
            guard let t = FeedTime.date(h.ts)?.timeIntervalSince1970, t >= now - 1800, t <= to, seen.insert(t).inserted else { return nil }
            return ForecastPoint(t: t, avg: h.avg, dir: Double(h.dir), cls: h.windClass)
        }.sorted { $0.t < $1.t }
    }

    /// Runs of forecast hours with no night gap inside, each drawn as its own line.
    public static func segments(_ ps: [ForecastPoint]) -> [[ForecastPoint]] {
        var out: [[ForecastPoint]] = []
        for p in ps {
            if let last = out.last?.last, p.t - last.t <= 1.5 * 3600 { out[out.count - 1].append(p) } else { out.append([p]) }
        }
        return out
    }

    /// One arrow slot every `every` hours across the window: the station's
    /// reading up to now, the forecast after, nil where there's neither (so
    /// slots stay evenly spaced in time).
    public struct Arrow: Sendable, Equatable {
        public var t: Double
        public var dir: Double
        /// The forecast's class; nil for a reading (the page classes it).
        public var cls: WindClass?
        public var forecast: Bool
    }

    public static func arrows(_ rs: [WindReading], _ fc: [ForecastPoint], from: Double, to: Double, now: Double, every: Int) -> [Arrow?] {
        var out: [Arrow?] = []
        var h = (from / 3600).rounded(.up) * 3600
        while h <= to {
            if h <= now {
                out.append(StationWind.at(h, in: rs).flatMap { r in r.wdir.map { Arrow(t: h, dir: $0, cls: nil, forecast: false) } })
            } else {
                out.append(fc.first { abs($0.t - h) < 1800 }.map { Arrow(t: h, dir: $0.dir, cls: $0.cls, forecast: true) })
            }
            h += Double(every) * 3600
        }
        return out
    }

    /// One reading an hour (the nearest to each hour mark) for the direction arrows.
    public static func hourly(_ rs: [WindReading], from: Double, to: Double) -> [WindReading] {
        var out: [WindReading] = []
        var h = (from / 3600).rounded(.up) * 3600
        while h <= to {
            if let r = StationWind.at(h, in: rs), r.wdir != nil { out.append(WindReading(t: h, wavg: r.wavg, wgust: r.wgust, wlull: r.wlull, wdir: r.wdir)) }
            h += 3600
        }
        return out
    }
}

/** A tides page spot and NOAA station, as tides.js has them (testcases/tide-curve.json checks they match). */
public struct TideSpot: Sendable, Equatable, Identifiable {
    public var name: String
    public var region: String
    public var station: String
    public var enough: Double?
    public var id: String { name }

    public static let stations: [String: (id: String, name: String)] = [
        "kahului": ("1615680", "Kahului Harbor"),
        "kihei": ("TPT2797", "Kīhei (Maʻalaea Bay)"),
        "lahaina": ("TPT2799", "Lahaina"),
    ]

    public static let all: [TideSpot] = [
        TideSpot(name: "Kaipukaihina", region: "Kīhei", station: "kihei", enough: 1.5),
        TideSpot(name: "Maʻalaea", region: "Kīhei", station: "kihei", enough: nil),
        TideSpot(name: "Ukumehame", region: "West Side", station: "kihei", enough: 1.2),
        TideSpot(name: "Guardrails", region: "West Side", station: "lahaina", enough: 1.0),
        TideSpot(name: "Kaʻa", region: "North Shore", station: "kahului", enough: nil),
    ]

    /// NOAA's highs and lows for a station over HST days [from, to] plus a day either side, in GMT.
    public static func noaaURL(station: String, from: Date, to: Date) -> URL? {
        guard let id = stations[station]?.id else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd"
        var c = URLComponents(string: "https://api.tidesandcurrents.noaa.gov/api/prod/datagetter")!
        c.queryItems = [
            URLQueryItem(name: "product", value: "predictions"), URLQueryItem(name: "station", value: id),
            URLQueryItem(name: "begin_date", value: f.string(from: from.addingTimeInterval(-86400))),
            URLQueryItem(name: "end_date", value: f.string(from: to.addingTimeInterval(86400))),
            URLQueryItem(name: "datum", value: "MLLW"), URLQueryItem(name: "units", value: "english"),
            URLQueryItem(name: "time_zone", value: "gmt"), URLQueryItem(name: "interval", value: "hilo"),
            URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "application", value: "dwp"),
        ]
        return c.url
    }
}

/** A high or low: epoch seconds, ft above MLLW. */
public struct TideTurn: Sendable, Equatable {
    public var t: Double
    public var ft: Double
    public var high: Bool

    public init(t: Double, ft: Double, high: Bool) {
        self.t = t
        self.ft = ft
        self.high = high
    }

    /// NOAA's JSON ({"predictions": [{"t": "2026-12-22 03:12", "v": "1.234", "type": "H"}]}), times in GMT.
    public static func noaa(_ data: Data) -> [TideTurn] {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let ps = o["predictions"] as? [[String: Any]] else { return [] }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return ps.compactMap { p in
            guard let ts = p["t"] as? String, let d = f.date(from: ts), let v = (p["v"] as? String).flatMap(Double.init) else { return nil }
            return TideTurn(t: d.timeIntervalSince1970, ft: v, high: p["type"] as? String == "H")
        }
    }
}

/** The tide between NOAA's turns, as web/lib/components/tides.js reads it. */
public enum TideCurve {
    /// Height at t on NOAA's half-cosine between the turns either side; nil outside them.
    public static func height(_ turns: [TideTurn], at t: Double) -> Double? {
        guard let i = turns.firstIndex(where: { $0.t > t }), i > 0 else { return nil }
        let a = turns[i - 1], b = turns[i]
        let f = (t - a.t) / (b.t - a.t)
        return a.ft + (b.ft - a.ft) * (1 - cos(Double.pi * f)) / 2
    }

    /// When the curve crosses level, and whether it's rising then.
    public static func crossings(_ turns: [TideTurn], level: Double) -> [(t: Double, rising: Bool)] {
        zip(turns, turns.dropFirst()).compactMap { a, b in
            guard (level - a.ft) * (level - b.ft) < 0 else { return nil }
            let f = acos(1 - 2 * (level - a.ft) / (b.ft - a.ft)) / Double.pi
            return (a.t + f * (b.t - a.t), b.ft > a.ft)
        }
    }

    /// Spans at or above level, clipped to [from, to].
    public static func enoughSpans(_ turns: [TideTurn], level: Double, from: Double, to: Double) -> [(from: Double, to: Double)] {
        var spans: [(from: Double, to: Double)] = []
        var start: Double? = (height(turns, at: from) ?? -.infinity) >= level ? from : nil
        for x in crossings(turns, level: level) {
            if x.rising { start = x.t } else if let s = start { spans.append((s, x.t)); start = nil }
        }
        if let s = start { spans.append((s, to)) }
        return spans.filter { $0.to > from && $0.from < to }.map { (max($0.from, from), min($0.to, to)) }
    }
}
