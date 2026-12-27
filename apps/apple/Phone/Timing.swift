import DwpFeed
import QuartzCore
import UIKit

// The app's side of per-screen timing (Timing in DwpFeed explains the
// events; apps/apple/timing and the walk turn them into a table). Screens
// log appear/disappear from .screenName (Shared/TestMode.swift).

extension Timing {
    /// Called first thing at launch, before Walk.start: the URL loading
    /// system asks the protocol registered last first, so the walk's NoAPI
    /// still refuses dwp-api before TimedNet sees it. Does nothing unless
    /// DWP_TIMING_DIR is set.
    @MainActor static func startApp() {
        guard on else { return }
        URLProtocol.registerClass(TimedNet.self)
        FrameClock.shared.start()
    }
}

/// Every request made through URLSession.shared (SiteFiles, the feeds,
/// AsyncImage's pictures) passes through here while timing is on, and is
/// logged with its status, size and time. It loads the request again
/// itself, marked so it isn't caught twice, and hands back what it got.
final class TimedNet: URLProtocol, @unchecked Sendable {
    private static let mark = "pro.downwind.timed"
    private var task: URLSessionDataTask?

    override class func canInit(with request: URLRequest) -> Bool {
        guard let scheme = request.url?.scheme, scheme == "https" || scheme == "http" else { return false }
        return property(forKey: mark, in: request) == nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let marked = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        URLProtocol.setProperty(true, forKey: Self.mark, in: marked)
        let url = request.url?.absoluteString ?? "?"
        let t0 = Timing.now()
        let task = URLSession.shared.dataTask(with: marked as URLRequest) { [weak self] data, response, error in
            let status = error == nil ? (response as? HTTPURLResponse)?.statusCode ?? 0 : -1
            Timing.net(url, status: status, bytes: data?.count ?? 0, since: t0)
            guard let self else { return }
            if let error {
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            }
            if let response { self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
            if let data { self.client?.urlProtocol(self, didLoad: data) }
            self.client?.urlProtocolDidFinishLoading(self)
        }
        self.task = task
        task.resume()
    }

    override func stopLoading() { task?.cancel() }
}

/// Ticks with the display: a tick that comes late means the main thread
/// was busy (a stall), and the first tick after an event is when the screen
/// could show it.
@MainActor final class FrameClock: NSObject {
    static let shared = FrameClock()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        let gap = last == 0 ? 0 : (link.timestamp - last) * 1000
        last = link.timestamp
        Timing.frame(gap: gap)
    }
}
