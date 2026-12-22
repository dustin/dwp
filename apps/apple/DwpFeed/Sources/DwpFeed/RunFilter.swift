import Foundation

// The Runs tab's filters and search (dwp #105): pick a year, region,
// beach, foil or board, and type words to match. All on the phone over
// the cached runs list. The Android app has the same in apps/android/shared
// (feed/RunFilter.kt); keep them in step.

/// What a runs list can be filtered by.
public enum RunFacet: String, CaseIterable, Sendable, Identifiable {
    case year, region, beach, foil, board

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }

    /// A run's values for this facet. Beach is both ends; a missing foil
    /// or board is "None".
    public func values(_ r: RunSummary) -> [String] {
        switch self {
        case .year: return [String(FeedTime.hawaiiCalendar.component(.year, from: r.start))]
        case .region: return [r.region]
        case .beach: return r.startBeach == r.endBeach ? [r.startBeach] : [r.startBeach, r.endBeach]
        case .foil: return [r.foil ?? RunFilter.none]
        case .board: return [r.board ?? RunFilter.none]
        }
    }
}

/// One value a facet can take, with how many runs it would show.
public struct RunFacetOption: Sendable, Equatable, Identifiable {
    public var value: String
    public var count: Int
    public var id: String { value }
}

public struct RunFilter: Sendable, Equatable {
    public var query: String = ""
    public var picks: [RunFacet: String] = [:]

    public init(query: String = "", picks: [RunFacet: String] = [:]) {
        self.query = query
        self.picks = picks
    }

    /// The value a run without a foil or board has.
    public static let none = "None"

    public var isEmpty: Bool { picks.isEmpty && words.isEmpty }

    public func matches(_ r: RunSummary) -> Bool {
        matches(r, except: nil)
    }

    public func apply(_ runs: [RunSummary]) -> [RunSummary] {
        isEmpty ? runs : runs.filter(matches)
    }

    /// A facet's values with run counts under the other filters and the
    /// search, most runs first (years newest first). The picked value
    /// stays listed even at 0.
    public func options(_ facet: RunFacet, in runs: [RunSummary]) -> [RunFacetOption] {
        var counts: [String: Int] = [:]
        for r in runs where matches(r, except: facet) {
            for v in facet.values(r) { counts[v, default: 0] += 1 }
        }
        if let p = picks[facet], counts[p] == nil { counts[p] = 0 }
        let opts = counts.map { RunFacetOption(value: $0.key, count: $0.value) }
        if facet == .year { return opts.sorted { $0.value > $1.value } }
        return opts.sorted { $0.count != $1.count ? $0.count > $1.count : $0.value < $1.value }
    }

    /// Search words: every one has to be found somewhere in the run's
    /// beaches, region, foil, board, activity, month or date.
    var words: [String] {
        RunFilter.fold(query).split(whereSeparator: { $0 == " " }).map(String.init)
    }

    private func matches(_ r: RunSummary, except: RunFacet?) -> Bool {
        for (f, v) in picks where f != except {
            if !f.values(r).contains(v) { return false }
        }
        let w = words
        if w.isEmpty { return true }
        let hay = RunFilter.haystack(r)
        return w.allSatisfy { hay.contains($0) }
    }

    private static let monthF: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = FeedTime.hawaii
        f.dateFormat = "LLLL yyyy yyyy-MM-dd"
        return f
    }()

    static func haystack(_ r: RunSummary) -> String {
        fold([r.startBeach, r.endBeach, r.region, r.foil, r.board, r.activity, monthF.string(from: r.start)]
            .compactMap { $0 }.joined(separator: " | "))
    }

    /// Lowercase, no accents or ʻokina: "Kīhei" and "Hoʻokipa" match
    /// "kihei" and "hookipa".
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "ʻ", with: "")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .lowercased()
    }
}

/// What a filtered list adds up to: runs, km and time.
public struct RunTotals: Sendable, Equatable {
    public var runs: Int
    public var km: Double
    public var seconds: Double

    public init(_ list: [RunSummary]) {
        runs = list.count
        km = list.reduce(0) { $0 + $1.distanceKm }
        seconds = list.reduce(0) { $0 + $1.durationSec }
    }
}
