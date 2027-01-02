import DwpFeed
import SwiftUI

// MARK: - Views

/// Everyone out, nearest first.
struct WhosOutPage: View {
    @ObservedObject private var out = WhosOut.shared
    @Environment(\.scenePhase) private var phase
    /// The page on screen. Not onAppear: the paged TabView builds its
    /// neighbors too, which started GPS, compass and polling from the page
    /// next door.
    @Binding var page: String
    private var active: Bool { page == "out" }
    @State private var starting: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                let rows = out.rows(now: tl.date)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Out now").font(.headline)
                            Spacer()
                            if out.failing { Text("Can't update").font(.caption2).foregroundStyle(.yellow) }
                        }
                        if rows.isEmpty {
                            Text(out.polledAt == nil && out.board.asOf == nil ? "Updating…" : "Nobody's out.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if out.position == nil && !rows.isEmpty {
                            Text("Finding where you are…").font(.caption2).foregroundStyle(.secondary)
                        }
                        ForEach(rows) { r in
                            NavigationLink(value: r.id) { OutRowView(row: r, heading: out.heading) }
                                .buttonStyle(.plain)
                        }
                        let escorts = out.escortRows(now: tl.date)
                        if !escorts.isEmpty {
                            Text("Escorts").font(.caption2.bold()).foregroundStyle(.secondary).padding(.top, 4)
                            ForEach(escorts) { e in
                                NavigationLink(value: EscortView.prefix + e.id) { EscortRowView(row: e, heading: out.heading) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }
            .navigationDestination(for: String.self) { id in
                if id.hasPrefix(EscortView.prefix) {
                    EscortView(session: String(id.dropFirst(EscortView.prefix.count)))
                } else {
                    RiderView(id: id)
                }
            }
        }
        .onAppear { if active { begin() } }
        .onDisappear { end() }
        .onChange(of: active) { _, a in a ? begin() : end() }
        .onChange(of: phase) { _, p in
            if p == .active, active { begin() }
        }
    }
}

extension WhosOutPage {
    /// Once the swipe has settled: starting GPS and the compass mid-swipe
    /// made the page stutter (it showed the cached list meanwhile).
    private func begin() {
        starting?.cancel()
        starting = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { out.start() }
        }
    }

    /// 20 s later: paging past Out now on the way to another page
    /// restarted GPS, compass and polling each time (the profile showed it
    /// on every pass). Going to the background stops it at once
    /// (DwpWatchApp).
    private func end() {
        starting?.cancel()
        starting = Task {
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { out.stop() }
        }
    }
}

/// An escort (#68), like a rider's row: which way, its icon and title,
/// who it's with, where, and how far. Tap for EscortView.
struct EscortRowView: View {
    let row: EscortRow
    let heading: Double?

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Pointer(bearing: row.bearing, heading: heading, color: .gray)
                Text(row.escort.icon).font(.system(size: 13))
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.escort.title).font(.system(size: 15, weight: .bold)).lineLimit(1)
                if let w = row.escort.with {
                    Text(w).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Text([row.place, "\(OutText.age(row.age)) ago"].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 2)
            if let m = row.meters {
                let d = Geo.distance(m)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(d.0).font(.system(size: 15, weight: .bold).monospacedDigit())
                    Text(d.1).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.05)))
        .opacity(row.age > 120 ? 0.6 : 1)
    }
}

/// One escort, big, like RiderView: which way and how far, and where.
struct EscortView: View {
    static let prefix = "escort:"
    @ObservedObject private var out = WhosOut.shared
    @ObservedObject private var prefs = WatchPrefs.shared
    let session: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            if let e = out.escortRows(now: tl.date).first(where: { $0.id == session }) {
                ScrollView {
                    VStack(spacing: 4) {
                        HStack {
                            Text("\(e.escort.icon) \(e.escort.title)").font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                            Spacer()
                            Text(OutText.age(e.age) + " ago").font(.caption2)
                                .foregroundStyle(e.age > 60 ? .yellow : .secondary)
                        }
                        Pointer(bearing: e.bearing, heading: out.heading, color: .gray)
                            .frame(width: 96, height: 96)
                        if let m = e.meters {
                            let d = Geo.distance(m)
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text(d.0).font(.system(size: 30, weight: .bold).monospacedDigit())
                                Text(d.1).font(.footnote).foregroundStyle(.secondary)
                            }
                            if let b = e.bearing {
                                Text("\(Geo.compass(b)) (\(Int(b.rounded()))°) of you").font(.caption2).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Finding where you are…").font(.footnote).foregroundStyle(.secondary)
                        }
                        if let p = e.place { Text(p).font(.footnote).multilineTextAlignment(.center) }
                        if let w = e.escort.with { Text(w).font(.footnote.bold()).multilineTextAlignment(.center) }
                        // Its messages show during a run when it's in your crews.
                        EscortCrewBadge(name: e.escort.name).padding(.top, 4)
                    }
                }
            } else {
                Text("That escort isn't sharing any more.").font(.footnote)
            }
        }
    }
}

/// An escort in one of the rider's crews: its messages reach them during a
/// run (unified messages: the crews decide, nothing is trusted by hand).
struct EscortCrewBadge: View {
    @ObservedObject private var alerts = LiveAlerts.shared
    let name: String

    var body: some View {
        if alerts.crewRiders.contains(name.lowercased()) {
            Label("Crew", systemImage: "person.3.fill")
                .font(.footnote).foregroundStyle(.blue)
        }
    }
}

/// Guess where a rider is going (#136), as on the phone's live run page:
/// only this watch sees it, for this run.
struct GuessButton: View {
    let row: OutRow
    @State private var picking = false

