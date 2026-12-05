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

    static let undoFor = 5.0
    static let hold = 3.0

    @State private var queued: (QuickMessage, Date)?
    @State private var wait: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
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
    }

    private static func say(_ q: QuickMessage, with live: LiveSender) {
        live.say(q)
        #if os(watchOS)
        WKInterfaceDevice.current().play(q.urgent ? .notification : .success)
        #endif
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
