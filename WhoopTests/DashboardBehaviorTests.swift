import SQLite3
import XCTest

@testable import Whoop

extension WhoopSleepStateTests {
    func testPublishedDashboardMetricsShareOneDayKey() throws {
        let health = dailyHealthRecord(dateKey: "2026-09-08")
        let day = PublishedDashboardDay(
            healthRecords: [health],
            stepRecords: [
                dailyStepRecord(dateKey: health.dateKey, stepCount: 8_432),
                dailyStepRecord(dateKey: "2026-09-07", stepCount: 17),
            ],
            recoveryRecords: [
                DailyRecoveryRecord(dateKey: health.dateKey, score: 82, source: "synthetic"),
                DailyRecoveryRecord(dateKey: "2026-09-09", score: 91, source: "synthetic"),
            ]
        )

        XCTAssertEqual(try XCTUnwrap(day.health).dateKey, health.dateKey)
        XCTAssertEqual(try XCTUnwrap(day.steps).dateKey, health.dateKey)
        XCTAssertEqual(try XCTUnwrap(day.recovery).dateKey, health.dateKey)
    }

    func testMissedSleepDashboardShowsStepsWithoutInventingSleepMetrics() throws {
        let health = dailyHealthRecord(dateKey: "2026-09-08")
        let day = PublishedDashboardDay(
            healthRecords: [health],
            stepRecords: [
                dailyStepRecord(dateKey: health.dateKey, stepCount: 8_432),
                dailyStepRecord(dateKey: "2026-09-09", stepCount: 7_321),
            ],
            recoveryRecords: [
                DailyRecoveryRecord(dateKey: health.dateKey, score: 82, source: "synthetic")
            ]
        )

        XCTAssertNil(day.health)
        XCTAssertEqual(try XCTUnwrap(day.steps).dateKey, "2026-09-09")
        XCTAssertNil(day.recovery)
        XCTAssertEqual(day.date, day.steps?.date)
    }

    func testSleepingDashboardSuppressesEveryPreviousDayMetric() {
        let health = dailyHealthRecord(dateKey: "2026-09-08")
        let day = DashboardCurrentDayPolicy.displayedDay(
            snapshot: DashboardHistorySnapshot(
                healthRecords: [health],
                stepRecords: [dailyStepRecord(dateKey: health.dateKey, stepCount: 8_432)],
                recoveryRecords: [
                    DailyRecoveryRecord(dateKey: health.dateKey, score: 82, source: "synthetic")
                ]
            ),
            metricsArePending: true
        )

        XCTAssertNil(day.health)
        XCTAssertNil(day.steps)
        XCTAssertNil(day.recovery)
        XCTAssertNil(day.date)
    }

    func testPublishedDashboardWaitsForEveryMetricFamily() {
        let health = dailyHealthRecord(dateKey: "2026-09-08")
        let day = PublishedDashboardDay(
            healthRecords: [health],
            stepRecords: [dailyStepRecord(dateKey: health.dateKey, stepCount: 8_432)],
            recoveryRecords: []
        )

        XCTAssertNil(day.health)
        XCTAssertNil(day.steps)
        XCTAssertNil(day.recovery)
    }

