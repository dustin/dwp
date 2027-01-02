import Foundation

// The live/watch/*.json files that dwp's live-wind writes (live/watch_feed.py).
// Times are HST ISO 8601 strings with their offset, speeds kn, directions
// degrees the wind comes from, ratings out of 10.

/// A watch spot: a file of its own under live/watch/.
public enum Spot: String, CaseIterable, Codable, Identifiable, Sendable {
    case kihei, maliko

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .kihei: return "Kīhei"
        case .maliko: return "Maliko"
        }
    }

    /// Three letters, for small complications.
    public var short: String {
        switch self {
        case .kihei: return "KĪH"
        case .maliko: return "MAL"
        }
    }
}

/// The good-wind class from web/lib/data/wind-quality.json.
public enum WindClass: String, Codable, Sendable {
    case magic, good, hard, light, nogo

    public var label: String {
        switch self {
        case .magic: return "magic"
        case .good: return "good"
        case .hard: return "harder"
        case .light: return "too light"
        case .nogo: return "no go"
        }
    }

    public var rideable: Bool { self == .magic || self == .good || self == .hard }
}

public struct SpotFeed: Codable, Sendable {
    public var spot: Spot
    public var label: String
    public var updated: String
    public var stations: [Station]
    public var rating: Rating?
    public var forecast: Forecast?
    public var tide: TideInfo?
    public var buoys: [Buoy]?
    /// Kīhei: the Wailea cam's water motion and vision read.
    public var water: Water?
    /// Who's going, went and how it was, for today's runs (Runs.swift).
    public var counts: Counts?
    /// NWS surf alerts in force for this spot (none in older feeds).
    public var alerts: [SurfAlert]?
    /// Maliko: the wave model's swell forecast off Pauwela (none in older feeds).
    public var swell: SwellForecast?
    /// Maliko: the other stations' own forecasts by site (Kanaha; none in older feeds).
    public var stationForecasts: [String: Forecast]?

    /// The station that leads the page (Kīhei; Hoʻokipa), when it's reporting.
    public var lead: Station? { stations.first }

    /// Alerts not yet over at `now`.
    public func alerts(now: Date) -> [SurfAlert] {
        (alerts ?? []).filter { a in a.ends.flatMap(FeedTime.date).map { $0 > now } ?? true }
    }
}

/// A National Weather Service surf alert (High Surf Advisory / Warning).
public struct SurfAlert: Codable, Sendable, Hashable, Identifiable {
    public var event: String
    public var warning: Bool?
    public var headline: String?
    public var what: String?
    /// The full NWS text, paragraphs split by blank lines (nil in older feeds).
    public var description: String?
    public var shores: [String]?
    /// When NWS issued it, HST ISO (nil in older feeds).
    public var sent: String?
    /// HST ISO, or nil when open-ended.
    public var ends: String?
    public var url: String?

    /// The full text when the feed has it, else the WHAT paragraph.
    public var details: String? { description ?? what }

    /// "Issued 12-23 03:04 · NWS Honolulu", for the details sheet.
    public var issued: String {
        guard let s = sent, let d = FeedTime.date(s) else { return "NWS Honolulu" }
        return "Issued " + String(RunClock.day(d).dropFirst(5)) + " " + FeedTime.clock(s) + " · NWS Honolulu"
    }

    /// Shores too: NWS often issues one advisory per shore set with the
    /// same end, and SwiftUI repeats the first row for duplicate ids.
    public var id: String { event + "|" + (shores ?? []).joined(separator: ",") + "|" + (ends ?? "") + "|" + (headline ?? "") }

    /// "⚠ High Surf Advisory · north facing shores · until 18:00" (the
    /// date too when it ends another day: "until 12-04 06:00").
    public func line(now: Date = Date()) -> String {
        var parts = ["⚠ " + event]
        if let s = shores, !s.isEmpty { parts.append(s.joined(separator: ", ")) }
        if let e = ends, let d = FeedTime.date(e) {
            let day = RunClock.day(d)
            parts.append("until " + (day == RunClock.day(now) ? "" : String(day.dropFirst(5)) + " ") + FeedTime.clock(e))
        }
        return parts.joined(separator: " · ")
    }
}

public struct Station: Codable, Sendable, Identifiable {
    public var site: String
    public var label: String
    public var stamp: String
    public var age: Int
    public var avg: Double
    public var gust: Double?
    public var lull: Double?
    public var dir: Int?
    public var windClass: WindClass?
    /// 10-minute averages over the last hour, oldest first; nil where there was no reading.
    public var trend: [Double?]

    public var id: String { site }

    enum CodingKeys: String, CodingKey {
        case site, label, stamp, age, avg, gust, lull, dir, trend
        case windClass = "class"
    }
}

