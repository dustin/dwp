import Charts
import DwpFeed
import DwpUI
import SwiftUI

// The conditions pages' cams, wind history and tides (dwp #109), from the
// files the site reads, cached on the phone with short timeouts: each page
// draws from the cache at once. Android: ConditionsPages.kt.

private let camFiles = SiteFiles(base: ConditionsFiles.root,
                                 cacheDir: SiteFiles.defaultCacheDir?.appendingPathComponent("root", isDirectory: true))
private let windFiles = SiteFiles(base: SiteFiles.windBase, cacheDir: SiteFiles.windCacheDir)
private let qualityFiles = SiteFiles(base: ConditionsFiles.windQuality.deletingLastPathComponent(),
                                     cacheDir: SiteFiles.defaultCacheDir?.appendingPathComponent("quality", isDirectory: true))

/// A file's cached copy at once, then the CDN's.
@MainActor
func cachedThenFresh<T: Sendable>(_ files: SiteFiles, _ path: String, _ parse: @escaping @Sendable (Data) -> T,
                                          _ take: (T) -> Void) async {
    if let c = await Task.detached(priority: .userInitiated, operation: { files.cached(path).map { parse($0.data) } }).value {
        take(c)
    }
    if let fresh = await files.refresh(path) {
        take(await Task.detached(priority: .userInitiated) { parse(fresh.data) }.value)
    }
}

/// Where a spot page's links go. The links carry these values and the
/// Conditions stack's root opens them (`conditionsRoutes()`), so a pushed
/// page doesn't hang off a link inside the spot page, which is rebuilt on
/// every tick, spot switch and picker tap (Back from Wind once left the
/// wind page up with no Back button).
enum ConditionsRoute: Hashable {
    case cams(Spot), wind(Spot), tides, replay(Spot)
}

extension View {
    /// Opens `ConditionsRoute` links: put it on the stack's root, outside
    /// anything given a new `.id`.
    func conditionsRoutes() -> some View {
        navigationDestination(for: ConditionsRoute.self) { r in
            switch r {
            case .cams(let spot): CamsView(spot: spot)
            case .wind(let spot): WindHistoryView(spot: spot)
            case .tides: TidesView()
            case .replay(let spot): DownwindReplayView(spot: spot)
            }
        }
    }
}

/// Cams · Wind history · Tides, under a spot's numbers.
struct ConditionsLinks: View {
    let spot: Spot

    var body: some View {
        HStack(spacing: 8) {
            link("Cams", "camera", .cams(spot))
            link("Wind", "wind", .wind(spot))
            link("Tides", "water.waves", .tides)
        }
    }

    private func link(_ title: String, _ icon: String, _ route: ConditionsRoute) -> some View {
        NavigationLink(value: route) {
            Label(title, systemImage: icon).font(.subheadline)
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground)))
        }
        .buttonStyle(.plain)
        .opens(title == "Tides" ? "tides" : "\(title.lowercased()):\(spot.rawValue)")
    }
}

/// A plain link at the foot of a spot page to where people ride (heat map, replay).
struct WhereLink: View {
    let spot: Spot

    var body: some View {
        NavigationLink(value: ConditionsRoute.replay(spot)) {
            Text("See where people ride →").font(.subheadline)
        }
        .opens("replay:\(spot.rawValue)")
        .padding(.vertical, 12)
    }
}

// MARK: - Cams

/// A spot's cams: chips pick one, the big picture is the latest; the strip
/// (or a swipe) goes back through the day. The motion cams show the day's
/// water movement under it.
struct CamsView: View {
    let spot: Spot
    @State private var site: String?
    @State private var daysBack = 0
    @State private var shots: [CamShot] = []
    @State private var picked: Double?
    @State private var loading = true
    @State private var zoomed: URL?

    var body: some View {
        screenBody.screenName("cams:\(spot.rawValue)")
            .fullScreenCover(isPresented: Binding(get: { zoomed != nil }, set: { if !$0 { zoomed = nil } })) {
                if let zoomed { ZoomImage(url: zoomed) }
            }
    }

