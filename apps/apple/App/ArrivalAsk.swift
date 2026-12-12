import SwiftUI

/// "Tell me when they're close" from the watch (#76), on a rider's Out now
/// page: the same ask as the phone's bell, shared through dwp-api, so it
/// works with only the watch.
struct ArrivalButton: View {
    @ObservedObject private var alerts = LiveAlerts.shared
    let rider: String
    /// The run has a destination: without one there's no ETA to go by.
    let hasDestination: Bool
    @State private var editing = false

    var body: some View {
        let a = alerts.ask(rider)
        Button { editing = true } label: {
            Label(a.map { $0.times + " · " + ($0.every ? "every run" : "today") } ?? "Tell me when close",
                  systemImage: a == nil ? "bell" : "bell.fill")
                .font(.footnote.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .tint(a == nil ? .gray : .blue)
        .buttonStyle(.borderedProminent)
        .sheet(isPresented: $editing) { ArrivalAskSheet(rider: rider, hasDestination: hasDestination) }
    }
}

/// Any number of times out, today or every run.
private struct ArrivalAskSheet: View {
    @ObservedObject private var alerts = LiveAlerts.shared
    @Environment(\.dismiss) private var dismiss
    let rider: String
    let hasDestination: Bool
    @State private var minutes: Set<Int> = [15]
    @State private var every = false

    var body: some View {
        let asked = alerts.ask(rider)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(rider.capitalized)'s close").font(.headline)
                Text(hasDestination ? "Minutes from the destination"
                     : "No destination on this run yet. Alerts start once one is set.")
                    .font(.caption2).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
                    ForEach(LiveAlerts.minuteChoices, id: \.self) { m in
                        let on = minutes.contains(m)
                        Button {
                            if on { minutes.remove(m) } else { minutes.insert(m) }
                        } label: {
                            Text("\(m)").font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 30)
                                .background(Capsule().fill(on ? Color.blue : Color.gray.opacity(0.3)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                Picker("When", selection: $every) {
                    Text("Today").tag(false)
                    Text("Every run").tag(true)
                }
                .pickerStyle(.navigationLink)
                Button(asked == nil ? "Notify me" : "Update") {
                    alerts.setAsk(rider, minutes: Array(minutes), every: every)
                    dismiss()
                }
                .buttonStyle(.borderedProminent).tint(.blue)
                .disabled(minutes.isEmpty)
                if asked != nil {
                    Button("Stop", role: .destructive) {
                        alerts.setAsk(rider, minutes: [], every: false)
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            if let a = asked { minutes = Set(a.minutes); every = a.every }
        }
    }
}
