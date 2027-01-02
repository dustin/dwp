import DwpFeed
import SwiftUI
import WatchKit

// Quick messages you can send with Water Lock on (mockup approved
// 2026-12-25, /mnt/project-files/water-messages/mockup-v2.png). The crown
// moves between the run's pages: up from the run screen are the messages,
// one per page, with Need help at the very top; down are the rest of the
// run pages. Sending:
// - Action button (Ultra): sends the message on screen, with Undo for
//   5 s (press again to undo). On Need help, the first press arms it and a
//   second press within 4 s sends. Anywhere else it drops a pin.
// - Double tap (Series 9 and later, watchOS 11): the Send button's gesture.
// - Unlocked: a big Send button (Need help: hold 3 s).
// - Need help on any watch: hold the crown still on it 3 s, then turn it
//   up steadily; the screen turns red, says it's sending, and the ring fills.
//   Turning back or stopping 2 s resets (Dustin 2026-12-25).

/// What the Action button does right now, and the message waiting out its
/// Undo. RunView says which page is showing; PinIntent asks this on each
/// press, so the button's donated action never changes (no race with page
/// changes).
@MainActor
final class RunMessages: ObservableObject {
    static let shared = RunMessages()

    enum Showing: Equatable {
        case other
        case message(QuickMessage)
        case help(QuickMessage)
    }

    static let undoFor = 5.0
    /// Sent after Need help, it ends the call: the map stops showing it and
    /// everyone who got the alert hears it's over.
    static let cancelHelp = QuickMessage(id: "cancel-help", text: "Need help cancelled")
    /// The second press on Need help must come within this.
    static let confirmWithin = 4.0

    /// The page on screen during a run, as RunView last said.
    var showing: Showing = .other {
        didSet { if showing != oldValue { armedAt = nil } }
    }
    /// A normal message waiting out its Undo: sends at `at + undoFor`.
    @Published private(set) var queued: (message: QuickMessage, at: Date)?
    /// Need help's first press, waiting for the second.
    @Published private(set) var armedAt: Date?
    private var wait: Task<Void, Never>?

    /// The Action button, during a run.
    func press() {
        Self.pressSeen()
        if queued != nil {
            cancel()  // a second press while it waits is Undo
            return
        }
        // A full-screen message is over the pages: the press puts it away,
        // like a tap or the crown, rather than sending or pinning from a
        // page the rider can't see (#250).
        // The land prompt is over them: the press does nothing, so it can't
        // send, pin or arm Need help from a page the rider can't see (#259).
        // The prompt's own buttons answer it.
        if Recorder.shared.landAsk != nil { return }
        let nearby = Nearby.shared
        if let h = nearby.hint(now: Date()), h.full {
            nearby.dismissHint(h.hint.id)
            WKInterfaceDevice.current().play(.click)
            return
        }
        switch showing {
        case .message(let q):
            queue(q)
        case .help(let q):
            if let a = armedAt, Date().timeIntervalSince(a) <= Self.confirmWithin {
                armedAt = nil
                sendNow(q)
            } else {
                armedAt = Date()
                WKInterfaceDevice.current().play(.retry)
                let at = armedAt
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(Self.confirmWithin))
                    if self.armedAt == at { self.armedAt = nil }
                }
            }
        case .other:
            Recorder.shared.dropPin()
        }
    }

    /// When a press of the Action button last reached the app (#250): the
    /// one sure sign it's set to Downwind Pro (Settings › Action Button ›
    /// Workout). Kept on the watch only; StartRunIntent counts too.
    static let seenKey = "action-button-seen"
    static var actionSeen: Bool { UserDefaults.standard.object(forKey: seenKey) != nil }
    static func pressSeen() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: seenKey)
    }

    /// A normal message: Undo for 5 s, then it goes. The wait doesn't
    /// depend on the page staying on screen.
    func queue(_ q: QuickMessage) {
        guard queued == nil else { return }
        queued = (q, Date())
        WKInterfaceDevice.current().play(.click)
        wait = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.undoFor))
            guard !Task.isCancelled else { return }
            self.queued = nil
            self.sendNow(q)
        }
    }

    func cancel() {
        wait?.cancel()
        wait = nil
        if queued != nil { WKInterfaceDevice.current().play(.directionDown) }
        queued = nil
    }

    /// Need help, or a message whose Undo ran out.
    func sendNow(_ q: QuickMessage) {
        LiveSender.shared.say(q)
        WKInterfaceDevice.current().play(q.urgent ? .notification : .success)
    }

    /// Where a message stands, for its page and the run screen's top line.
    static func status(_ q: QuickMessage?, live: LiveSender, now: Date) -> (String, Color)? {
        let text = q.map { QuickMessage.clean($0.text) }
        if let p = live.pending.last(where: { text == nil || $0.text == text }) {
            return (q == nil ? "💬 \(p.text): waiting for signal ⏳" : "⏳ Waiting for signal", .yellow)
        }
        if let s = live.lastSaid, text == nil || s.text == text,
           now.timeIntervalSince1970 - s.t < (q == nil ? 120 : 900) {
            let c = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: s.t))
            let hm = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
            return (q == nil ? "💬 Sent \(hm) ✓" : "✓ Sent \(hm)", .green)
        }
        return nil
    }
}