    @ViewBuilder private var screenBody: some View {
        let cams = CamSite.of(spot)
        let cam = cams.first { $0.site == (site ?? CamSite.preferred(spot)) } ?? cams[0]
        let shown = shots.filter { s in cam.kinds.contains { s.images[$0] != nil } }
        let shot = shown.first { $0.t == picked } ?? shown.last
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if cams.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(cams) { c in
                                Button(c.name) { site = c.site; picked = nil }
                                    .buttonStyle(.borderedProminent).controlSize(.small)
                                    .tint(c.site == cam.site ? .accentColor : Color(.tertiarySystemFill))
                                    .foregroundStyle(c.site == cam.site ? Color.white : Color.primary)
                            }
                        }
                    }
                }
                if let shot {
                    TabView(selection: Binding(get: { shot.t }, set: { picked = $0 })) {
                        ForEach(shown) { s in
                            AsyncImage(url: image(s, cam)) { img in img.resizable().scaledToFit() } placeholder: { ProgressView() }
                                .contentShape(Rectangle())
                                .onTapGesture { zoomed = image(s, cam) }
                                .tag(s.t)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .frame(height: 240)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    Text(caption(shot, cam)).font(.subheadline.monospacedDigit())
                    if let u = cam.url.flatMap(URL.init(string:)) {
                        Link("Open the live cam ↗", destination: u).font(.subheadline)
                    }
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 4) {
                                ForEach(shown) { s in
                                    AsyncImage(url: image(s, cam)) { img in img.resizable().scaledToFill() } placeholder: { Color(.tertiarySystemFill) }
                                        .frame(width: 64, height: 40).clipped()
                                        // clipped() doesn't clip taps: without this a filled
                                        // image's overflow takes its neighbors' taps.
                                        .contentShape(Rectangle())
                                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(s.t == shot.t ? Color.accentColor : .clear, lineWidth: 2))
                                        .onTapGesture { picked = s.t }
                                        .id(s.t)
                                }
                            }
                        }
                        .frame(height: 44)
                        .onAppear { proxy.scrollTo(shot.t, anchor: .trailing) }
                    }
                } else {
                    Text(loading ? "Loading…" : "No pictures \(daysBack == 0 ? "today" : "yesterday").")
                        .foregroundStyle(.secondary)
                }
                if cam.left != nil {
                    let measured = shots.filter { $0.dx != nil }
                    if !measured.isEmpty {
                        Heading("Water movement \(daysBack == 0 ? "today" : "yesterday")")
                        let dxs = measured.compactMap(\.dx)
                        let (lo, hi) = (min(dxs.min() ?? 0, 0) - 0.5, max(dxs.max() ?? 0, 0) + 0.5)
                        let (t0, t1) = (Date(timeIntervalSince1970: measured[0].t), Date(timeIntervalSince1970: measured[measured.count - 1].t))
                        Chart {
                            ForEach(cam.bands) { b in
                                if b.hi > lo && b.lo < hi {
                                    RectangleMark(xStart: .value("from", t0), xEnd: .value("to", t1),
                                                  yStart: .value("lo", max(b.lo, lo)), yEnd: .value("hi", min(b.hi, hi)))
                                        .foregroundStyle(Color(hex: b.color).opacity(b.opacity))
                                }
                            }
                            RuleMark(y: .value("still", 0)).foregroundStyle(.secondary.opacity(0.5))
                            ForEach(measured) { s in
                                LineMark(x: .value("Time", Date(timeIntervalSince1970: s.t)), y: .value("px/s", s.dx ?? 0))
                                    .interpolationMethod(.catmullRom)
                            }
                            if let shot {
                                RuleMark(x: .value("Shown", Date(timeIntervalSince1970: shot.t))).foregroundStyle(.orange)
                            }
                        }
                        .chartYScale(domain: .automatic(includesZero: true, reversed: true))
                        .chartYAxisLabel("← \(cam.left ?? "")")
                        .frame(height: 150)
                        if !cam.bands.isEmpty {
                            BandLegend(bands: cam.bands)
                        }
                    }
                }
                Button(daysBack == 0 ? "Yesterday ›" : "‹ Today") { daysBack = daysBack == 0 ? 1 : 0; picked = nil }
                    .font(.subheadline)
            }
            .padding()
        }
        .navigationTitle("Cams")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(cam.site)/\(daysBack)") { await load(cam) }
    }

    private func image(_ s: CamShot, _ cam: CamSite) -> URL? { cam.kinds.lazy.compactMap { s.images[$0] }.first }

    private func caption(_ s: CamShot, _ cam: CamSite) -> String {
        let when = RunText.clock(Date(timeIntervalSince1970: s.t))
        let age = Int((Date().timeIntervalSince1970 - s.t) / 60)
        var parts = [daysBack == 0 && age < 120 ? "\(when) · \(age) min ago" : when]
        if let dx = s.dx, let left = cam.left, let right = cam.right {
            parts.append(String(format: "water %@ %.1f px/s", dx < 0 ? "← \(left)" : "→ \(right)", abs(dx)))
            if let w = s.whitecaps, w > 0 { parts.append("\(w) whitecap\(w == 1 ? "" : "s")") }
        } else if let why = s.skipped {
            parts.append("not measured (\(why))")
        }
        return parts.joined(separator: " · ")
    }

    private func load(_ cam: CamSite) async {
        loading = true
        defer { loading = false }
        let day = StationWind.day(Date().timeIntervalSince1970 - Double(daysBack) * 86400)
        var motion = "", images = ""
        let parse: @Sendable (Data) -> String = { String(decoding: $0, as: UTF8.self) }
        if cam.left != nil {
            await cachedThenFresh(camFiles, ConditionsFiles.camMotion(cam.site, day), parse) { motion = $0 }
        }
        await cachedThenFresh(camFiles, ConditionsFiles.camImages(cam.site, day), parse) { images = $0 }
        shots = CamShot.day(motion: motion, images: images)
    }
}

