import DwpFeed
import SwiftUI

// MARK: - Views

/// Everyone out, nearest first.
struct WhosOutPage: View {
    @ObservedObject private var out = WhosOut.shared
    @Environment(\.scenePhase) private var phase
    @State private var visible = false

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
                            NavigationLink(value: r.rider) { OutRowView(row: r, heading: out.heading) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }
            .navigationDestination(for: String.self) { RiderView(rider: $0) }
        }
        .onAppear {
            visible = true
            out.start()
        }
        .onDisappear {
            visible = false
            out.stop()
        }
        .onChange(of: phase) { _, p in
            if p == .active, visible { out.start() }
        }
    }
}

private struct OutRowView: View {
    let row: OutRow
    let heading: Double?

    var body: some View {
        HStack(spacing: 8) {
            Pointer(bearing: row.bearing, heading: heading, color: RiderColor.of(row.rider))
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.rider.capitalized).font(.system(size: 15, weight: .bold))
                Text(OutText.line(row)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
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
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)))
        .opacity(row.ended ? 0.5 : 1)
    }
}

/// One rider, big: which way and how far, where, how fast.
struct RiderView: View {
    @ObservedObject private var out = WhosOut.shared
    let rider: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            if let r = out.rows(now: tl.date).first(where: { $0.rider == rider }) {
                ScrollView {
                    VStack(spacing: 4) {
                        HStack {
                            Text(rider.capitalized).font(.headline)
                            Spacer()
                            Text(OutText.age(r.age) + " ago").font(.caption2)
                                .foregroundStyle(r.age > 60 ? .yellow : .secondary)
                        }
                        Pointer(bearing: r.bearing, heading: out.heading, color: RiderColor.of(rider))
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
                        Text((([r.ended ? "ended, \(r.place)" : r.place] as [String?]) + [r.toward.map { "toward \($0)" }])
                            .compactMap { $0 }.joined(separator: ", "))
                            .font(.footnote).multilineTextAlignment(.center)
                        Text(OutText.facts(r)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("\(rider.capitalized) isn't out any more.").font(.footnote)
            }
        }
    }
}
