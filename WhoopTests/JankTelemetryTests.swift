import Foundation
import UIKit
import XCTest

/// The vendored HarleyTelemetry runtime installs itself from a constructor in
/// the app binary. These checks prove it is linked, records an event and
/// writes the report where the server-side pull tool reads it.
@MainActor
final class JankTelemetryTests: XCTestCase {
    private typealias EventFunction = @convention(c) (UnsafePointer<CChar>, Double) -> Void

    func testRuntimeIsLinkedAndWritesReportOnResignActive() throws {
        let handle = dlopen(nil, RTLD_NOW)
        let symbol = try XCTUnwrap(dlsym(handle, "HarleyTelemetryEvent"), "telemetry runtime not linked")
        let recordEvent = unsafeBitCast(symbol, to: EventFunction.self)
        "whoop-test-event".withCString { recordEvent($0, 12.5) }

        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)

        let caches = try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
        let directory = caches.appendingPathComponent("HarleyTelemetry", isDirectory: true)
        let deadline = Date().addingTimeInterval(5)
        var report: [String: Any]?
        while report == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            report = Self.latestReport(in: directory, containing: "whoop-test-event")
        }

        let found = try XCTUnwrap(report, "no telemetry report written")
        XCTAssertEqual(found["bundle"] as? String, Bundle.main.bundleIdentifier)
        XCTAssertNotNil(found["screens"] as? [String: Any])
    }

    private static func latestReport(in directory: URL, containing kind: String) -> [String: Any]? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names.sorted().reversed() where name.hasPrefix("2") && name.hasSuffix(".json") {
            guard
                let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let events = object["events"] as? [[String: Any]],
                events.contains(where: { $0["kind"] as? String == kind })
            else { continue }
            return object
        }
        return nil
    }
}
