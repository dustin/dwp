import Foundation
import SwiftUI

// The navigation walk's side in the app (Walk in Shared/TestMode.swift;
// the test is PhoneUITests/WalkTests.swift). Each screen says what it is
// with .screenName, and each link says what it opens with .opens. The walk
// taps every declared link, checks that the screen that comes up is the one
// the link named, and that Back shows the screen it came from (the uploads
// bug fixed in bb166be opened the Uploads list again from an upload's row).

extension Walk {
    /// Called first thing at launch; does nothing unless the walk is on.
    @MainActor static func start() {
        guard on else { return }
        URLProtocol.registerClass(NoAPI.self)
        Runs.shared.pretendLinked(ProcessInfo.processInfo.environment["DWP_WALK_RIDER"] ?? "dustin")
        Uploads.shared.seedForWalk(Data(gpx.utf8))
    }

    /// A few seconds on the water off Kīhei: enough for an upload row.
    static let gpx = """
    <?xml version="1.0" encoding="UTF-8"?>
    <gpx version="1.1" creator="dwp walk" xmlns="http://www.topografix.com/GPX/1/1">
    <trk><name>walk</name><trkseg>
    <trkpt lat="20.7250" lon="-156.4520"><time>2026-12-01T20:00:00Z</time></trkpt>
    <trkpt lat="20.7240" lon="-156.4515"><time>2026-12-01T20:00:10Z</time></trkpt>
    <trkpt lat="20.7230" lon="-156.4510"><time>2026-12-01T20:00:20Z</time></trkpt>
    </trkseg></trk>
    </gpx>
    """
}

/// In the walk, every request to dwp-api fails at once as if offline (the
/// app works without it); published files on CloudFront still load.
final class NoAPI: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "api.downwind.pro"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        NSLog("walk: refused %@ %@", request.httpMethod ?? "GET", request.url?.absoluteString ?? "?")
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}

extension View {
    /// Which screen this is, for the walk: "uploads", "upload:<id>". Put it
    /// on the screen's outermost view (inside any NavigationStack it owns).
    func screenName(_ name: String) -> some View {
        accessibilityElement(children: .contain).accessibilityIdentifier("screen:" + name)
    }

    /// The screen this link opens, named as that screen's .screenName.
    func opens(_ name: String) -> some View {
        accessibilityIdentifier("open:" + name)
    }
}
