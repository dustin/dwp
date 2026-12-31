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

    public func buoys() async throws -> BuoysFeed {
        try await get("buoys.json")
    }

    /// The last good copy on disk, however old (the views show its age).
    public func cachedSpot(_ spot: Spot) -> SpotFeed? { cached("\(spot.rawValue).json") }

    public func cachedSummary() -> Summary? { cached("summary.json") }

    public func cachedBuoys() -> BuoysFeed? { cached("buoys.json") }

    /// Asked conditionally (ETag) when there's a cached copy: an unchanged
    /// file costs a 304 and the cached copy is the answer.
    func get<T: Decodable>(_ name: String) async throws -> T {
        var req = URLRequest(url: base.appendingPathComponent(name))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = Self.timeout
        let file = cacheDir?.appendingPathComponent(name)
        let tagFile = cacheDir?.appendingPathComponent(name + ".etag")
        if let file, let tagFile, FileManager.default.fileExists(atPath: file.path),
           let tag = try? String(contentsOf: tagFile, encoding: .utf8), !tag.isEmpty {
            req.setValue(tag, forHTTPHeaderField: "If-None-Match")
        }
        let (data, resp) = try await session.data(for: req)
        let http = resp as? HTTPURLResponse
        if http?.statusCode == 304 {
            if let value: T = cached(name) { return value }
            // The cached copy is gone or unreadable: ask in full next time.
            if let tagFile { try? FileManager.default.removeItem(at: tagFile) }
            throw FeedError.status(304)
        }
        if let http, http.statusCode != 200 {
            throw FeedError.status(http.statusCode)
        }
        let value = try JSONDecoder().decode(T.self, from: data)
        if let dir = cacheDir, let file, let tagFile {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            if let tag = http?.value(forHTTPHeaderField: "ETag") {
                try? Data(tag.utf8).write(to: tagFile, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: tagFile)
            }
        }
        return value
    }

    func cached<T: Decodable>(_ name: String) -> T? {
        let t0 = Timing.now()
        guard let dir = cacheDir, let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        Timing.disk(base.appendingPathComponent(name).absoluteString, bytes: data.count, since: t0)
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

    public static let hawaiiCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = hawaii
        return c
    }()

    /// A feed stamp ("2026-11-30T09:50:37-10:00") as a Date. Parsed by hand:
    /// views read hundreds of stamps per draw, and a formatter per call made
    /// swiping between pages stutter on the watch.
    public static func date(_ s: String) -> Date? {
        fast(s) ?? iso().date(from: s)
    }

    /// YYYY-MM-DDTHH:MM:SS, optional .fraction, then Z or ±HH:MM.
    static func fast(_ s: String) -> Date? {
        let b = Array(s.utf8)
        guard b.count >= 20, b[4] == 45, b[7] == 45, b[10] == 84 || b[10] == 32, b[13] == 58, b[16] == 58 else {
            return nil
        }
        func num(_ i: Int, _ n: Int) -> Int? {
            var v = 0
            for k in i..<(i + n) {
                let c = b[k]
                guard c >= 48, c <= 57 else { return nil }
                v = v * 10 + Int(c - 48)
            }
            return v
        }
        guard let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2), let h = num(11, 2), let mi = num(14, 2),
              let se = num(17, 2), (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, se < 61 else { return nil }
        var i = 19
        var frac = 0.0
        if i < b.count, b[i] == 46 {
            i += 1
            var scale = 0.1
            while i < b.count, b[i] >= 48, b[i] <= 57 {
                frac += Double(b[i] - 48) * scale
                scale /= 10
                i += 1
            }
        }
        guard i < b.count else { return nil }
        var offset = 0
        if b[i] == 90 {  // Z
            guard i + 1 == b.count else { return nil }
        } else if b[i] == 43 || b[i] == 45, i + 6 == b.count, b[i + 3] == 58,
                  let oh = num(i + 1, 2), let om = num(i + 4, 2) {
            offset = (oh * 60 + om) * 60 * (b[i] == 45 ? -1 : 1)
        } else {
            return nil
        }
        // Days from 1970-01-01 (Howard Hinnant's days_from_civil).
        let yy = mo <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        let t = Double(days * 86_400 + h * 3600 + mi * 60 + se - offset) + frac
        return Date(timeIntervalSince1970: t)
    }

    /// "14:00", Hawaii time, 24-hour. A stamp already in Hawaii time is
    /// read straight off the string.
    public static func clock(_ s: String) -> String {
        // the person's 12-hour clock (dwp #255)
        if Units.current.clock == "12" { return date(s).map { Units.current.clock($0.timeIntervalSince1970) } ?? "" }
        if s.hasSuffix("-10:00"), s.utf8.count >= 16, fast(s) != nil {
            let u = Array(s.utf8)
            return String(decoding: u[11..<16], as: UTF8.self)
        }
        guard let d = date(s) else { return "" }
        let c = hawaiiCalendar.dateComponents([.hour, .minute], from: d)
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