// MARK: - Wind history

/// Average (blue) and gust (grey) at each of a spot's stations for the last
/// 6 h, today or 3 days, on one time axis; the green band is the station's
/// good-wind floor and up, the arrows the direction each hour colored by
/// how good it is (wind-quality.json). With Forecast on (kept), the lead
/// station's chart (and any other station with its own, Kanaha) runs on into the feed's forecast: a dashed average with a
/// band of its typical error and a class strip, as the site's forecast card.
/// Daylight hours only, no gusts.
struct WindHistoryView: View {
    let spot: Spot
    @EnvironmentObject var store: Store
    @AppStorage("windForecast") private var showForecast = true
    @State private var span: WindHistory.Span = .sixHours
    @State private var readings: [String: [WindReading]] = [:]
    @State private var quality: WindQuality?

    var body: some View { screenBody.screenName("wind:\(spot.rawValue)") }

    private var forecast: Forecast? { store.feeds[spot]?.forecast }

    @ViewBuilder private var screenBody: some View {
        let now = Date().timeIntervalSince1970
        let w = WindHistory.window(span, now: now)
        let to = showForecast ? WindHistory.ahead(span, now: now, sunset: forecast.flatMap { FeedTime.date($0.sunset) }?.timeIntervalSince1970) : w.to
        let fc = showForecast ? WindHistory.forecastPoints(forecast, now: now, to: to) : []
        List {
            Picker("Span", selection: $span) {
                ForEach(WindHistory.Span.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            Toggle("Forecast", isOn: $showForecast)
            ForEach(Array(WindHistory.stations(spot).enumerated()), id: \.element.site) { i, st in
                let rs = (readings[st.site] ?? []).filter { $0.t >= w.from && $0.t <= w.to }
                let own = i == 0 ? forecast : store.feeds[spot]?.stationForecasts?[st.site]
                let ahead = i == 0 ? fc : showForecast ? WindHistory.forecastPoints(own, now: now, to: to) : []
                Section {
                    if rs.isEmpty && ahead.isEmpty {
                        Text("No readings").foregroundStyle(.secondary)
                    } else {
                        if let last = rs.last, last.wavg != nil { newest(st.site, last, now: now) }
                        chart(st.site, rs, ahead, err: own?.typicalError ?? 0, from: w.from, to: to, now: now,
                              note: showForecast && own == nil && to > now ? "No forecast here" : nil)
                        arrows(st.site, WindHistory.arrows(rs, ahead, from: w.from, to: to, now: now,
                                                           every: span == .threeDays ? 6 : span == .today ? 2 : 1))
                    }
                } header: {
                    HStack {
                        Text(st.name)
                        Spacer()
                        if let last = rs.last { Text("\(WindHistory.age(now - last.t)) ago").monospacedDigit() }
                    }
                }
            }
            Text(footnote).font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
        }
        .navigationTitle("Wind")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: span) { await load(w.days) }
        .task {
            await cachedThenFresh(qualityFiles, ConditionsFiles.windQuality.lastPathComponent, { WindQuality.from(json: $0) }) {
                if let q = $0 { quality = q }
            }
        }
    }

    private var footnote: String {
        var s = "Green band: the good-wind range for this station. Arrows: where the wind comes from, colored by how good it is."
        if showForecast, let fc = forecast {
            s += " Dashed line: forecast average wind, shaded about how far off it usually is (±\(String(format: "%.1f", fc.typicalError)) kn); the strip and faded arrows are its wind class. Daylight hours only, no gusts."
        }
        return s
    }

    /// The newest reading: an arrow (where the wind is going, as tall as the
    /// numbers beside it, colored like the arrows under the chart), speed,
    /// gust and direction. Gray, with its age spelled out, once it's stale.
    private func newest(_ site: String, _ r: WindReading, now: Double) -> some View {
        let stale = now - r.t > WindHistory.staleAfter
        let color = stale ? Color.secondary
            : r.wdir.flatMap { quality?.cls(site, dir: $0) }.flatMap { quality?.colors[$0] }.map { Color(hex: $0) } ?? Color.primary
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let dir = r.wdir {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(color)
                        .rotationEffect(.degrees(dir))
                }
                Text(String(format: "%.0f", r.wavg ?? 0)).font(.system(size: 34, weight: .semibold))
                    + Text(" kn").font(.title3).foregroundColor(.secondary)
                    + Text(r.wgust.map { String(format: " g%.0f", $0) } ?? "").font(.title2.weight(.semibold))
                if let dir = r.wdir {
                    Text("\(Compass.name(Int(dir.rounded()))) \(Int(dir.rounded()) % 360)°").font(.title3).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(stale ? Color.secondary : Color.primary)
            .monospacedDigit()
            if stale {
                Text("Newest reading \(WindHistory.age(now - r.t)) old (\(WindHistory.clock(r.t)))")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
            }
        }
    }

    private func chart(_ site: String, _ rs: [WindReading], _ fc: [WindHistory.ForecastPoint], err: Double,
                       from: Double, to: Double, now: Double, note: String?) -> some View {
        let top = max(25, (rs.compactMap(\.wgust).max() ?? 0) + 3, (fc.map(\.avg).max() ?? 0) + err + 2)
        let date = { (t: Double) in Date(timeIntervalSince1970: t) }
        let segs = Array(WindHistory.segments(fc).enumerated())
        return Chart {
            if let floor = quality?.stations[site]?.floor {
                RectangleMark(xStart: .value("from", date(from)), xEnd: .value("to", date(to)),
                              yStart: .value("floor", floor), yEnd: .value("top", top))
                    .foregroundStyle(.green.opacity(0.12))
            }
            ForEach(rs.filter { $0.wgust != nil }, id: \.t) { r in
                LineMark(x: .value("Time", date(r.t)), y: .value("kn", r.wgust ?? 0), series: .value("", "gust"))
                    .foregroundStyle(.gray).lineStyle(StrokeStyle(lineWidth: 1))
            }
            ForEach(rs.filter { $0.wavg != nil }, id: \.t) { r in
                LineMark(x: .value("Time", date(r.t)), y: .value("kn", r.wavg ?? 0), series: .value("", "avg"))
                    .foregroundStyle(.blue).lineStyle(StrokeStyle(lineWidth: 2))
            }
            ForEach(segs, id: \.offset) { k, seg in
                ForEach(seg, id: \.t) { h in
                    AreaMark(x: .value("Time", date(h.t)), yStart: .value("low", max(0, h.avg - err)), yEnd: .value("high", h.avg + err),
                             series: .value("", "band\(k)"))
                        .foregroundStyle(.blue.opacity(0.18))
                    LineMark(x: .value("Time", date(h.t)), y: .value("kn", h.avg), series: .value("", "fc\(k)"))
                        .foregroundStyle(.blue).lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    RectangleMark(xStart: .value("from", date(max(now, h.t - 1800))), xEnd: .value("to", date(min(to, h.t + 1800))),
                                  yStart: .value("s0", -2.6), yEnd: .value("s1", -0.8))
                        .foregroundStyle(h.cls?.color ?? Color.gray)
                }
            }
            RuleMark(x: .value("now", date(now))).foregroundStyle(.white.opacity(0.5))
        }
        .chartXScale(domain: date(from)...date(to))
        .chartYScale(domain: (fc.isEmpty ? 0 : -3)...top)
        .chartYAxis { AxisMarks(values: Array(stride(from: 0.0, through: top, by: 10))) }
        .chartOverlay { proxy in
            GeometryReader { g in
                if let note, let x = proxy.position(forX: date((now + to) / 2)) {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                        .position(x: x + (proxy.plotFrame.map { g[$0].minX } ?? 0), y: g.size.height / 2)
                }
            }
        }
        .frame(height: 160)
    }

    private func arrows(_ site: String, _ slots: [WindHistory.Arrow?]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(slots.enumerated()), id: \.offset) { _, a in
                if let a {
                    let color = a.cls?.color
                        ?? quality?.cls(site, dir: a.dir).flatMap { quality?.colors[$0] }.map { Color(hex: $0) } ?? Color.secondary
                    Image(systemName: "arrow.down")
                        .rotationEffect(.degrees(a.dir))
                        .foregroundStyle(color)
                        .opacity(a.forecast ? 0.55 : 1)
                        .frame(maxWidth: .infinity)
                } else {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
            }
        }
        .font(.caption)
    }

