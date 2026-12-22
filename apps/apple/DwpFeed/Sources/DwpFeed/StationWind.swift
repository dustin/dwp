import Foundation

/// The wind station's readings for a run's day (published
/// wind/site=SITE/day=YYYY-MM-DD/data.csv) and the wind at any moment of
/// the run, interpolated between the readings either side of it. Mirrors
/// web/lib/components/wind-at.js (dwp #115): speeds linearly, direction the
/// short way round, nothing across a gap in the record.
public struct WindReading: Sendable, Equatable {
    /// Epoch seconds.
    public var t: Double
    /// Knots.
    public var wavg: Double?
    public var wgust: Double?
    public var wlull: Double?
    /// Degrees the wind comes from.
    public var wdir: Double?
    /// Interpolated, or held from further than `StationWind.heldExact`,
    /// rather than read: a readout marks it with ≈.
    public var approx: Bool

    public init(t: Double, wavg: Double?, wgust: Double?, wlull: Double?, wdir: Double?, approx: Bool = false) {
        self.t = t
        self.wavg = wavg
        self.wgust = wgust
        self.wlull = wlull
        self.wdir = wdir
        self.approx = approx
    }

    /// "19g27 kn 356°", nil without speeds.
    public var short: String? {
        guard let a = wavg, let g = wgust else { return nil }
        let d = wdir.map { " \(Int($0.rounded()) % 360)°" } ?? ""
        return String(format: "%.0fg%.0f kn", a, g) + d
    }
}

public enum StationWind {
    /// A reading further than this from the moment asked about is a hole
    /// in the record, not a reading.
    public static let maxGap = 30.0 * 60
    /// Holding the nearest reading past either end is "read", not ≈, while
    /// it's about one reporting interval old.
    public static let heldExact = 5.0 * 60

    /// The station for a run's region (data.js fetchWind), nil where there is none.
    public static func site(region: String) -> String? {
        switch region {
        case "Kihei": return "kihei"
        case "Maui North Shore": return "hookipa"
        default: return nil
        }
    }

    /// The file's path under wind/, for SiteFiles(base: SiteFiles.windBase).
    public static func path(site: String, day: String) -> String { "site=\(site)/day=\(day)/data.csv" }

    /// The HST day a run starting at `t` is filed under.
    public static func day(_ t: Double) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Pacific/Honolulu")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    private static let tsFormats = ["yyyy-MM-dd HH:mm:ss.SSSX", "yyyy-MM-dd HH:mm:ssX", "yyyy-MM-dd HH:mm:ss.SSSXXX", "yyyy-MM-dd HH:mm:ssXXX"].map { p in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = p
        return f
    }

    /// A published timestamp like "2026-12-21 00:04:10.035-10", as epoch seconds.
    public static func epoch(_ ts: String) -> Double? {
        tsFormats.lazy.compactMap { $0.date(from: ts) }.first?.timeIntervalSince1970
    }

    /// The day's readings in time order: ts like "2026-12-21 00:04:10.035-10".
    public static func from(csv: String) -> [WindReading] {
        let rows = CSV.parse(csv)
        guard let head = rows.first else { return [] }
        let col = Columns(head)
        var out: [WindReading] = []
        for row in rows.dropFirst() {
            guard let ts = col.text(row, "ts"), let t = epoch(ts) else { continue }
            out.append(WindReading(t: t, wavg: col.num(row, "wavg"), wgust: col.num(row, "wgust"),
                                   wlull: col.num(row, "wlull"), wdir: col.num(row, "wdir")))
        }
        return out.sorted { $0.t < $1.t }
    }

    /// The wind at `t` (epoch seconds), or nil with no reading near enough.
    public static func at(_ t: Double, in wind: [WindReading]) -> WindReading? {
        guard !wind.isEmpty, t.isFinite else { return nil }
        // The number of readings at or before t.
        var lo = 0, hi = wind.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if wind[mid].t <= t { lo = mid + 1 } else { hi = mid }
        }
        if lo == 0 || lo == wind.count {
            var a = wind[lo == 0 ? 0 : wind.count - 1]
            let away = abs(a.t - t)
            if away > maxGap { return nil }
            a.approx = away > heldExact
            return a
        }
        let a = wind[lo - 1], b = wind[lo]
        if b.t - a.t > maxGap { return nil }
        if t == a.t { return a }
        let f = (t - a.t) / (b.t - a.t)
        func num(_ x: Double?, _ y: Double?) -> Double? {
            guard let x, let y else { return nil }
            return x + (y - x) * f
        }
        var dir: Double?
        if let x = a.wdir, let y = b.wdir {
            let delta = ((y - x).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180
            dir = (x + delta * f + 360).truncatingRemainder(dividingBy: 360)
        }
        return WindReading(t: t, wavg: num(a.wavg, b.wavg), wgust: num(a.wgust, b.wgust), wlull: num(a.wlull, b.wlull),
                           wdir: dir, approx: true)
    }
}
