import DwpFeed
import DwpUI
import SwiftUI

// Buoys, shared by the watch app and the iPhone app (dwp #87): every view
// leads with the dominant swell (height, period, direction), then kJ and
// whether it's building, then the spectrum. Every reading shows its age.

/// The web's direction colors (d3.interpolateSinebow over 0-360°,
/// web/lib/components/spectrum.js directionColor), so a swell is the same
/// color here as on downwind.pro.
func directionColor(_ deg: Int) -> Color {
    let t = (0.5 - Double((deg % 360 + 360) % 360) / 360) * Double.pi
    func c(_ x: Double) -> Double { let s = sin(x); return s * s }
    return Color(red: c(t), green: c(t + Double.pi / 3), blue: c(t + 2 * Double.pi / 3))
}

extension SwellTrend {
    var color: Color {
        switch self {
        case .up: return .green
        case .down: return .orange
        case .steady: return .secondary
        }
    }
}

enum BuoyText {
    /// "8.9 ft 14 s NW 309°"
    static func line(_ h: Double?, _ p: Double?, _ d: Int?) -> String {
        [h.map { String(format: "%.1f ft", $0) }, p.map { "\(Int($0.rounded())) s" },
         d.map { "\(Compass.name($0)) \($0)°" }]
            .compactMap { $0 }.joined(separator: " ")
    }

    static func dominant(_ b: Buoy) -> String { line(b.heightFt, b.period, b.dir) }
}

/// A colored dot for a direction.
struct DirDot: View {
    let dir: Int?
    var size: CGFloat = 8

    var body: some View {
        Circle().fill(dir.map(directionColor) ?? .secondary).frame(width: size, height: size)
    }
}

/// "2172 kJ ↓", the arrow colored by the trend.
struct KJLabel: View {
    let buoy: Buoy

    var body: some View {
        if let kj = buoy.kj {
            HStack(spacing: 2) {
                Text("\(kj) kJ").foregroundStyle(.yellow)
                if let t = buoy.swellTrend { Text(t.arrow).foregroundStyle(t.color) }
            }
        }
    }
}

/// "↓ dropping · 3364 kJ 6 h ago"
struct TrendLine: View {
    let buoy: Buoy

    var body: some View {
        if let t = buoy.swellTrend {
            Text([("\(t.arrow) \(t.word)"), buoy.kjThen.map { "\($0) kJ 6 h ago" }]
                .compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(t.color)
        }
    }
}

// MARK: - Spectrum

/// Energy by period, long periods on the left, each bar colored by the
/// direction its energy comes from (the web's spectrum, frequency axis).
struct SpectrumBars: View {
    let spectrum: Spectrum
    var axis = false

    private static let ticks: [Double] = [20, 14, 10, 7, 5]
    private static let axisHeight: CGFloat = 12

    var body: some View {
        let bins = spectrum.parsed
        let lo = Spectrum.freqRange.lowerBound, hi = Spectrum.freqRange.upperBound
        let top = max(bins.map(\.energy).max() ?? 0, 1e-9)
        VStack(spacing: 2) {
            Canvas { ctx, size in
                guard !bins.isEmpty else { return }
                let step = bins.count > 1 ? (bins[1].freq - bins[0].freq) : 0.005
                for b in bins {
                    let x0 = (b.freq - step / 2 - lo) / (hi - lo) * size.width
                    let w = max(step / (hi - lo) * size.width - 1, 1)
                    let h = b.energy / top * size.height
                    ctx.fill(Path(CGRect(x: x0, y: size.height - h, width: w, height: h)),
                             with: .color(directionColor(b.dir)))
                }
                ctx.fill(Path(CGRect(x: 0, y: size.height - 0.5, width: size.width, height: 0.5)),
                         with: .color(.secondary.opacity(0.6)))
            }
            if axis {
                GeometryReader { g in
                    ForEach(Self.ticks, id: \.self) { p in
                        Text(p == Self.ticks.first ? "\(Int(p)) s" : "\(Int(p))")
                            .font(.system(size: 9)).foregroundStyle(.secondary)
                            .fixedSize()
                            .position(x: (1 / p - lo) / (hi - lo) * g.size.width, y: Self.axisHeight / 2)
                    }
                }
                .frame(height: Self.axisHeight)
            }
        }
        .accessibilityLabel("Spectrum")
    }
}

// MARK: - Rows and lists

/// One buoy in a list: name and kJ with its trend, the dominant swell, its
/// age, and (when there's room) a small spectrum. Offline: says since when.
struct BuoyRow: View {
    let buoy: Buoy
    let now: Date
    var spectrum = true

    var body: some View {
        if buoy.isOffline(now: now) {
            HStack {
                Text(buoy.label).font(.footnote.weight(.semibold))
                Spacer()
                Text(buoy.stamp.map { "offline since \(Freshness.ago($0, now: now))" } ?? "offline")
                    .font(.footnote).foregroundStyle(WindClass.nogo.color)
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(buoy.label).font(.footnote.weight(.semibold))
                    Spacer()
                    KJLabel(buoy: buoy).font(.footnote.weight(.semibold))
                }
                HStack(spacing: 4) {
                    DirDot(dir: buoy.dir)
                    Text(BuoyText.dominant(buoy)).font(.footnote)
                }
                if let stamp = buoy.stamp {
                    HStack(spacing: 0) {
                        Text(Freshness.agoAndClock(stamp, now: now))
                        if let t = buoy.swellTrend, t != .steady {
                            Text(" · \(t.word)").foregroundStyle(t.color)
                        }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                }
                if spectrum, let s = buoy.spectrum {
                    SpectrumBars(spectrum: s).frame(height: 24).padding(.top, 2)
                }
            }
        }
    }
}

/// Every live buoy (buoys.json), offline ones last; tap one for its page.
struct BuoyList: View {
    @EnvironmentObject var store: Store
    let now: Date

