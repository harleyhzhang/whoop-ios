import Foundation
import OSLog
import SQLite3

/// Nightly respiratory rate for locally published nights. Values live in their
/// own derived table so the published sleep rows are never rewritten.
extension WhoopStore {
    /// Fills nights with no current-version estimate, newest first. Each night
    /// reads only its own sleep window, so a pass stays bounded by `limit`.
    @discardableResult
    func deriveMissingRespiratoryRates(limit: Int = 30) -> Int {
        guard let database else { return 0 }
        let sql = """
            SELECT d.date_key, d.sleep_id, d.sleep_start_at, d.sleep_end_at
            FROM daily_health_metric d
            LEFT JOIN whoop_daily_respiratory_metric p ON p.date_key = d.date_key
            WHERE d.source LIKE 'whoop5_local%'
              AND d.sleep_start_at IS NOT NULL
              AND d.sleep_end_at IS NOT NULL
              AND (p.date_key IS NULL
                   OR p.algorithm_version != ?
                   OR p.sleep_id IS NOT d.sleep_id)
            ORDER BY d.date_key DESC
            LIMIT ?
            """
        struct Night {
            let dateKey: String
            let sleepID: String?
            let start: Date
            let end: Date
        }
        let nights: [Night?]
        do {
            nights = try SQLiteRead.rows(
                database, sql: sql,
                bindings: [.integer(Int64(WhoopRespiratoryRate.algorithmVersion)), .integer(Int64(limit))]
            ) { statement in
                guard let dateKey = textColumn(statement, 0),
                    let start = textColumn(statement, 2).flatMap(Self.parseISO8601),
                    let end = textColumn(statement, 3).flatMap(Self.parseISO8601)
                else { return nil }
                return Night(dateKey: dateKey, sleepID: textColumn(statement, 1), start: start, end: end)
            }
        } catch {
            Self.logger.error("Respiratory rate scan failed: \(error.localizedDescription, privacy: .public)")
            return 0
        }
        var written = 0
        for night in nights.compactMap({ $0 }) {
            guard
                let packets = try? historicalRRPackets(
                    database: database,
                    from: night.start.timeIntervalSince1970,
                    through: night.end.timeIntervalSince1970
                )
            else { continue }
            let estimate = WhoopRespiratoryRate.estimate(packets)
            if storeRespiratoryRate(estimate, dateKey: night.dateKey, sleepID: night.sleepID, database: database) {
                written += 1
            }
        }
        return written
    }

    private func storeRespiratoryRate(
        _ estimate: WhoopRespiratoryRate.Estimate?,
        dateKey: String,
        sleepID: String?,
        database: OpaquePointer
    ) -> Bool {
        let sql = """
            INSERT OR REPLACE INTO whoop_daily_respiratory_metric
            (date_key, sleep_id, breaths_per_minute, window_count, algorithm_version, derived_at)
            VALUES (?, ?, ?, ?, ?, ?)
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return false
        }
        defer { sqlite3_finalize(statement) }
        bind(dateKey, to: 1, in: statement)
        bind(sleepID, to: 2, in: statement)
        bind(estimate?.breathsPerMinute, to: 3, in: statement)
        bind(Int64(estimate?.windowCount ?? 0), to: 4, in: statement)
        bind(Int64(WhoopRespiratoryRate.algorithmVersion), to: 5, in: statement)
        sqlite3_bind_double(statement, 6, Date().timeIntervalSince1970)
        return sqlite3_step(statement) == SQLITE_DONE
    }
}