public struct Rating: Codable, Sendable {
    public var stamp: String
    public var score: Int
    public var best: Bool
    public var dark: Bool
    public var rec: String
}

public struct Forecast: Codable, Sendable {
    public var sunrise: String
    public var sunset: String
    public var offset: Double
    public var typicalError: Double
    public var hours: [ForecastHour]
    public var window: RideWindow?
    public var afternoons: [Afternoon]
    /// The next few days, each with its daylight hours.
    public var days: [ForecastDay]?
}

public struct ForecastDay: Codable, Sendable, Identifiable {
    public var day: String
    public var sunrise: String
    public var sunset: String
    public var hours: [ForecastHour]
    public var window: RideWindow?
    public var afternoon: Afternoon?

    public var id: String { day }
}

public struct ForecastHour: Codable, Sendable, Identifiable {
    public var ts: String
    public var avg: Double
    public var dir: Int
    public var windClass: WindClass?

    public var id: String { ts }

    enum CodingKeys: String, CodingKey {
        case ts, avg, dir
        case windClass = "class"
    }
}

public struct RideWindow: Codable, Sendable {
    public var from: String
    public var to: String
    public var peak: Double
    public var peakAt: String
}

public struct Afternoon: Codable, Sendable, Identifiable {
    public var day: String
    public var avg: Double
    public var dir: Int
    public var windClass: WindClass?

    public var id: String { day }

    enum CodingKeys: String, CodingKey {
        case day, avg, dir
        case windClass = "class"
    }
}

/// A high or low tide.
public struct Tide: Codable, Sendable, Identifiable {
    public var ts: String
    /// "H" or "L".
    public var type: String
    public var ft: Double

    public var id: String { ts }
    public var high: Bool { type == "H" }
}

/// A spot's tide: NOAA predictions for its station, ft above MLLW.
public struct TideInfo: Codable, Sendable {
    public var spot: String
    public var station: String
    /// The height and direction when the file was written.
    public var ft: Double
    public var rising: Bool
    /// The last turn before the file was written, and the next ones.
    public var prev: Tide?
    public var next: [Tide]
    /// The height the spot needs (Kaipukaihina), whether it has it, and when that changes.
    public var enough: Double?
    public var enoughNow: Bool?
    public var enoughChange: String?

    /// The height at a moment, on a half-cosine between the turns either
    /// side (as web/lib/components/tides.js does), and whether it's rising.
    public func height(at now: Date) -> (ft: Double, rising: Bool)? {
        let turns = ([prev].compactMap { $0 } + next).compactMap { t in FeedTime.date(t.ts).map { ($0, t.ft) } }
        for (a, b) in zip(turns, turns.dropFirst()) where a.0 <= now && now <= b.0 {
            let f = now.timeIntervalSince(a.0) / b.0.timeIntervalSince(a.0)
            return (a.1 + (b.1 - a.1) * (1 - cos(Double.pi * f)) / 2, b.1 > a.1)
        }
        return nil
    }

    /// The turns still to come.
    public func upcoming(after now: Date) -> [Tide] {
        next.filter { (FeedTime.date($0.ts) ?? .distantPast) > now }
    }
}

/// A cam's water: motion (px/s; dx < 0 toward Mākena, with a north run,
/// > 0 toward Kīhei, against it) and the latest vision read.
public struct Water: Codable, Sendable {
    public var site: String
    public var motion: Motion?
    public var read: Read?

    public struct Motion: Codable, Sendable {
        public var stamp: String
        public var skipped: String?
        /// When the cam went down (its stream broke); the reading is then
        /// the last one measured before that.
        public var down: String?
        public var dx: Double?
        public var toward: String?
        /// Percent of the moving water going that way.
        public var share: Int?
        /// Fast enough toward Mākena that the finish usually carries (≤ −2 px/s).
        public var carries: Bool?
        /// Moving up the coast, against the run.
        public var opposed: Bool?
        public var whitecaps: Int?
    }

    public struct Read: Codable, Sendable {
        public var stamp: String
        public var sea: String?
        public var shorebreak: String?
        public var daylight: Bool
        public var description: String?
    }
}

/// A buoy's latest report (feet, seconds, degrees it comes from): its
/// dominant swell, with the reading's kJ and how that changed over 6 hours,
/// and its top swells; offline when it hasn't reported for 3 hours.
/// buoys.json entries also say where it is, the last 24 h of kJ and the
/// latest spectrum (none of these in the spot files or older feeds).
public struct Buoy: Codable, Sendable, Identifiable {
    public var site: String
    public var label: String
    public var offline: Bool
    public var stamp: String?
    public var heightFt: Double?
    public var period: Double?
    public var dir: Int?
    /// Surfline-style kJ of the whole reading.
    public var kj: Int?
    /// kJ about 6 h before the report.
    public var kjThen: Int?
    /// "up", "down" or "steady" (a String, so a new word can't break the feed).
    public var trend: String?
    public var swells: [Swell]?
    public var `where`: String?
    public var lat: Double?
    public var lon: Double?
    public var kjHistory: [KJPoint]?
    public var spectrum: Spectrum?
    /// The wave model's forecast at the buoy (none in older feeds, or when the model didn't answer).
    public var forecast: SwellForecast?

