import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Fetches the watch files from the CDN in front of the bucket, and keeps
/// the last good copy of each on disk so a fresh start (app or complication)
/// has something to show at once, with its age, while it fetches.
public struct FeedClient: Sendable {
    public static let defaultBase = URL(string: "https://d2qwe1xndvncw9.cloudfront.net/live/watch/")!
    /// Short, so a server that's down costs a few seconds, not a stuck screen.
    public static let timeout: TimeInterval = 4

    public var base: URL
    public var session: URLSession
    /// Where the last good files go; nil keeps nothing.
    public var cacheDir: URL?

    public static var defaultCacheDir: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("feed", isDirectory: true)
    }

    public init(base: URL = FeedClient.defaultBase, session: URLSession = .shared,
                cacheDir: URL? = FeedClient.defaultCacheDir) {
        self.base = base
        self.session = session
        self.cacheDir = cacheDir
    }

    public func spot(_ spot: Spot) async throws -> SpotFeed {
        try await get("\(spot.rawValue).json")
    }

    public func summary() async throws -> Summary {
        try await get("summary.json")
    }

    /// The last good copy on disk, however old (the views show its age).
    public func cachedSpot(_ spot: Spot) -> SpotFeed? { cached("\(spot.rawValue).json") }

    public func cachedSummary() -> Summary? { cached("summary.json") }

    func get<T: Decodable>(_ name: String) async throws -> T {
        var req = URLRequest(url: base.appendingPathComponent(name))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = Self.timeout
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw FeedError.status(http.statusCode)
        }
        let value = try JSONDecoder().decode(T.self, from: data)
        if let dir = cacheDir {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: dir.appendingPathComponent(name), options: .atomic)
        }
        return value
    }

    func cached<T: Decodable>(_ name: String) -> T? {
        guard let dir = cacheDir, let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

public enum FeedError: Error {
    case status(Int)
}

// MARK: - Times

public enum FeedTime {
    private static func iso() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }

    public static let hawaii = TimeZone(identifier: "Pacific/Honolulu")!

    /// A feed stamp ("2026-11-30T09:50:37-10:00") as a Date.
    public static func date(_ s: String) -> Date? { iso().date(from: s) }

    /// "14:00", Hawaii time, 24-hour.
    public static func clock(_ s: String) -> String {
        guard let d = date(s) else { return "" }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = hawaii
        let c = cal.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// When to fetch next: `every` from now between 05:30 and 19:30 Hawaii
    /// time, else 05:30 the next morning (nothing's polled or ridden at night).
    public static func nextFetch(after now: Date, every: TimeInterval) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = hawaii
        let soon = now.addingTimeInterval(every)
        let c = cal.dateComponents([.hour, .minute], from: soon)
        let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        if minutes >= 5 * 60 + 30 && minutes <= 19 * 60 + 30 { return soon }
        let start = cal.date(bySettingHour: 5, minute: 30, second: 0, of: soon) ?? soon
        return start > soon ? start : cal.date(byAdding: .day, value: 1, to: start) ?? soon
    }

    /// "Tue" for a "2026-12-01" day, or "Today".
    public static func weekday(_ day: String, now: Date = Date()) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = hawaii
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let d = cal.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
        else { return day }
        if cal.isDate(d, inSameDayAs: now) { return "Today" }
        return ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][cal.component(.weekday, from: d) - 1]
    }
}

// MARK: - Staleness

/// How fresh a reading is, by the same rule as the hub's "● live":
/// under 15 minutes is live, under an hour is stale (greyed), older is gone.
public enum Freshness: Sendable {
    case live, stale, gone

    public init(stamp: String, now: Date = Date()) {
        guard let d = FeedTime.date(stamp) else { self = .gone; return }
        let age = now.timeIntervalSince(d)
        self = age < 15 * 60 ? .live : age < 60 * 60 ? .stale : .gone
    }

    /// "just now", "4 min ago", "1 h 5 min ago".
    public static func ago(_ stamp: String, now: Date = Date()) -> String {
        guard let m = minutes(stamp, now: now) else { return "no time" }
        if m < 1 { return "just now" }
        if m < 60 { return "\(m) min ago" }
        return m % 60 == 0 ? "\(m / 60) h ago" : "\(m / 60) h \(m % 60) min ago"
    }

    /// "4 min ago · 11:38", the age and the reading's HST time.
    public static func agoAndClock(_ stamp: String, now: Date = Date()) -> String {
        "\(ago(stamp, now: now)) · \(FeedTime.clock(stamp))"
    }

    public static func minutes(_ stamp: String, now: Date = Date()) -> Int? {
        guard let d = FeedTime.date(stamp) else { return nil }
        return max(0, Int(now.timeIntervalSince(d) / 60))
    }
}

// MARK: - Directions

public enum Compass {
    static let points = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE",
                         "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]

    /// "NNE" for 22°.
    public static func name(_ deg: Int) -> String {
        points[Int((Double((deg % 360 + 360) % 360) / 22.5).rounded()) % 16]
    }

    /// An arrow for where the wind blows to (downwind), for inline text.
    public static func downwindArrow(_ deg: Int) -> String {
        let arrows = ["↓", "↙", "←", "↖", "↑", "↗", "→", "↘"]
        return arrows[Int((Double((deg % 360 + 360) % 360) / 45).rounded()) % 8]
    }
}
