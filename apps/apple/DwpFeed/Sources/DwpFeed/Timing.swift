import Foundation

/// Per-screen timing for apps/apple/timing and the walk in apps/apple/test:
/// with DWP_TIMING_DIR set (a simulator launch only; a real phone never has
/// it), the app appends one JSON line per event to <dir>/<pid>.jsonl, and
/// timing-summary.py turns them into one row per screen. Off, each event
/// costs one check.
///
/// Times are milliseconds on the uptime clock. Events:
/// - appear / disappear: a screen with .screenName came or went.
/// - net: a request finished (the app's TimedNet sees every one made
///   through URLSession.shared), with its status, body bytes and time.
/// - disk: a cached copy read from disk (SiteFiles, FeedClient).
/// - frame: the first frame after any of those.
/// - stall: a frame that came over 50 ms after the one before, so the main
///   thread was busy that long (decoding, layout, drawing).
public enum Timing {
    static let out: URL? = {
        guard let d = ProcessInfo.processInfo.environment["DWP_TIMING_DIR"], !d.isEmpty else { return nil }
        let dir = URL(fileURLWithPath: d, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier).jsonl")
    }()

    public static let on: Bool = out != nil

    public static func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }

    /// Writes are in order, off the caller's thread.
    private static let queue = DispatchQueue(label: "pro.downwind.timing")
    /// A frame is owed since the last event. Only touched on `queue`.
    private static var owed = false

    /// "appear" or "disappear", for a screen named as its .screenName.
    public static func screen(_ event: String, _ name: String) {
        guard on else { return }
        record(["e": event, "screen": name], owe: true)
    }

    /// A request that started at `t0`; status -1 when it failed.
    public static func net(_ url: String, status: Int, bytes: Int, since t0: Double) {
        guard on else { return }
        record(["e": "net", "url": url, "status": status, "bytes": bytes, "ms": now() - t0], owe: true)
    }

    /// A cached copy read from disk, started at `t0`.
    public static func disk(_ url: String, bytes: Int, since t0: Double) {
        guard on else { return }
        record(["e": "disk", "url": url, "bytes": bytes, "ms": now() - t0], owe: true)
    }

    /// Each frame, from the app's frame clock: `gap` ms since the one before.
    public static func frame(gap: Double) {
        guard on else { return }
        let t = now()
        queue.async {
            if gap > 50 { append(["e": "stall", "t": t, "ms": gap]) }
            if owed {
                owed = false
                append(["e": "frame", "t": t])
            }
        }
    }

    private static func record(_ fields: [String: Any], owe: Bool) {
        var f = fields
        f["t"] = now()
        guard let line = try? JSONSerialization.data(withJSONObject: f) else { return }
        queue.async {
            if owe { owed = true }
            write(line)
        }
    }

    private static func append(_ fields: [String: Any]) {
        if let line = try? JSONSerialization.data(withJSONObject: fields) { write(line) }
    }

    private static func write(_ line: Data) {
        guard let out else { return }
        var l = line
        l.append(0x0A)
        if let h = try? FileHandle(forWritingTo: out) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: l)
            try? h.close()
        } else {
            try? l.write(to: out)
        }
    }
}
