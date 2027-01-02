import XCTest
@testable import DwpFeed

// Fixtures are live-wind's output (live/watch_feed.py) from real forecast
// files and Waimea buoy CSVs (the pick from 2026-12-01 forecasts), with made-up station readings and tides, 2026-11-30.
final class DecodeTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json",
                                                  subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testKihei() throws {
        let f = try JSONDecoder().decode(SpotFeed.self, from: fixture("kihei"))
        XCTAssertEqual(f.spot, .kihei)
        XCTAssertEqual(f.lead?.site, "kihei")
        XCTAssertEqual(f.lead?.windClass, .magic)
        XCTAssertEqual(f.stations.count, 2)
        XCTAssertNil(f.stations[1].gust) // Wailea sends no gust at times
        // The fixture was made after sunset: today has no hours left, the days do.
        XCTAssertEqual(f.forecast?.hours.count, 0)
        XCTAssertNotNil(f.forecast?.days?.first?.hours.first)
        XCTAssertEqual(f.tide?.enough, 1.5)
        XCTAssertEqual(f.tide?.next.count, 4)
        XCTAssertEqual(f.forecast?.days?.count, 3)
        XCTAssertEqual(f.water?.motion?.carries, true)
        XCTAssertEqual(f.water?.read?.sea, "choppy")
        XCTAssertEqual(f.rating?.score, 7)
    }

    func testFastStampsMatchTheFormatter() {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        for s in ["2026-11-30T09:50:37-10:00", "2024-02-29T23:59:59Z", "1999-12-31T00:00:00+05:30",
                  "2026-01-01T00:00:00-10:00", "2027-03-01T12:00:00-10:00"] {
            XCTAssertEqual(FeedTime.fast(s), f.date(from: s), s)
        }
        XCTAssertEqual(FeedTime.fast("2026-11-30T09:50:37.5-10:00")?.timeIntervalSince1970,
                       f.date(from: "2026-11-30T09:50:37-10:00")!.timeIntervalSince1970 + 0.5)
        XCTAssertNil(FeedTime.fast("2026-11-30"))
        XCTAssertNil(FeedTime.fast("2026-11-30T09:50:37"))
        XCTAssertEqual(FeedTime.clock("2026-11-30T09:50:37-10:00"), "09:50")
        XCTAssertEqual(FeedTime.clock("2026-11-30T19:50:37Z"), "09:50")
    }

    func testSurfAlertLine() throws {
        let json = #"{"event": "High Surf Advisory", "warning": false, "shores": ["north facing shores"], "ends": "2026-12-03T18:00:00-10:00"}"#
        let a = try JSONDecoder().decode(SurfAlert.self, from: Data(json.utf8))
        let morning = FeedTime.date("2026-12-03T08:00:00-10:00")!
        XCTAssertEqual(a.line(now: morning), "⚠ High Surf Advisory · north facing shores · until 18:00")
        let dayBefore = FeedTime.date("2026-12-02T19:00:00-10:00")!
        XCTAssertEqual(a.line(now: dayBefore), "⚠ High Surf Advisory · north facing shores · until 12-03 18:00")
    }

    func testMaliko() throws {
        let f = try JSONDecoder().decode(SpotFeed.self, from: fixture("maliko"))
        XCTAssertEqual(f.lead?.site, "hookipa")
        XCTAssertEqual(f.buoys?.map(\.site), ["pauwela", "waimea"])
        XCTAssertEqual(f.buoys?.first?.offline, true)
        XCTAssertEqual(f.buoys?.last?.swells?.count, 3)
        XCTAssertNil(f.tide?.enough)
        XCTAssertNil(f.buoys?.last?.kj)  // an older feed: no kJ, no trend
        XCTAssertNil(f.buoys?.last?.swellTrend)
    }

    /// maliko.json's swell part from watch_feed.swell_forecast on the 2026-12-23 model run.
    func testSwellForecast() throws {
        let s = try JSONDecoder().decode(SwellForecast.self, from: fixture("swell"))
        XCTAssertEqual(s.big, 9)
        XCTAssertEqual(s.days.count, 7)
        XCTAssertEqual(s.hours.count, 8)
        let up = try XCTUnwrap(s.headsUp)
        XCTAssertEqual(up.short, "Big NNW swell · Mon 15 ft @ 18 s")
        XCTAssertEqual(up.peak.line, "15 ft @ 18 s")
        XCTAssertNotNil(s.headsUp(now: FeedTime.date("2026-12-24T08:00:00-10:00")!))
        XCTAssertNil(s.headsUp(now: FeedTime.date("2026-12-30T08:00:00-10:00")!))
    }

    /// buoys.json from live-wind's run on real buoy CSVs, 2026-12-17 (three buoys of nine kept).
    func testBuoys() throws {
        let f = try JSONDecoder().decode(BuoysFeed.self, from: fixture("buoys"))
        XCTAssertEqual(f.buoys.map(\.site), ["pauwela", "waimea", "nw_hawaii"])
        let now = FeedTime.date("2026-12-17T12:00:00-10:00")!
        XCTAssertTrue(f.buoys[0].isOffline(now: now))
        let w = try XCTUnwrap(f.buoy("waimea"))
        XCTAssertFalse(w.isOffline(now: now))
        XCTAssertEqual(w.heightFt, 8.9)
        XCTAssertEqual(w.kj, 2172)
        XCTAssertEqual(w.kjThen, 3364)
        XCTAssertEqual(w.swellTrend, .down)
        XCTAssertEqual(w.where, "off Oʻahu's North Shore")
        XCTAssertEqual(w.lat, 21.671)
        XCTAssertEqual(w.lon, -158.118)
        XCTAssertEqual(w.otherSwells.count, 2)
        XCTAssertEqual(w.otherSwells.first?.kj, 1709)
        XCTAssertEqual(w.kjHistory?.last?.kj, 2172)
        let bins = try XCTUnwrap(w.spectrum?.parsed)
        XCTAssertFalse(bins.isEmpty)
        XCTAssertTrue(bins.allSatisfy { Spectrum.freqRange.contains($0.freq) })
        // No period in nw_hawaii's report: still decodes, no kJ.
        XCTAssertNil(f.buoys[2].period)
        XCTAssertNil(f.buoys[2].kj)
        // nw_hawaii's forecast (the global model, 2027-01-02): no "big", no heads-up.
        XCTAssertNil(w.forecast)
        let fc = try XCTUnwrap(f.buoys[2].forecast)
        XCTAssertEqual(fc.where, "at the buoy")
        XCTAssertNil(fc.big)
        XCTAssertNil(fc.headsUp)
        XCTAssertEqual(fc.days.count, 7)
        XCTAssertEqual(fc.days.first?.hs, 9.6)
    }

    func testTideHeight() throws {
        let t = try XCTUnwrap(JSONDecoder().decode(SpotFeed.self, from: fixture("kihei")).tide)
        let prev = try XCTUnwrap(FeedTime.date(t.prev!.ts)), next = try XCTUnwrap(FeedTime.date(t.next[0].ts))
        XCTAssertEqual(t.height(at: prev)?.ft ?? 0, t.prev!.ft, accuracy: 0.01)
        XCTAssertEqual(t.height(at: next)?.ft ?? 0, t.next[0].ft, accuracy: 0.01)
        let mid = try XCTUnwrap(t.height(at: prev.addingTimeInterval(next.timeIntervalSince(prev) / 2)))
        XCTAssertEqual(mid.ft, (t.prev!.ft + t.next[0].ft) / 2, accuracy: 0.01)
        XCTAssertEqual(t.upcoming(after: next).count, 3)
    }

    func testNextFetch() {
        let d = { FeedTime.date($0)! }
        XCTAssertEqual(FeedTime.nextFetch(after: d("2026-12-01T10:00:00-10:00"), every: 900), d("2026-12-01T10:15:00-10:00"))
        XCTAssertEqual(FeedTime.nextFetch(after: d("2026-12-01T19:20:00-10:00"), every: 900), d("2026-12-02T05:30:00-10:00"))
        XCTAssertEqual(FeedTime.nextFetch(after: d("2026-12-02T02:00:00-10:00"), every: 900), d("2026-12-02T05:30:00-10:00"))
    }

    func testSummary() throws {
        let s = try JSONDecoder().decode(Summary.self, from: fixture("summary"))
        XCTAssertEqual(s.best, "kihei")
        XCTAssertNotNil(s.spots["maliko"]?.now)
        XCTAssertEqual(s.pick?.spot, .maliko)
        XCTAssertEqual(s.pick?.peakDir, 81)
        XCTAssertEqual(s.pick?.others.first?.spot, .kihei)
        XCTAssertEqual(s.pick?.isToday(FeedTime.date("2026-12-01T15:00:00-10:00")!), true)
        XCTAssertEqual(s.pick?.isToday(FeedTime.date("2026-12-02T06:00:00-10:00")!), false)
    }

    func testTimesAndCompass() {
        XCTAssertEqual(FeedTime.clock("2026-11-30T14:05:00-10:00"), "14:05")
        XCTAssertEqual(Compass.name(352), "N")
        XCTAssertEqual(Compass.name(78), "ENE")
        XCTAssertEqual(Compass.downwindArrow(0), "↓")
        XCTAssertEqual(Compass.downwindArrow(90), "←")
        let now = FeedTime.date("2026-11-30T10:00:00-10:00")!
        XCTAssertEqual(Freshness(stamp: "2026-11-30T09:50:00-10:00", now: now), .live)
        XCTAssertEqual(Freshness(stamp: "2026-11-30T09:30:00-10:00", now: now), .stale)
        XCTAssertEqual(Freshness(stamp: "2026-11-30T08:30:00-10:00", now: now), .gone)
    }
}