    var body: some View {
        let all = store.buoys?.buoys ?? []
        let live = all.filter { !$0.isOffline(now: now) }, off = all.filter { $0.isOffline(now: now) }
        VStack(alignment: .leading, spacing: 8) {
            if all.isEmpty {
                Text(store.loading ? "Loading buoys…" : "No buoy data yet").foregroundStyle(.secondary)
            }
            ForEach(live + off) { b in
                NavigationLink {
                    BuoyPage(site: b.site)
                } label: {
                    BuoyRow(buoy: b, now: now).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if os(iOS)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
                #else
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.2)))
                #endif
            }
        }
    }
}

/// The Buoys screen: the list, scrolling, with its own clock for ages.
struct BuoysScreen: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { tl in
            ScrollView {
                BuoyList(now: tl.date).padding(.horizontal, SpotPage.inset)
            }
        }
        .navigationTitle("Buoys")
    }
}

// MARK: - A buoy's page

/// One buoy: the dominant swell big, kJ and its trend, the spectrum, the
/// last 24 h of kJ, its swells; on the phone a link to its web page.
/// Reads the buoy from the store by site, so it stays current.
struct BuoyPage: View {
    @EnvironmentObject var store: Store
    let site: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { tl in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if let b = store.buoys?.buoy(site) {
                        content(b, now: tl.date)
                    } else {
                        ProgressView()
                    }
                }
                .padding(.horizontal, SpotPage.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle(store.buoys?.buoy(site)?.label ?? "Buoy")
    }

    @ViewBuilder
    private func content(_ b: Buoy, now: Date) -> some View {
        #if os(iOS)
        if let w = b.where { Text(w).font(.footnote).foregroundStyle(.secondary) }
        #endif
        // Buoys report every 30-60 min and reach us hours late: an age, not a warning.
        if let stamp = b.stamp {
            Text(Freshness.agoAndClock(stamp, now: now)).font(.caption2).foregroundStyle(.secondary)
        }
        if b.isOffline(now: now) {
            Text(b.stamp.map { "Offline since \(Freshness.ago($0, now: now))" } ?? "Offline")
                .foregroundStyle(WindClass.nogo.color)
        } else {
            HStack(spacing: 6) {
                DirDot(dir: b.dir, size: 12)
                Text(BuoyText.line(b.heightFt, b.period, nil))
                    .font(.system(size: big, weight: .semibold, design: .rounded))
            }
            HStack(spacing: 4) {
                if let d = b.dir { Text("\(Compass.name(d)) \(d)°") }
                if let kj = b.kj { Text("· \(kj) kJ").foregroundStyle(.yellow) }
            }
            .font(.footnote)
            TrendLine(buoy: b).font(.footnote.weight(.semibold))
            if let s = b.spectrum {
                Divider()
                Text("Spectrum").font(.headline)
                SpectrumBars(spectrum: s, axis: true).frame(height: spectrumHeight)
                Text("as of \(FeedTime.clock(s.stamp))").font(.caption2).foregroundStyle(.secondary)
            }
            if let h = b.kjHistory, h.count > 1 {
                Divider()
                Text("kJ, last 24 h").font(.headline)
                Sparkline(h.map { Double($0.kj) }, color: .yellow).frame(height: kjHeight)
                HStack {
                    Text(FeedTime.clock(h[0].stamp))
                    Spacer()
                    Text("\(h.map(\.kj).min() ?? 0)–\(h.map(\.kj).max() ?? 0) kJ")
                    Spacer()
                    Text("now")
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            if !b.otherSwells.isEmpty {
                Divider()
                Text("Swells").font(.headline)
                ForEach(b.otherSwells, id: \.self) { s in
                    HStack(spacing: 4) {
                        DirDot(dir: s.dir)
                        Text(BuoyText.line(s.heightFt, s.period, s.dir))
                        if let kj = s.kj { Text("(\(kj) kJ)").foregroundStyle(.secondary) }
                    }
                    .font(.footnote)
                }
            }
        }
        #if os(iOS)
        if let url = URL(string: "https://downwind.pro/buoy/\(b.site).html") {
            Link("Full page on downwind.pro", destination: url).font(.footnote).padding(.top, 8)
        }
        #endif
    }

    #if os(watchOS)
    private let big: CGFloat = 24, spectrumHeight: CGFloat = 60, kjHeight: CGFloat = 36
    #else
    private let big: CGFloat = 34, spectrumHeight: CGFloat = 140, kjHeight: CGFloat = 80
    #endif
}

// MARK: - A spot page's buoys

/// A spot page's buoys (Maliko's): each a row with kJ, trend and spectrum
/// (from buoys.json when it has the buoy), tapping through to its page.
struct SwellSection: View {
    @EnvironmentObject var store: Store
    let buoys: [Buoy]
    let now: Date

    var body: some View {
        Text("Swell").font(.headline)
        ForEach(buoys) { b in
            // The fuller buoys.json entry when it's as new as the spot file's.
            let full = store.buoys?.buoy(b.site).flatMap { f -> Buoy? in (f.stamp ?? "") >= (b.stamp ?? "") ? f : nil }
            if let full {
                NavigationLink {
                    BuoyPage(site: b.site)
                } label: {
                    BuoyRow(buoy: full, now: now).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                BuoyRow(buoy: b, now: now)
            }
        }
    }
}