    public var id: String { site }

    public var swellTrend: SwellTrend? { trend.flatMap(SwellTrend.init(rawValue:)) }

    /// Over 3 hours since its last report, whatever the file said then.
    public func isOffline(now: Date) -> Bool {
        guard let d = stamp.flatMap(FeedTime.date) else { return true }
        return offline || now.timeIntervalSince(d) > 3 * 3600
    }

    /// The swells past the first (the first is the whole sea, as the
    /// dominant line already shows it).
    public var otherSwells: [Swell] { Array((swells ?? []).dropFirst()) }
}

/// Is the swell getting bigger: kJ now against 6 hours ago (within 15% is steady).
public enum SwellTrend: String, Sendable {
    case up, down, steady

    public var arrow: String {
        switch self {
        case .up: return "↑"
        case .down: return "↓"
        case .steady: return "→"
        }
    }

    public var word: String {
        switch self {
        case .up: return "building"
        case .down: return "dropping"
        case .steady: return "steady"
        }
    }
}

public struct Swell: Codable, Sendable, Hashable {
    public var heightFt: Double
    public var period: Double
    public var dir: Int
    /// This swell's share of the reading's kJ.
    public var kj: Int?

    public init(heightFt: Double, period: Double, dir: Int, kj: Int? = nil) {
        self.heightFt = heightFt
        self.period = period
        self.dir = dir
        self.kj = kj
    }
}

public struct KJPoint: Codable, Sendable, Hashable {
    public var stamp: String
    public var kj: Int
}

/// One spectrum reading: energy (m²/Hz) by frequency and the direction it
/// comes from, 0.04-0.35 Hz (25-3 s), lowest frequency (longest period) first.
public struct Spectrum: Codable, Sendable {
    public var stamp: String
    /// [frequency Hz, energy m²/Hz, direction degrees from]
    public var bins: [[Double]]

    public struct Bin: Sendable, Hashable {
        public var freq: Double
        public var energy: Double
        public var dir: Int
    }

    public var parsed: [Bin] {
        bins.compactMap { b in b.count >= 3 ? Bin(freq: b[0], energy: b[1], dir: Int(b[2])) : nil }
    }

    public static let freqRange = 0.04...0.35
}

/// live/watch/buoys.json: every live buoy, the North Shore's first.
public struct BuoysFeed: Codable, Sendable {
    public var updated: String
    public var buoys: [Buoy]

    public func buoy(_ site: String) -> Buoy? { buoys.first { $0.site == site } }
}

/// Today's pick, as the hub's Today's pick card makes it: the spot with the
/// most rideable hours left today, weighted by class. spot is nil when
/// nothing's rideable (dark says whether the day is over).
public struct Pick: Codable, Sendable {
    public var stamp: String
    public var dark: Bool
    public var spot: Spot?
    public var label: String?
    public var window: RideWindow?
    public var peakDir: Int?
    public var peakClass: WindClass?
    /// The other spots, each with its own window (nil when not rideable).
    public var others: [PickOption]
    /// Surf alerts on this spot's shores it was picked despite (none in older feeds).
    public var surf: [String]?

    /// Whether it's for the Hawaii day `now` is in.
    public func isToday(_ now: Date) -> Bool {
        guard let d = FeedTime.date(stamp) else { return false }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = FeedTime.hawaii
        return cal.isDate(d, inSameDayAs: now)
    }
}

public struct PickOption: Codable, Sendable, Identifiable {
    public var spot: Spot
    public var label: String
    public var window: RideWindow?
    public var peakDir: Int?
    public var peakClass: WindClass?
    /// Surf alerts on its shores: often why it was passed over.
    public var surf: [String]?

    public var id: String { spot.rawValue }
}

public struct Summary: Codable, Sendable {
    public var updated: String
    public var spots: [String: SummarySpot]
    /// The spot the live run rating calls the best bet, if either (check the rating's age).
    public var best: String?
    /// Today's pick from the forecast.
    public var pick: Pick?

    public struct SummarySpot: Codable, Sendable {
        public var label: String
        public var now: Now?
        public var rating: Rating?
    }

    public struct Now: Codable, Sendable {
        public var stamp: String
        public var avg: Double
        public var gust: Double?
        public var dir: Int?
        public var windClass: WindClass?

        enum CodingKeys: String, CodingKey {
            case stamp, avg, gust, dir
            case windClass = "class"
        }
    }
}
