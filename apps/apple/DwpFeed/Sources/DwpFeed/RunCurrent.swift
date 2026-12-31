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
}