    var body: some View {
        Button { picking = true } label: {
            Label(row.picked ? "Change guess" : "Guess destination",
                  systemImage: "mappin.and.ellipse")
                .font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .tint(row.picked ? .yellow : .gray)
        .buttonStyle(.borderedProminent)
        .sheet(isPresented: $picking) { GuessSheet(id: row.id) }
    }
}

/// Where's Walter going? Beaches the way they're heading first, with how
/// far; the rider's own at the top puts it back.
private struct GuessSheet: View {
    @ObservedObject private var out = WhosOut.shared
    @Environment(\.dismiss) private var dismiss
    let id: String

    var body: some View {
        NavigationStack { content }
    }

    @ViewBuilder private var content: some View {
        if let r = out.rider(id) {
            let shown = r.shown(out.picks, now: Date().timeIntervalSince1970)
            let own = r.destination
            let choices = DestinationOverrides.choices(r.recent).filter { $0.beach.name != own?.name }.prefix(15)
            List {
                Section {
                    Button { choose(nil, r) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(own?.name ?? "None")
                                Text(own == nil ? "\(r.rider) hasn't set one" : "\(r.rider)'s pick")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !shown.picked { Image(systemName: "checkmark") }
                        }
                    }
                    ForEach(choices) { c in
                        Button { choose(Destination(c.beach), r) } label: {
                            HStack {
                                Text(c.beach.name).lineLimit(2)
                                Spacer()
                                if shown.picked, shown.destination?.name == c.beach.name {
                                    Image(systemName: "checkmark").foregroundStyle(.yellow)
                                }
                                Text(Self.away(c)).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                } header: {
                    Text("Only you see this").textCase(nil)
                } footer: {
                    Text("Ahead of them first. Lasts for this run.")
                }
            }
            .navigationTitle("Going to")
        } else {
            Text("They aren't out any more.").font(.footnote)
        }
    }

    private func choose(_ d: Destination?, _ r: OutRider) {
        out.pick(d, for: r.rider, session: r.session)
        dismiss()
    }

    /// "2.1 km", or "1.3 km back" for one behind them.
    static func away(_ c: DestinationOverrides.Choice) -> String {
        let (n, unit) = Geo.distance(c.meters)
        return "\(n) \(unit)" + (c.ahead ? "" : " back")
    }
}

struct OutRowView: View {
    let row: OutRow
    let heading: Double?

    var body: some View {
        HStack(spacing: 8) {
            Pointer(bearing: row.bearing, heading: heading, color: row.needsHelp ? .red : RiderColor.of(row.rider))
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.rider).font(.system(size: 15, weight: .bold))
                if let m = row.message {
                    Text(OutText.said(m)).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(m.urgent ? .red : .primary).lineLimit(2)
                }
                Text(OutText.line(row)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                if let to = row.heading {
                    Text(to).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(row.picked ? .yellow : .primary)  // this watch's guess (#136)
                }
            }
            Spacer(minLength: 2)
            if let m = row.meters {
                let d = Geo.distance(m)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(d.0).font(.system(size: 15, weight: .bold).monospacedDigit())
                    Text(d.1).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 12).fill(row.needsHelp ? Color.red.opacity(0.3) : Color.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.red, lineWidth: row.needsHelp ? 2 : 0))
        .opacity((row.ended || row.replayOf != nil) && !row.needsHelp ? 0.5 : 1)
    }
}

/// One rider, big: which way and how far, where, how fast.
struct RiderView: View {
    @ObservedObject private var out = WhosOut.shared
    /// The row's id: rider/session.
    let id: String
    private var rider: String { String(id.split(separator: "/").first ?? "") }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            if let r = out.rows(now: tl.date).first(where: { $0.id == id }) {
                ScrollView {
                    VStack(spacing: 4) {
                        HStack {
                            Text(rider).font(.headline)
                            Spacer()
                            Text(OutText.age(r.age) + " ago").font(.caption2)
                                .foregroundStyle(r.age > 60 ? .yellow : .secondary)
                        }
                        if let m = r.message {
                            Text(OutText.said(m)).font(.system(size: 15, weight: .bold))
                                .foregroundStyle(m.urgent ? .red : .primary).multilineTextAlignment(.center)
                        }
                        Pointer(bearing: r.bearing, heading: out.heading, color: r.needsHelp ? .red : RiderColor.of(rider))
                            .frame(width: 96, height: 96)
                        if let m = r.meters {
                            let d = Geo.distance(m)
                            HStack(alignment: .firstTextBaseline, spacing: 2) {
                                Text(d.0).font(.system(size: 30, weight: .bold).monospacedDigit())
                                Text(d.1).font(.footnote).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Finding where you are…").font(.footnote).foregroundStyle(.secondary)
                        }
                        Text(OutText.place(r))
                            .font(.footnote).multilineTextAlignment(.center)
                        if let to = r.heading {
                            Text(to).font(.footnote.bold()).multilineTextAlignment(.center)
                                .foregroundStyle(r.picked ? .yellow : .primary)
                        }
                        if r.picked {
                            Text("Your guess · \(rider) set \(r.ridersDestination?.name ?? "none")")
                                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        Text(OutText.facts(r)).font(.caption2).foregroundStyle(.secondary)
                        if r.replayOf == nil && !r.ended {
                            GuessButton(row: r).padding(.top, 4)  // #136
                            ArrivalButton(rider: rider, hasDestination: r.heading != nil)  // #76
                        }
                    }
                }
            } else {
                Text("\(rider) isn't out any more.").font(.footnote)
            }
        }
    }
}
