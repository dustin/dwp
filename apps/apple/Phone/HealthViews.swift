import DwpFeed
import SwiftUI

// The You page's Health sections (HealthExtras.swift): whether it's on and
// when it last looked, Send older workouts with its progress, the last two
// weeks of workouts with where each stands, and All workouts by month.
// Everything is drawn from the saved log, never from Health itself.

struct HealthSections: View {
    @ObservedObject private var health = HealthExtras.shared
    @State private var asking = false

    var body: some View {
        let recent = health.log.sorted.filter { $0.start > Date().addingTimeInterval(-HealthExtras.lookback) }
        let counts = health.log.counts(runs: health.runs)
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Health")
                    Text(statusLine).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if health.working { ProgressView() } else {
                    Button("Check now") { Task { await health.step() } }
                }
            }
            if let b = health.log.backfill {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Sending older workouts")
                        Spacer()
                        Button("Stop", role: .cancel) { health.cancelOlder() }.font(.footnote)
                    }
                    Text(b.total > 0 ? "\(b.done) of \(b.total)\(since(b.since))" : "Looking…\(since(b.since))")
                        .font(.footnote).foregroundStyle(.secondary)
                    ProgressView(value: Double(b.done), total: Double(max(b.total, 1)))
                }
            } else {
                Button("Send older workouts…") { asking = true }
                    .confirmationDialog("Send older workouts that go with a run", isPresented: $asking) {
                        Button("Last 30 days") { health.sendOlder(days: 30) }
                        Button("Last 90 days") { health.sendOlder(days: 90) }
                        Button("Last year") { health.sendOlder(days: 365) }
                        Button("All of them") { health.sendOlder(days: nil) }
                    }
            }
        } header: {
            Text("Health")
        } footer: {
            Text("The last two weeks are checked every time. " + Self.summary(counts))
        }
        Section {
            if recent.isEmpty {
                Text("No water workouts in Health in the last two weeks.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(recent) { WorkoutRow(item: $0, runs: health.runs) }
            if health.log.items.count > recent.count {
                NavigationLink("All workouts (\(health.log.items.count))") { AllWorkoutsView() }
            }
        } header: {
            Text("Workouts")
        } footer: {
            Text("\"Waiting for the site\" clears after the next publish, usually within the hour.")
        }
    }

    private var statusLine: String {
        guard health.asked || health.log.checked != nil else { return "Not asked yet" }
        guard let c = health.log.checked else { return "On" }
        return "On · checked \(c.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))"
    }

    private func since(_ d: Date) -> String {
        d == .distantPast ? " · all of them" : " · back to \(d.formatted(.iso8601.year().month().day()))"
    }

    static func summary(_ c: [HealthLog.State: Int]) -> String {
        [(HealthLog.State.onRun, "on runs"), (.waitingForSite, "waiting for the site"),
         (.toSend, "waiting to send"), (.noRun, "no run")]
            .compactMap { s, label in (c[s] ?? 0) > 0 ? "\(c[s]!) \(label)" : nil }
            .joined(separator: " · ")
    }
}

struct WorkoutRow: View {
    let item: HealthLog.Item
    let runs: RunWindows

    var body: some View {
        let state = HealthLog.state(item, runs: runs)
        let (icon, color, text) = Self.look(state, run: runs.run(start: item.start, end: item.end)?.label)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(icon).foregroundStyle(color).frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.start.formatted(.dateTime.weekday(.abbreviated).year().month(.twoDigits).day(.twoDigits)
                    .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                Text(text).font(.footnote).foregroundStyle(color)
                if !item.chips.isEmpty {
                    Text(item.chips.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let s = item.source { Text(s).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    static func look(_ s: HealthLog.State, run: String?) -> (String, Color, String) {
        switch s {
        case .onRun: return ("✓", .green, run.map { "On run · \($0)" } ?? "On run")
        case .waitingForSite: return ("⏳", .orange, "Sent · waiting for the site")
        case .toSend: return ("↑", .blue, "Waiting to send")
        case .noRun: return ("—", .secondary, "No run at that time")
        }
    }
}

/// Every workout the phone has seen, by month, newest first; months start
/// folded, and "Not on a run" shows only the ones that aren't.
struct AllWorkoutsView: View {
    @ObservedObject private var health = HealthExtras.shared
    @State private var open: Set<String> = []
    @State private var notOnRun = false

    var body: some View {
        let months = health.log.months(runs: health.runs)
        List {
            Toggle("Not on a run", isOn: $notOnRun)
            ForEach(months, id: \.month) { m in
                let items = notOnRun ? m.items.filter { HealthLog.state($0, runs: health.runs) != .onRun } : m.items
                if !items.isEmpty {
                    DisclosureGroup(isExpanded: Binding(
                        get: { notOnRun || open.contains(m.month) },
                        set: { if $0 { open.insert(m.month) } else { open.remove(m.month) } })) {
                        ForEach(items) { WorkoutRow(item: $0, runs: health.runs) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.month)
                            Text(HealthSections.summary(m.counts)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("All workouts")
    }
}