    private func load(_ days: [String]) async {
        for st in WindHistory.stations(spot) {
            var all: [String: [WindReading]] = [:]
            for day in days {
                await cachedThenFresh(windFiles, StationWind.path(site: st.site, day: day), {
                    StationWind.from(csv: String(decoding: $0, as: UTF8.self))
                }) { all[day] = $0 }
                readings[st.site] = days.flatMap { all[$0] ?? [] }
            }
        }
    }
}

// MARK: - Tides

/// NOAA's highs and lows for a station, kept a day on the phone.
private enum TideCache {
    static var dir: URL? { SiteFiles.defaultCacheDir?.appendingPathComponent("tides", isDirectory: true) }

    /// Today and tomorrow (HST) with a day either side: the kept copy if it's from today, else NOAA's.
    static func turns(_ station: String, from: Date, to: Date) async -> [TideTurn] {
        let key = "\(station)-\(StationWind.day(from.timeIntervalSince1970)).json"
        let file = dir?.appendingPathComponent(key)
        if let file, let data = try? Data(contentsOf: file) { return TideTurn.noaa(data) }
        guard let url = TideSpot.noaaURL(station: station, from: from, to: to) else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else {
            // Offline: the newest kept copy still covers part of today.
            return newest(station)
        }
        let turns = TideTurn.noaa(data)
        if !turns.isEmpty, let file {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return turns
    }

    static func newest(_ station: String) -> [TideTurn] {
        guard let dir, let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        guard let last = names.filter({ $0.hasPrefix(station + "-") }).sorted().last,
              let data = try? Data(contentsOf: dir.appendingPathComponent(last)) else { return [] }
        return TideTurn.noaa(data)
    }
}

/// Every spot by region, today and tomorrow, with a line at now and the
/// dashed "enough water" line where the spot has one (tides.js).
struct TidesView: View {
    @State private var turns: [String: [TideTurn]] = [:]

