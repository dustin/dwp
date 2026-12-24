import DwpFeed
import SwiftUI
#if os(watchOS)
import WatchKit
#endif

/// Quick messages from a run (live/app_live.py): the rider's list, a tap to
/// send. A normal one waits `undoFor` seconds with Undo first; an urgent one
/// needs a hold of `hold` seconds and goes at once. The watch shows this as a
/// run page, the phone in a sheet from its run screen. LiveSender sends it
/// with the next batch, now, and keeps resending until dwp-api has it.
struct QuickMessagesView: View {
    @EnvironmentObject var live: LiveSender
    let messages: [QuickMessage]
    /// While Water Lock is on (watch): taps don't reach the page.
    var locked = false
    /// Whether to lead with Where you're headed. The watch puts that on its
    /// Stop page instead (dwp #134), so it passes false.
    var destination = true
    /// Where the wind is from (the spot's station), for the downwind pick.
    var windFrom: Int?

    static let undoFor = 5.0
    static let hold = 3.0

    @State private var queued: (QuickMessage, Date)?
    @State private var wait: Task<Void, Never>?

    /// Bumped on each pick: the page scrolls back to the top, where Undo
    /// and the sending status are (Dustin: picking one low in the list left
    /// Undo off screen).
    @State private var picked = 0

    var body: some View {
        ScrollViewReader { scroller in
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear.frame(height: 0).id("top")
                if destination { DestinationRow(locked: locked, windFrom: windFrom) }
                Text("Message").font(.headline)
                #if os(iOS)
                if Pairing.watchLive {
                    Text("Your watch is sharing this run live: send messages from the watch.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                #endif
                if locked {
                    Text("Turn the crown to unlock, then pick one.").font(.footnote).foregroundStyle(.secondary)
                }
                if case let (q, at)? = queued {
                    TimelineView(.periodic(from: .now, by: 0.5)) { tl in
                        let left = max(0, Int((Self.undoFor - tl.date.timeIntervalSince(at)).rounded(.up)))
                        HStack {
                            Text("Sending “\(q.text)” in \(left) s").font(.footnote)
                            Spacer()
                            Button("Undo") { cancel() }.tint(.orange)
                        }
                    }
                } else if let st = status {
                    Text(st.0).font(.footnote).foregroundStyle(st.1)
                }
                ForEach(messages.filter { !QuickMessage.clean($0.text).isEmpty }) { q in
                    if q.urgent {
                        HoldToSend(message: q) { send(q) }
                    } else {
                        Button { queue(q) } label: {
                            Text(q.text).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, rowPadding)
                        }
                        .disabled(queued != nil)
                    }
                }
                Text("Shown next to you on the live maps; people who follow you get a notification. "
                     + "Urgent ones alert everyone with the app. They alert friends, not 911.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
        }
        .onChange(of: picked) { _, _ in
            withAnimation { scroller.scrollTo("top", anchor: .top) }
        }
        }
    }

    private var rowPadding: CGFloat {
        #if os(watchOS)
        4
        #else
        10
        #endif
    }

    /// What the last message is doing: waiting for signal, or sent.
    private var status: (String, Color)? {
        if let p = live.pending.last {
            return ("“\(p.text)” goes as soon as there's signal" + (live.refused.map { " (\($0))" } ?? ""), .orange)
        }
        if let s = live.lastSaid { return ("Sent: \(OutText.said(s))", .green) }
        return nil
    }

    private func queue(_ q: QuickMessage) {
        queued = (q, Date())
        picked += 1
        // The wait goes on if the page goes off screen: it sends then, so it
        // holds LiveSender itself rather than this view's environment.
        let sender = live
        wait = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.undoFor))
            guard !Task.isCancelled else { return }
            Self.say(q, with: sender)
            queued = nil
        }
    }

    private func cancel() {
        wait?.cancel()
        queued = nil
    }

    private func send(_ q: QuickMessage) {
        Self.say(q, with: live)
        picked += 1
    }

    private static func say(_ q: QuickMessage, with live: LiveSender) {
        live.say(q)
        #if os(watchOS)
        WKInterfaceDevice.current().play(q.urgent ? .notification : .success)
        #endif
    }
}