/// Which watch this is, for the hints on the message pages.
enum WatchKind {
    /// Apple Watch Ultra (the only ones with an Action button): 49 mm,
    /// 205 pt wide or more. watchOS doesn't say whether there's an Action
    /// button, so this goes by screen size.
    static var hasActionButton: Bool { WKInterfaceDevice.current().screenBounds.width >= 205 }

    /// The Action button is on the screen's left: the side away from the
    /// crown. Worn upside down (crown on the left, Settings › General ›
    /// Orientation) it's on the right (#267).
    static var actionOnLeft: Bool { WKInterfaceDevice.current().crownOrientation != .left }

    /// Double tap reaches apps from watchOS 11 (Series 9, Ultra 2 and later).
    static var mayDoubleTap: Bool {
        if #available(watchOS 11.0, *) { return true }
        return false
    }
}

/// One normal message: crown to it, then Action, double tap, or Send.
struct MessagePage: View {
    @EnvironmentObject var live: LiveSender
    @ObservedObject private var messages = RunMessages.shared
    let message: QuickMessage
    let index: Int
    let count: Int
    let locked: Bool
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Message \(index)/\(count)").font(.caption2).foregroundStyle(.secondary)
            // in its own look, as crew-mates will see it
            MessageChip(emoji: message.symbol, text: message.text, tint: message.tint, font: .title3.bold())
            if case let (q, at)? = messages.queued, q.id == message.id {
                Spacer(minLength: 0)
                UndoRing(at: at, now: now, locked: locked) { messages.cancel() }
            } else {
                if case let (s, c)? = RunMessages.status(message, live: live, now: now) {
                    Text(s).font(.footnote).foregroundStyle(c)
                }
                Spacer(minLength: 0)
                send
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 6)
    }

    @ViewBuilder private var send: some View {
        if locked {
            VStack(alignment: .leading, spacing: 1) {
                if WatchKind.hasActionButton {
                    ActionHint(text: "Action to send").foregroundStyle(.orange)
                    // until a press has reached the app, it may not be set up for it (#250)
                    if !RunMessages.actionSeen {
                        Text("Not set up? Settings › Action Button › Workout › Downwind Pro")
                            .foregroundStyle(.yellow).lineLimit(3).minimumScaleFactor(0.8)
                    }
                } else if WatchKind.mayDoubleTap {
                    Text("Double tap to send").foregroundStyle(.cyan)
                    Text("or hold the crown to unlock").foregroundStyle(.secondary)
                } else {
                    Text("Hold the crown to unlock, then tap Send").foregroundStyle(.secondary)
                }
            }
            .font(.caption2)
            // double tap may still work with the screen locked: needs a try on a watch
            DoubleTapSend { messages.queue(message) }
        } else {
            Button { messages.queue(message) } label: {
                Text("Send").font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(message.tint.color).foregroundStyle(message.tint.ink)
            .modifier(PrimaryAction())
        }
    }
}

