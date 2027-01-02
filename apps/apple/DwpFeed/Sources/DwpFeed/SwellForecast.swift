import Foundation

// A swell forecast: the north shore's in live/watch/maliko.json, and each
// buoy's in live/watch/buoys.json (watch_feed.py swell_forecast, from
// live/swell-forecast: the PacIOOS wave models). Heights are open-water significant height in ft, periods s,
// directions degrees the swell comes from, times HST ISO.

public struct SwellForecast: Codable, Sendable {
    public var updated: String
    /// At or above this many ft is "big" (the heads-up's threshold); none
    /// away from the north shore.
    public var big: Double?
    /// Where the model's point is: "off Pauwela", "at the buoy" (none in older feeds).
    public var `where`: String?
    /// "PacIOOS WaveWatch III global" (none in older feeds).
    public var model: String?
    /// Set while a big swell is on the way or here.
    public var headsUp: SwellHeadsUp?
    /// Each Hawaiʻi day's biggest daylight hour.
    public var days: [SwellDay]
    /// Every 3 hours, for a chart.
    public var hours: [SwellHour]

    /// The heads-up, unless it's over by `now`.
    public func headsUp(now: Date) -> SwellHeadsUp? {
        guard let h = headsUp, let to = FeedTime.date(h.to), to > now else { return nil }
        return h
    }
}

public struct SwellHeadsUp: Codable, Sendable, Hashable, Identifiable {
    /// "Big NNW swell now, through at least Tue 08:00 (the forecast's end). New 23 s pulse ..."
    public var text: String
    /// "Big NNW swell · Mon 15 ft @ 18 s"
    public var short: String
    public var from: String
    public var to: String
    public var through: Bool?
    public var peak: SwellHour
    /// Long-period forerunners of a new swell arriving.
    public var pulses: [SwellHour]?

    public var id: String { short + "|" + from }
}

public struct SwellHour: Codable, Sendable, Hashable, Identifiable {
    public var t: String
    public var hs: Double
    public var tp: Double
    public var dp: Double

    public var id: String { t }
    public var date: Date? { FeedTime.date(t) }
    /// "15 ft @ 18 s"
    public var line: String { "\(Units.current.heightWhole(hs)) @ \(Int(tp.rounded())) s" }
}

public struct SwellDay: Codable, Sendable, Hashable, Identifiable {
    /// "2026-12-28"
    public var day: String
    public var hs: Double
    public var tp: Double
    public var dp: Double

    public var id: String { day }
}
