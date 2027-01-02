import Foundation

/// A run's ocean current (dwp #241): publish's current.csv beside its track,
/// one row per moving minute with the modeled current along the way the
/// rider went (+ with, - against) and across it, in knots, and whether it
/// came from the settled hindcast. Only runs off Kīhei and the north shore
/// have one. Mirrors web/lib/components/current.js and RunCurrent.kt.
public struct RunCurrent: Equatable, Sendable {
    public static let slackKn = 0.2

    public var alongKn: Double
    public var crossKn: Double
    public var minutes: Int
    public var final: Bool

    /// "with", "against" or "slack" (under slackKn either way), as the web labels it.
    public var label: String {
        alongKn >= Self.slackKn ? "with" : alongKn <= -Self.slackKn ? "against" : "slack"
    }

    /// The Conditions line: "Against 0.4 kn · 0.3 kn across", "Slack (+0.1 kn) · 0.4 kn across".
    public var text: String {
        let head: String
        switch label {
        case "with": head = "With \(Self.kn(alongKn))"
        case "against": head = "Against \(Self.kn(alongKn))"
        default: head = "Slack (\(Self.signed(alongKn)) kn)"
        }
        return "\(head) · \(Self.kn(crossKn)) across" + (final ? "" : " · forecast")
    }

    static func kn(_ v: Double) -> String { String(format: "%.1f kn", abs(v)) }
    static func signed(_ v: Double) -> String {
        abs(v) < 0.05 ? "0.0" : (v > 0 ? "+" : "−") + String(format: "%.1f", abs(v))
    }

    /// current.csv's rows averaged, or nil when it has none.
    public static func from(csv: String) -> RunCurrent? {
        let lines = csv.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 2 else { return nil }
        let head = lines[0].split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let a = head.firstIndex(of: "along_kn"), let c = head.firstIndex(of: "cross_kn") else { return nil }
        let h = head.firstIndex(of: "hind")
        var along = [Double](), cross = [Double](), hind = true
        for l in lines.dropFirst() {
            let f = l.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard a < f.count, let v = Double(f[a]) else { continue }
            along.append(v)
            cross.append(c < f.count ? Double(f[c]) ?? 0 : 0)
            if let h, !(h < f.count && f[h] == "true") { hind = false }
        }
        guard !along.isEmpty else { return nil }
        return RunCurrent(alongKn: along.reduce(0, +) / Double(along.count),
                          crossKn: cross.reduce(0, +) / Double(cross.count),
                          minutes: along.count, final: hind)
    }

    /// One moving minute (dwp #257): the current along and across the way the
    /// rider went, and the current itself in knots toward east (u) and north (v).
    public struct Minute: Equatable, Sendable {
        /// Epoch seconds.
        public var t: Double
        public var alongKn: Double
        public var crossKn: Double
        public var uKn: Double
        public var vKn: Double
        public var hind: Bool

        public var speedKn: Double { (uKn * uKn + vKn * vKn).squareRoot() }
        /// Degrees clockwise from north that the water moves toward.
        public var towardDeg: Double {
            (atan2(uKn, vKn) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        }
        public var label: String {
            alongKn >= RunCurrent.slackKn ? "with" : alongKn <= -RunCurrent.slackKn ? "against" : "slack"
        }
        /// The full-screen map's readout: "Current against 0.6 kn", "Current across 0.5 kn", "Current slack".
        public var text: String {
            switch label {
            case "with": "Current with \(RunCurrent.kn(alongKn))"
            case "against": "Current against \(RunCurrent.kn(alongKn))"
            default: crossKn >= RunCurrent.slackKn ? "Current across \(RunCurrent.kn(crossKn))" : "Current slack"
            }
        }
    }

    /// current.csv's minutes with the current's own direction (u/v), for the
    /// full-screen map's Current arrows; files from before u/v have none.
    public static func minutes(csv: String) -> [Minute] {
        let lines = csv.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard lines.count >= 2 else { return [] }
        let head = lines[0].split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let ti = head.firstIndex(of: "ts"), let a = head.firstIndex(of: "along_kn"),
              let u = head.firstIndex(of: "u_kn"), let v = head.firstIndex(of: "v_kn") else { return [] }
        let c = head.firstIndex(of: "cross_kn")
        let h = head.firstIndex(of: "hind")
        var out = [Minute]()
        for l in lines.dropFirst() {
            let f = l.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard [ti, a, u, v].allSatisfy({ $0 < f.count }), let t = epoch(f[ti]), let al = Double(f[a]),
                  let uk = Double(f[u]), let vk = Double(f[v]) else { continue }
            out.append(Minute(t: t, alongKn: al, crossKn: c.flatMap { $0 < f.count ? Double(f[$0]) : nil } ?? 0,
                              uKn: uk, vKn: vk, hind: h.map { $0 < f.count && f[$0] == "true" } ?? true))
        }
        return out.sorted { $0.t < $1.t }
    }

    /// The minute holding epoch second t, if there's one.
    public static func at(_ t: Double, in minutes: [Minute]) -> Minute? {
        let key = (t / 60).rounded(.down)
        return minutes.first { ($0.t / 60).rounded(.down) == key }
    }

    /// DuckDB's "2026-12-24 23:37:11.999+00" as epoch seconds.
    static func epoch(_ s: String) -> Double? {
        let s = s.trimmingCharacters(in: .whitespaces)
        let parts = s.split(whereSeparator: { $0 == " " || $0 == "T" })
        guard parts.count == 2 else { return nil }
        let d = parts[0].split(separator: "-").compactMap { Int($0) }
        var rest = String(parts[1])
        var offset = 0
        if let i = rest.lastIndex(where: { $0 == "+" || $0 == "-" }) {
            let o = rest[rest.index(after: i)...].split(separator: ":").compactMap { Int($0) }
            guard let oh = o.first else { return nil }
            offset = (oh * 3600 + (o.count > 1 ? o[1] * 60 : 0)) * (rest[i] == "-" ? -1 : 1)
            rest = String(rest[..<i])
        }
        let tm = rest.split(separator: ":")
        guard d.count == 3, tm.count == 3, let hh = Int(tm[0]), let mm = Int(tm[1]), let ss = Double(tm[2]) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        guard let day = cal.date(from: DateComponents(year: d[0], month: d[1], day: d[2])) else { return nil }
        return day.timeIntervalSince1970 + Double(hh * 3600 + mm * 60) + ss - Double(offset)
    }
}