/// The top page: Need help. Two Action presses, or pause then keep turning
/// the crown up (`spin` 0...1 from RunView), or unlocked, hold 3 s.
struct HelpPage: View {
    @EnvironmentObject var live: LiveSender
    @ObservedObject private var messages = RunMessages.shared
    let message: QuickMessage
    let locked: Bool
    /// How far the "keep turning up" ring has filled, 0...1 (above 0 once it's started).
    let spin: Double
    /// The crown held still long enough that turning up now starts it.
    let ready: Bool
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("🆘 \(message.text)").font(.title3.bold()).foregroundStyle(Color(red: 1, green: 0.36, blue: 0.36))
                .lineLimit(2).minimumScaleFactor(0.7)
            if case let (s, c)? = RunMessages.status(message, live: live, now: now) {
                Text(s).font(.footnote).foregroundStyle(c)
            } else {
                Text("Alerts every rider with the app").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let a = messages.armedAt, now.timeIntervalSince(a) <= RunMessages.confirmWithin {
                ring(1, label: "Again", color: .red)
                ActionHint(text: "Press Action again").font(.caption2).foregroundStyle(.orange)
            } else if !locked, live.lastSaid?.urgent == true || live.pending.last?.urgent == true {
                // sent: take it back for everyone at once (ends the alert on maps, tells who got it)
                Button { messages.sendNow(RunMessages.cancelHelp) } label: {
                    Text("Cancel Need help").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(.gray)
            } else if !locked {
                HoldToSend(message: message) { messages.sendNow(message) }
            } else {
                if WatchKind.hasActionButton {
                    ActionHint(text: "Action twice to send").font(.caption2).foregroundStyle(.orange)
                }
                Text(ready ? "Ready: turn the crown up steadily to send" : "Hold the crown still 3 s, then turn it up")
                    .font(.caption2).foregroundStyle(ready ? .yellow : .cyan)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 6)
        .background(Color(red: 0.23, green: 0.04, blue: 0.04).ignoresSafeArea())
        .overlay { if spin > 0 { sending } }
    }

    /// Turning up past Need help (Dustin 2026-12-25): unmistakable that it's about to alert everyone.
    private var sending: some View {
        ZStack {
            Color.red.opacity(0.55 + 0.45 * spin).ignoresSafeArea()
            VStack(spacing: 4) {
                Text("SENDING NEED HELP").font(.headline.weight(.heavy)).foregroundStyle(.white)
                ring(spin, label: "\(Int(spin * 100))%", color: .white)
                Text("Keep turning up to alert everyone").font(.caption2.bold()).foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text("Stop or turn back to cancel").font(.caption2).foregroundStyle(.white.opacity(0.85))
            }
            .padding(.horizontal, 6)
        }
    }

    private func ring(_ fill: Double, label: String, color: Color) -> some View {
        ZStack {
            Circle().stroke(color.opacity(0.25), lineWidth: 6)
            Circle().trim(from: 0, to: fill).stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(label).font(.footnote.bold())
        }
        .frame(width: 54, height: 54)
        .frame(maxWidth: .infinity)
    }
}

/// The 5 s Undo, counting down: Action again, or Undo once unlocked.
private struct UndoRing: View {
    let at: Date
    let now: Date
    let locked: Bool
    let undo: () -> Void

    var body: some View {
        let gone = min(1, max(0, now.timeIntervalSince(at) / RunMessages.undoFor))
        let left = max(0, Int((RunMessages.undoFor - now.timeIntervalSince(at)).rounded(.up)))
        HStack(spacing: 8) {
            ZStack {
                Circle().stroke(Color.orange.opacity(0.25), lineWidth: 5)
                Circle().trim(from: gone, to: 1).stroke(Color.orange, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(left)").font(.headline)
            }
            .frame(width: 44, height: 44)
            if locked {
                Text(WatchKind.hasActionButton ? "Sending. Press Action again to undo" : "Sending")
                    .font(.caption2).foregroundStyle(.cyan)
            } else {
                Button("Undo", action: undo).tint(.orange)
            }
        }
    }
}

/// Double tap = the page's send, where watchOS has it (11 and later).
private struct PrimaryAction: ViewModifier {
    func body(content: Content) -> some View {
        if #available(watchOS 11.0, *) {
            content.handGestureShortcut(.primaryAction)
        } else {
            content
        }
    }
}

/// An invisible button carrying the double tap while the screen is locked.
private struct DoubleTapSend: View {
    let action: () -> Void
    var body: some View {
        Button("Send", action: action)
            .buttonStyle(.plain).frame(width: 1, height: 1).opacity(0.01)
            .accessibilityLabel("Send")
            .modifier(PrimaryAction())
    }
}

/// A hint pointing at the Action button, on the side it's on (#267).
struct ActionHint: View {
    let text: String

    var body: some View {
        let left = WatchKind.actionOnLeft
        Text(left ? "◀ \(text)" : "\(text) ▶")
            .frame(maxWidth: .infinity, alignment: left ? .leading : .trailing)
    }
}
