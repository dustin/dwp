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
    public var tides: [Tide]?
    public var buoy: [String]?

    /// The station that leads the page (Kīhei; Hoʻokipa), when it's reporting.
    public var lead: Station? { stations.first }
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

public struct Tide: Codable, Sendable, Identifiable {
    public var ts: String
    public var type: String
    public var ft: Double

    public var id: String { ts }
}

public struct Summary: Codable, Sendable {
    public var updated: String
    public var spots: [String: SummarySpot]
    /// The spot that's the best bet now, if either is.
    public var best: String?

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