/// Where the rider means to finish (#62), on the watch's Stop page and the
/// phone's run screen: followers see it with an ETA. A run starts with the
/// one last picked from the same beach; a tap lists the beaches nearest
/// first, with the nearest one downwind marked and in view.
struct DestinationRow: View {
    @ObservedObject private var recorder = Recorder.shared
    var locked = false
    var windFrom: Int?
    @State private var picking = false

    /// On the phone while the watch shares the run: set it on the watch.
    private var watchIsLive: Bool {
        #if os(iOS)
        Pairing.watchLive
        #else
        false
        #endif
    }

    var body: some View {
        Button { picking = true } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Heading to").font(.caption2).foregroundStyle(.secondary)
                    Text(recorder.record?.header.destination?.name ?? "Not set").font(.headline)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
        }
        .disabled(locked || recorder.record == nil || watchIsLive)
        .sheet(isPresented: $picking) {
            let here = recorder.position
            DestinationList(current: recorder.record?.header.destination,
                            choices: Beach.destinations(near: here), routes: Beach.routeChoices(near: here),
                            suggested: Beach.downwind(near: here, toward: Beach.toward(
                                course: Beach.course(recorder.record?.fixes ?? []), windFrom: windFrom))?.name,
                            here: here) { d in
                recorder.setDestination(d)
                picking = false
            }
        }
    }
}

struct DestinationList: View {
    let current: Destination?
    let choices: [Beach]
    /// Routes starting near here (#160): a route's finish, guided along it.
    var routes: [Routes.Route] = []
    /// The nearest beach downwind: marked, and scrolled to.
    let suggested: String?
    let here: (lat: Double, lon: Double)?
    let pick: (Destination?) -> Void

    var body: some View {
        ScrollViewReader { scroll in
            List {
                Button { pick(nil) } label: { row("None", nil, current == nil) }
                ForEach(choices, id: \.name) { b in
                    Button { pick(Destination(b)) } label: {
                        row(b.name, here.map { Geo.meters($0.lat, $0.lon, b.lat, b.lon) },
                            current?.name == b.name && current?.route == nil,
                            note: b.name == suggested ? "Downwind" : nil)
                    }
                    .id(b.name)
                    .listRowBackground(b.name == suggested ? Color.accentColor.opacity(0.3) : nil)
                }
                // Routes starting near here (#160), last under their own heading.
                if !routes.isEmpty {
                    Section("Courses") {
                        ForEach(routes) { r in
                            Button { pick(Destination(r)) } label: {
                                row("\(r.finish.name ?? r.name) · \(r.name)",
                                    here.map { Geo.meters($0.lat, $0.lon, r.finish.lat, r.finish.lon) }, current?.route == r.route,
                                    note: "Guided course")
                            }
                        }
                    }
                }
            }
            .onAppear { if let s = current?.name ?? suggested { scroll.scrollTo(s, anchor: .center) } }
        }
        .navigationTitle("Heading to")
    }

    private func row(_ name: String, _ m: Double?, _ on: Bool, note: String? = nil) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                if let note { Text(note).font(.caption2).foregroundStyle(.secondary) }
            }
            Spacer()
            if let m {
                let (n, u) = Geo.distance(m)
                Text("\(n) \(u)").foregroundStyle(.secondary).font(.footnote)
            }
            if on { Image(systemName: "checkmark").foregroundStyle(.tint) }
        }
    }
}

/// An urgent message: hold to send, the bar fills as you hold.
private struct HoldToSend: View {
    let message: QuickMessage
    let action: () -> Void
    @State private var progress = 0.0

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().stroke(Color.red, lineWidth: 3)
            GeometryReader { g in Capsule().fill(Color.red.opacity(0.6)).frame(width: g.size.width * progress) }
            Text("Hold: \(message.text)").font(.headline).foregroundStyle(.white)
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .clipShape(Capsule())
        .contentShape(Capsule())
        .accessibilityElement()
        .accessibilityLabel("Send \(message.text) to everyone")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
        .onLongPressGesture(minimumDuration: QuickMessagesView.hold) {
            action()
        } onPressingChanged: { pressing in
            withAnimation(pressing ? .linear(duration: QuickMessagesView.hold) : .easeOut(duration: 0.2)) {
                progress = pressing ? 1 : 0
            }
        }
    }
}