    var body: some View { screenBody.screenName("tides") }

    @ViewBuilder private var screenBody: some View {
        let cal = FeedTime.hawaiiCalendar
        let start = cal.startOfDay(for: Date())
        let end = cal.date(byAdding: .day, value: 2, to: start) ?? start
        let now = Date().timeIntervalSince1970
        List {
            ForEach(regions, id: \.self) { region in
                Section(region) {
                    ForEach(TideSpot.all.filter { $0.region == region }) { spot in
                        let ts = turns[spot.station] ?? []
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(spot.name).font(.headline)
                                Spacer()
                                Text(summary(spot, ts, now)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            if ts.isEmpty {
                                Text("Tide predictions unavailable.").font(.footnote).foregroundStyle(.secondary)
                            } else {
                                chart(spot, ts, start.timeIntervalSince1970, end.timeIntervalSince1970, now)
                            }
                        }
                    }
                }
            }
            Text("NOAA predictions, ft above MLLW. Kept a day, so the page opens offline.")
                .font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
        }
        .navigationTitle("Tides")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            for station in Set(TideSpot.all.map(\.station)).sorted() {
                turns[station] = await TideCache.turns(station, from: start, to: end)
            }
        }
    }

    private var regions: [String] {
        TideSpot.all.map(\.region).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// "1.9 ft, rising · enough until 17:40", as the site's spot header.
    private func summary(_ spot: TideSpot, _ ts: [TideTurn], _ now: Double) -> String {
        guard let h = TideCurve.height(ts, at: now) else { return "" }
        let rising = (TideCurve.height(ts, at: now + 600) ?? h) > h
        var s = String(format: "%.1f ft, %@", h, rising ? "rising" : "falling")
        if let enough = spot.enough, let next = TideCurve.crossings(ts, level: enough).first(where: { $0.t > now }) {
            s += " · enough \(h >= enough ? "until" : "from") \(RunText.clock(Date(timeIntervalSince1970: next.t)))"
        }
        return s
    }

    private func chart(_ spot: TideSpot, _ ts: [TideTurn], _ from: Double, _ to: Double, _ now: Double) -> some View {
        let pts = stride(from: from, through: to, by: 600).compactMap { t in TideCurve.height(ts, at: t).map { (t, $0) } }
        let top = max(3, (pts.map(\.1).max() ?? 0) + 0.4)
        let bottom = min(-0.3, (pts.map(\.1).min() ?? 0) - 0.3)
        return Chart {
            ForEach(pts, id: \.0) { p in
                AreaMark(x: .value("Time", Date(timeIntervalSince1970: p.0)), yStart: .value("ft", bottom), yEnd: .value("ft", p.1))
                    .foregroundStyle(.blue.opacity(0.15))
                LineMark(x: .value("Time", Date(timeIntervalSince1970: p.0)), y: .value("ft", p.1)).foregroundStyle(.blue)
            }
            if let enough = spot.enough {
                RuleMark(y: .value("enough", enough)).foregroundStyle(.green).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
            RuleMark(x: .value("now", Date(timeIntervalSince1970: now))).foregroundStyle(.white)
        }
        .chartXScale(domain: Date(timeIntervalSince1970: from)...Date(timeIntervalSince1970: to))
        .chartYScale(domain: bottom...top)
        .frame(height: 120)
    }
}

/// A cam picture full screen: pinch to zoom, drag to pan, double-tap to zoom in or back out.
struct ZoomImage: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            AsyncImage(url: url) { img in img.resizable().scaledToFit() } placeholder: { ProgressView().tint(.white) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scaleEffect(scale)
                .offset(offset)
                .contentShape(Rectangle())
                .gesture(MagnifyGesture()
                    .onChanged { scale = min(8, max(1, baseScale * $0.magnification)) }
                    .onEnded { _ in
                        baseScale = scale
                        if scale == 1 { offset = .zero; baseOffset = .zero }
                    }
                    .simultaneously(with: DragGesture()
                        .onChanged { g in
                            guard scale > 1 else { return }
                            offset = CGSize(width: baseOffset.width + g.translation.width, height: baseOffset.height + g.translation.height)
                        }
                        .onEnded { _ in baseOffset = offset }))
                .onTapGesture(count: 2) {
                    withAnimation {
                        if scale > 1 { scale = 1; offset = .zero; baseOffset = .zero } else { scale = 3 }
                        baseScale = scale
                    }
                }
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent).tint(Color.black.opacity(0.5))
                .padding()
        }
    }
}

/// What a cam chart's colored bands mean, wrapped onto as many lines as it takes.
private struct BandLegend: View {
    let bands: [CamBand]

    var body: some View {
        let rows = stride(from: 0, to: bands.count, by: 3).map { Array(bands[$0..<min($0 + 3, bands.count)]) }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(rows.indices, id: \.self) { i in
                HStack(spacing: 10) {
                    ForEach(rows[i]) { b in
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2).fill(Color(hex: b.color).opacity(min(1, b.opacity * 2.5)))
                                .frame(width: 10, height: 10)
                            Text(b.label)
                        }
                    }
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}
