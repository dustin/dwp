import XCTest
@testable import DwpPhone

/// The other half of the golden: api/test/golden/crews.json is what dwp-api
/// sends, and a Haskell test (Spec.JsonSpec, "sends the bytes both apps are
/// written against") says the generator makes exactly those bytes. This says
/// the phone reads exactly those bytes back.
///
/// It exists because of a bug that went unheard for an afternoon: LiveAlerts
/// built its Flags through an initializer that took four parameters and kept
/// none of them, so a crew the server had just told was on came back reading
/// off, and every toggle on the crew page snapped back. Nothing else in the
/// app noticed — the request went out right, the server wrote it, and the
/// decoded JSON was correct the whole way down. Only the last step was wrong,
/// and only a test that starts at the wire and ends at the screen would have
/// shown it.
///
/// Which is also why this is in PhoneTests/ (a unit test running in the app)
/// and not in PhoneUITests/ (a UI test running beside it in its own process):
/// the latter is given the app's swiftmodule, so this compiles there, and then
/// has nothing to link the app's symbols against. It failed to link.
final class CrewTests: XCTestCase {
    /// The golden, found from this file's own path so the two sides can't
    /// drift: one file, two consumers, no copy to fall out of step.
    private var golden: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // PhoneTests
            .deletingLastPathComponent()   // apps/apple
            .deletingLastPathComponent()   // apps
            .deletingLastPathComponent()   // the repo
            .appendingPathComponent("api/test/golden/crews.json")
    }

    func testParsesTheCrewsTheServerSends() throws {
        let crews = try JSONDecoder().decode([LiveAlerts.Crew].self, from: Data(contentsOf: golden))
        XCTAssertEqual(crews.count, 3)

        // A real crew, with the flags its rider set. This is the assertion the
        // broken initializer failed.
        let crew = try XCTUnwrap(crews.first { $0.id == "6f1c1d2e-3a4b-4c5d-8e9f-0a1b2c3d4e5f" })
        XCTAssertEqual(crew.name, "Sufferin USA")
        XCTAssertEqual(crew.riders, ["apphia", "dustin", "jeff", "mariegrace", "walter"])
        XCTAssertNil(crew.virtual)
        XCTAssertTrue(crew.real)
        XCTAssertEqual(crew.flags, LiveAlerts.Flags(going: true))
        XCTAssertEqual(crew.flags?.going, true, "a crew the server says is on must read as on")
        XCTAssertEqual(crew.flags?.started, false)
        XCTAssertEqual(crew.flags?.ended, false)
        XCTAssertEqual(crew.flags?.messages, false)
        XCTAssertEqual(crew.flags?.help, true, "help is on in a crew unless turned off")
    }

    func testParsesTheTwoCrewsThatCoverEveryone() throws {
        let crews = try JSONDecoder().decode([LiveAlerts.Crew].self, from: Data(contentsOf: golden))
        let registered = try XCTUnwrap(crews.first { $0.virtual == "registered" })
        XCTAssertEqual(registered.name, "Any Registered User")
        XCTAssertEqual(registered.riders, [])
        XCTAssertFalse(registered.real)
        // Off here, because the golden's device has nothing of its own on,
        // help included.
        XCTAssertEqual(registered.flags, LiveAlerts.Flags(help: false))

        let unregistered = try XCTUnwrap(crews.first { $0.virtual == "unregistered" })
        XCTAssertEqual(unregistered.name, "Unregistered users")
        XCTAssertEqual(unregistered.flags, LiveAlerts.Flags(help: false))

        // The reserved ids, so a real crew can never be handed one.
        XCTAssertEqual(registered.id, "00000000-0000-0000-0000-000000000001")
        XCTAssertEqual(unregistered.id, "00000000-0000-0000-0000-000000000002")
    }

    /// A crew whose flags are missing reads as nil rather than as off, so the
    /// screen can say "not known yet" instead of lying.
    func testAMissingFlagIsNotAnOffFlag() throws {
        let json = #"{"id":"x","name":"x","riders":[],"virtual":null,"going":true}"#
            .data(using: .utf8)!
        let crew = try JSONDecoder().decode(LiveAlerts.Crew.self, from: json)
        XCTAssertEqual(crew.going, true)
        XCTAssertNil(crew.flags, "three of the four are unknown, so the four together are unknown")
    }
}