    func testDashboardHistoryLoadsEveryMetricFamilyInOneSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = directory.appendingPathComponent("sleep.sqlite3")
        let store = WhoopStore(databaseURL: databaseURL, runBackgroundDecoding: false)
        defer { store.shutdownForTesting() }

        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &database), SQLITE_OK)
        guard let database else {
            XCTFail("Could not open SQLite fixture")
            return
        }
        XCTAssertEqual(
            sqlite3_exec(
                database,
                """
                INSERT INTO daily_health_metric
                    (date_key, sleep_score, sleep_duration_minutes,
                     hrv_rmssd_milliseconds, resting_heart_rate_bpm,
                     source, source_updated_at, imported_at)
                VALUES ('2026-09-09', 88, 480, 64, 52,
                        'synthetic', '2026-09-09T12:00:00Z', 0);
                INSERT INTO whoop_official_daily_metric
                    (date_key, official_recovery_score, official_steps,
                     source_archive, source_manifest_sha256, imported_at)
                VALUES ('2026-09-09', 81, 5432, 'synthetic', 'synthetic', 0);
                """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(database)

        let snapshot = try await dashboardSnapshot(store: store)

        XCTAssertEqual(snapshot.healthRecords.map(\.dateKey), ["2026-09-09"])
        XCTAssertEqual(snapshot.stepRecords.map(\.dateKey), ["2026-09-09"])
        XCTAssertEqual(snapshot.recoveryRecords.map(\.dateKey), ["2026-09-09"])
        XCTAssertEqual(snapshot.stepRecords.first?.stepCount, 5_432)
        XCTAssertEqual(snapshot.recoveryRecords.first?.score, 81)
    }

    func testDashboardRepositoryPreservesSyntheticQueryResults() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databaseURL = directory.appendingPathComponent("sleep.sqlite3")
        let store = WhoopStore(databaseURL: databaseURL, runBackgroundDecoding: false)
        store.shutdownForTesting()

        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &database), SQLITE_OK)
        guard let database else {
            XCTFail("Could not open SQLite fixture")
            return
        }
        defer { sqlite3_close(database) }
        XCTAssertEqual(
            sqlite3_exec(
                database,
                """
                INSERT INTO daily_health_metric
                    (date_key, sleep_score, sleep_duration_minutes,
                     hrv_rmssd_milliseconds, resting_heart_rate_bpm,
                     source, source_updated_at, imported_at)
                VALUES ('2026-09-10', 87, 471, 63, 51,
                        'synthetic', '2026-09-10T12:00:00Z', 0);
                INSERT INTO whoop_official_daily_metric
                    (date_key, official_recovery_score, official_steps,
                     source_archive, source_manifest_sha256, imported_at)
                VALUES ('2026-09-10', 79, 6543, 'synthetic', 'synthetic', 0);
                """, nil, nil, nil), SQLITE_OK)

        let snapshot = try DashboardRepository().loadSnapshot(database: database)

        XCTAssertEqual(snapshot.healthRecords.count, 1)
        XCTAssertEqual(snapshot.healthRecords.first?.dateKey, "2026-09-10")
        XCTAssertEqual(snapshot.healthRecords.first?.sleepScore, 87)
        XCTAssertEqual(snapshot.healthRecords.first?.sleepDurationMinutes, 471)
        XCTAssertEqual(snapshot.healthRecords.first?.hrvRMSSDMilliseconds, 63)
        XCTAssertEqual(snapshot.healthRecords.first?.restingHeartRateBPM, 51)
        XCTAssertEqual(snapshot.stepRecords.first?.stepCount, 6_543)
        XCTAssertEqual(snapshot.recoveryRecords.first?.score, 79)
    }

    func testSQLiteDatabaseSerializesPersistenceState() {
        let database = SQLiteDatabase()
        let group = DispatchGroup()

        for _ in 0..<200 {
            group.enter()
            database.queue.async {
                database.nextDeliverySequence += 1
                group.leave()
            }
        }

        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        XCTAssertFalse(database.isOnQueue)
        XCTAssertEqual(database.queue.sync { database.nextDeliverySequence }, 201)
    }

    func testReconnectPolicyBacksOffAndCapsAtOneMinute() {
        XCTAssertEqual(WhoopReconnectPolicy.delaySeconds(forAttempt: 0), 2)
        XCTAssertEqual(WhoopReconnectPolicy.delaySeconds(forAttempt: 1), 4)
        XCTAssertEqual(WhoopReconnectPolicy.delaySeconds(forAttempt: 4), 32)
        XCTAssertEqual(WhoopReconnectPolicy.delaySeconds(forAttempt: 5), 60)
        XCTAssertEqual(WhoopReconnectPolicy.delaySeconds(forAttempt: 100), 60)
    }

    func testBatteryLevelStatusDistinguishesChargingFromExternalPower() {
        XCTAssertEqual(
            WhoopBluetoothPolicy.batteryLevelStatus(Data([0x02, 0x23, 0x00, 68])),
            .charging
        )
        XCTAssertEqual(
            WhoopBluetoothPolicy.batteryLevelStatus(Data([0x02, 0x63, 0x00, 100])),
            .notCharging
        )
        XCTAssertEqual(
            WhoopBluetoothPolicy.batteryLevelStatus(Data([0x02, 0x41, 0x00, 67])),
            .notCharging
        )
        XCTAssertEqual(
            WhoopBluetoothPolicy.batteryLevelStatus(Data([0x02, 0x01, 0x00])),
            .unknown(rawValue: 1)
        )
    }

    func testBatteryUsesOnlySystemRedAtOrBelowTwentyPercent() {
        XCTAssertFalse(WhoopBatteryPresentation.isLow(level: nil))
        XCTAssertTrue(WhoopBatteryPresentation.isLow(level: 0))
        XCTAssertTrue(WhoopBatteryPresentation.isLow(level: 20))
        XCTAssertFalse(WhoopBatteryPresentation.isLow(level: 21))
        XCTAssertFalse(WhoopBatteryPresentation.isLow(level: 35))
    }

    func testBatteryTerminalJoinsTheFillOnlyAtFullCharge() {
        for level in [nil, -1, 0, 20, 99] as [Int?] {
            XCTAssertFalse(WhoopBatteryPresentation.terminalIsFilled(level: level))
        }
        XCTAssertTrue(WhoopBatteryPresentation.terminalIsFilled(level: 100))
        XCTAssertTrue(WhoopBatteryPresentation.terminalIsFilled(level: 101))
    }

    func testBatteryTrackContrastsWithItsLabelColor() {
        XCTAssertEqual(
            WhoopBatteryPresentation.trackTone(level: 73, isCharging: false),
            .lightBehindBlack
        )
        XCTAssertEqual(
            WhoopBatteryPresentation.trackTone(level: nil, isCharging: false),
            .lightBehindBlack
        )
        XCTAssertEqual(
            WhoopBatteryPresentation.trackTone(level: 20, isCharging: false),
            .darkBehindWhite
        )
        XCTAssertEqual(
            WhoopBatteryPresentation.trackTone(level: 73, isCharging: true),
            .darkBehindWhite
        )
    }

    func testPowerPackLEDUsesDocumentedBatteryBands() {
        XCTAssertEqual(PowerPackLEDPresentation.tone(level: nil), .neutral)
        XCTAssertEqual(PowerPackLEDPresentation.tone(level: 0), .red)
        XCTAssertEqual(PowerPackLEDPresentation.tone(level: 24), .red)
        XCTAssertEqual(PowerPackLEDPresentation.tone(level: 25), .yellow)
        XCTAssertEqual(PowerPackLEDPresentation.tone(level: 89), .yellow)
        XCTAssertEqual(PowerPackLEDPresentation.tone(level: 90), .green)
        XCTAssertEqual(PowerPackLEDPresentation.tone(level: 100), .green)
    }

    func testLegacyBatteryPowerStateReportsCharging() {
        XCTAssertEqual(WhoopBluetoothPolicy.legacyBatteryStatus(Data([0x30])), .charging)
        XCTAssertEqual(WhoopBluetoothPolicy.legacyBatteryStatus(Data([0x20])), .notCharging)
        XCTAssertEqual(
            WhoopBluetoothPolicy.legacyBatteryStatus(Data([0x00])),
            .unknown(rawValue: 0)
        )
    }
}

