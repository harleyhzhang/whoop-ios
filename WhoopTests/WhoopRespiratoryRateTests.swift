import SQLite3
import XCTest

@testable import Whoop

final class WhoopRespiratoryRateTests: XCTestCase {
    /// Beats grouped by the whole second they end in, like strap history rows.
    private func packets(
        minutes: Double,
        breathsPerMinute: Double,
        amplitude: Double = 40,
        start: TimeInterval = 1_800_000_000
    ) -> [WhoopStore.RealtimeRRPacket] {
        var time = 0.0
        var beat = 0
        var grouped: [Int: [Double]] = [:]
        while time < minutes * 60 {
            let jitter = Double((beat * 7_919) % 11) - 5
            let interval = 1_000 + amplitude * sin(2 * Double.pi * breathsPerMinute / 60 * time) + jitter
            time += interval / 1_000
            grouped[Int(time), default: []].append(interval)
            beat += 1
        }
        return grouped.keys.sorted().map {
            WhoopStore.RealtimeRRPacket(timestamp: start + Double($0), intervals: grouped[$0] ?? [])
        }
    }

    func testRecoversBreathingRateFromSinusArrhythmia() throws {
        for rate in [12.0, 15.0, 18.0, 22.0] {
            let estimate = try XCTUnwrap(WhoopRespiratoryRate.estimate(packets(minutes: 40, breathsPerMinute: rate)))
            XCTAssertEqual(estimate.breathsPerMinute, rate, accuracy: 0.3)
            XCTAssertGreaterThanOrEqual(estimate.windowCount, WhoopRespiratoryRate.minimumWindows)
        }
    }

    func testTooLittleCleanDataReturnsNil() {
        XCTAssertNil(WhoopRespiratoryRate.estimate([]))
        XCTAssertNil(WhoopRespiratoryRate.estimate(packets(minutes: 10, breathsPerMinute: 15)))
        // Forty minutes of beats, but never two uninterrupted minutes.
        let broken = packets(minutes: 40, breathsPerMinute: 15).filter {
            Int($0.timestamp) % 90 >= 5
        }
        XCTAssertNil(WhoopRespiratoryRate.estimate(broken))
    }

    func testGapsAndArtifactsSplitRuns() {
        let first = packets(minutes: 3, breathsPerMinute: 15)
        let later = packets(minutes: 3, breathsPerMinute: 15, start: 1_800_001_000)
        XCTAssertEqual(WhoopRespiratoryRate.segments(first + later).count, 2)

        var withArtifact = first
        withArtifact.insert(
            WhoopStore.RealtimeRRPacket(timestamp: (first[50].timestamp + first[51].timestamp) / 2, intervals: [400]),
            at: 51)
        XCTAssertEqual(WhoopRespiratoryRate.segments(withArtifact).count, 2)
    }

    func testDashboardPrefersLocalEstimateThenWhoopValue() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = directory.appendingPathComponent("sleep.sqlite3")
        let store = WhoopStore(databaseURL: databaseURL, runBackgroundDecoding: false)
        store.shutdownForTesting()

        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &database), SQLITE_OK)
        let connection = try XCTUnwrap(database)
        defer { sqlite3_close(connection) }
        XCTAssertEqual(
            sqlite3_exec(
                connection,
                """
                INSERT INTO daily_health_metric
                    (date_key, sleep_id, source, source_updated_at, imported_at)
                VALUES ('2026-08-30', 'official', 'whoop_private_ios_api', '2026-08-30T12:00:00Z', 0),
                       ('2026-11-28', 'night-a', 'synthetic', '2026-11-28T12:00:00Z', 0),
                       ('2026-11-29', 'night-b', 'synthetic', '2026-11-29T12:00:00Z', 0);
                INSERT INTO whoop_official_daily_metric
                    (date_key, respiratory_rate, source_archive, source_manifest_sha256, imported_at)
                VALUES ('2026-08-30', 17.9, 'synthetic', 'synthetic', 0);
                INSERT INTO whoop_daily_respiratory_metric
                    (date_key, sleep_id, breaths_per_minute, window_count, algorithm_version, derived_at)
                VALUES ('2026-11-28', 'night-a', 18.3, 120, 1, 0),
                       ('2026-11-29', 'older-night', 16.0, 120, 1, 0);
                """, nil, nil, nil), SQLITE_OK)

        let records = try DashboardRepository().loadDailyHealthRecords(database: connection)
        let rates = Dictionary(uniqueKeysWithValues: records.map { ($0.dateKey, $0.respiratoryRateBPM) })
        XCTAssertEqual(rates["2026-08-30"] ?? nil, 17.9)
        XCTAssertEqual(rates["2026-11-28"] ?? nil, 18.3)
        XCTAssertNil(rates["2026-11-29"] ?? nil, "An estimate for a replaced sleep must not show")
    }

    func testBackfillReachesEveryOlderNightInBoundedPasses() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WhoopStore(
            databaseURL: directory.appendingPathComponent("sleep.sqlite3"),
            runBackgroundDecoding: false
        )
        defer { store.shutdownForTesting() }

        let nights = 25
        let values = (1...nights).map { day in
            let key = String(format: "2026-10-%02d", day)
            return "('\(key)', 'sleep-\(day)', 'whoop5_local_test', '\(key)T12:00:00Z', 0, "
                + "'\(key)T03:00:00Z', '\(key)T11:00:00Z')"
        }
        let inserted = store.queue.sync {
            store.execute(
                """
                INSERT INTO daily_health_metric
                    (date_key, sleep_id, source, source_updated_at, imported_at, sleep_start_at, sleep_end_at)
                VALUES \(values.joined(separator: ", "))
                """)
        }
        XCTAssertTrue(inserted)

        let first = store.queue.sync { store.deriveMissingRespiratoryRates(limit: 10) }
        XCTAssertEqual(first.scanned, 10)
        XCTAssertEqual(first.oldestDateKey, "2026-10-16")

        store.queue.sync { store.deriveAllMissingRespiratoryRates(limit: 10) }
        for _ in 0..<10 { store.queue.sync {} }
        let examined = store.queue.sync { () -> Int in
            var statement: OpaquePointer?
            guard let database = store.database,
                sqlite3_prepare_v2(
                    database, "SELECT COUNT(*) FROM whoop_daily_respiratory_metric", -1, &statement, nil)
                    == SQLITE_OK,
                let statement
            else { return -1 }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { return -1 }
            return Int(sqlite3_column_int64(statement, 0))
        }
        XCTAssertEqual(examined, nights, "Every local night is examined, not only the newest pass")
    }

    func testRespiratoryCardFormatsOneDecimal() {
        XCTAssertEqual(HealthMetric.respiratory.formatted(17.94), "17.9")
        XCTAssertEqual(HealthMetric.respiratory.unit, "rpm")
    }
}