extension WhoopSleepStateTests {
    func testAccountExportImportUpdatesOnlyOlderImportedHistory() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WhoopStore(
            databaseURL: directory.appendingPathComponent("sleep.sqlite3"),
            runBackgroundDecoding: false)
        defer { store.shutdownForTesting() }
        func record(score: Double, source: String, updated: String) -> DailyHealthRecord {
            DailyHealthRecord(
                dateKey: "2026-01-02", sleepScore: score,
                sleepDurationMinutes: 450, hrvRMSSDMilliseconds: 60, restingHeartRateBPM: 50,
                sleepID: nil, cycleID: nil, source: source, sourceArchive: "synthetic",
                sourceUpdatedAt: updated)
        }
        try store.queue.sync {
            let database = try XCTUnwrap(store.database)
            let older = record(score: 70, source: "whoop_account_export", updated: "2026-01-03T00:00:00Z")
            let newer = record(score: 80, source: "whoop_account_export", updated: "2026-01-04T00:00:00Z")
            XCTAssertTrue(store.upsertDailyHealthRecord(older, database: database))
            XCTAssertTrue(store.upsertDailyHealthRecord(newer, database: database))
            XCTAssertTrue(store.upsertDailyHealthRecord(older, database: database))
            let repository = DashboardRepository()
            let imported = try repository.loadDailyHealthRecords(database: database)
            XCTAssertEqual(imported.count, 1)
            XCTAssertEqual(imported.first?.sleepScore, 80)
            XCTAssertEqual(imported.first?.source, "whoop_account_export")
            XCTAssertEqual(
                sqlite3_exec(
                    database,
                    "UPDATE daily_health_metric SET source='whoop5_local_synthetic', sleep_score=90",
                    nil, nil, nil), SQLITE_OK)
            XCTAssertTrue(store.upsertDailyHealthRecord(newer, database: database))
            XCTAssertEqual(try repository.loadDailyHealthRecords(database: database).first?.sleepScore, 90)
        }
    }
}
