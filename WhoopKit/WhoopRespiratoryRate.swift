import Foundation

/// Nightly respiratory rate from sleeping R-R intervals.
///
/// Breathing modulates the heart period (respiratory sinus arrhythmia), so the
/// dominant 6–30 breaths/min oscillation of a clean R-R series is the breathing
/// rate. Each two-minute window of uninterrupted beats is resampled at 4 Hz,
/// detrended, Hann-windowed and scanned with a fine DFT; only windows whose
/// power is concentrated around one peak count. The nightly median of those
/// windows is reported, and too few clean windows yields nil rather than a
/// guess.
enum WhoopRespiratoryRate {
    static let algorithmVersion = 1
    /// Additive derived table. A NULL rate records a night already examined
    /// without enough clean windows, so it is not rescanned every launch.
    static let schema = """
        CREATE TABLE IF NOT EXISTS whoop_daily_respiratory_metric (
            date_key TEXT PRIMARY KEY,
            sleep_id TEXT,
            breaths_per_minute REAL,
            window_count INTEGER NOT NULL,
            algorithm_version INTEGER NOT NULL,
            derived_at REAL NOT NULL
        )
        """
    static let windowSeconds: Double = 120
    static let sampleRate: Double = 4
    static let minimumWindows = 10
    static let minimumPeakConcentration = 0.35
    private static let band = stride(from: 0.1, through: 0.5 + 1e-9, by: 0.0025).map { $0 }

    struct Estimate: Equatable, Sendable {
        let breathsPerMinute: Double
        let windowCount: Int
    }

    struct Beat {
        let time: TimeInterval
        let interval: Double
    }

    static func estimate(_ packets: [WhoopStore.RealtimeRRPacket]) -> Estimate? {
        let rates = segments(packets).flatMap(windowRates)
        guard rates.count >= minimumWindows else { return nil }
        let sorted = rates.sorted()
        let middle = sorted.count / 2
        let median =
            sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        return Estimate(breathsPerMinute: (median * 10).rounded() / 10, windowCount: rates.count)
    }

    /// Runs of plausible beats. A packet gap over three seconds, an interval
    /// more than 30% from the night's median, or beat timing that drifts more
    /// than three seconds from the packet clock (a dropped beat) ends a run.
    static func segments(_ packets: [WhoopStore.RealtimeRRPacket]) -> [[Beat]] {
        let ordered = packets.sorted { $0.timestamp < $1.timestamp }
        let plausible = ordered.flatMap(\.intervals).filter { (300...2_000).contains($0) }.sorted()
        guard !plausible.isEmpty else { return [] }
        let median = plausible[plausible.count / 2]
        var result: [[Beat]] = []
        var current: [Beat] = []
        var beatTime: TimeInterval = 0
        var previousTimestamp: TimeInterval?
        for packet in ordered {
            if let previousTimestamp {
                let gap = packet.timestamp - previousTimestamp
                if !(gap > 0 && gap <= 3), !current.isEmpty {
                    result.append(current)
                    current = []
                }
            }
            previousTimestamp = packet.timestamp
            for interval in packet.intervals {
                guard (300...2_000).contains(interval), abs(interval - median) / median <= 0.30 else {
                    if !current.isEmpty { result.append(current) }
                    current = []
                    continue
                }
                if current.isEmpty {
                    beatTime = packet.timestamp
                } else {
                    beatTime += interval / 1_000
                    if abs(beatTime - packet.timestamp) > 3 {
                        result.append(current)
                        current = []
                        beatTime = packet.timestamp
                    }
                }
                current.append(Beat(time: beatTime, interval: interval))
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Breaths per minute for each consecutive full window of one run.
    static func windowRates(_ beats: [Beat]) -> [Double] {
        guard let first = beats.first, let last = beats.last, last.time - first.time >= windowSeconds else {
            return []
        }
        var rates: [Double] = []
        var start = first.time
        var cursor = 0
        while start + windowSeconds <= last.time {
            let samples = resample(beats, from: start, cursor: &cursor)
            if let rate = dominantRate(samples) { rates.append(rate) }
            start += windowSeconds
        }
        return rates
    }

    private static func resample(_ beats: [Beat], from start: TimeInterval, cursor: inout Int) -> [Double] {
        let count = Int(windowSeconds * sampleRate)
        var index = cursor
        while index + 1 < beats.count, beats[index + 1].time <= start { index += 1 }
        cursor = index
        var samples: [Double] = []
        samples.reserveCapacity(count)
        for step in 0..<count {
            let time = start + Double(step) / sampleRate
            while index + 1 < beats.count, beats[index + 1].time < time { index += 1 }
            guard index + 1 < beats.count else {
                samples.append(beats[index].interval)
                continue
            }
            let lower = beats[index]
            let upper = beats[index + 1]
            let span = upper.time - lower.time
            let fraction = span > 0 ? min(max((time - lower.time) / span, 0), 1) : 0
            samples.append(lower.interval + fraction * (upper.interval - lower.interval))
        }
        return samples
    }

    /// Peak breathing frequency in breaths/min, or nil when the band's power
    /// is spread out (motion, ectopy or no clear breathing rhythm).
    static func dominantRate(_ samples: [Double]) -> Double? {
        let count = samples.count
        guard count > 2 else { return nil }
        let mean = samples.reduce(0, +) / Double(count)
        let center = Double(count - 1) / 2
        var sxx = 0.0
        var sxy = 0.0
        for (index, value) in samples.enumerated() {
            let offset = Double(index) - center
            sxx += offset * offset
            sxy += offset * (value - mean)
        }
        let slope = sxx > 0 ? sxy / sxx : 0
        let tapered = samples.enumerated().map { index, value in
            let hann = 0.5 - 0.5 * cos(2 * Double.pi * Double(index) / Double(count - 1))
            return (value - mean - slope * (Double(index) - center)) * hann
        }
        let powers = band.map { frequency -> Double in
            let step = 2 * Double.pi * frequency / sampleRate
            var real = 0.0
            var imaginary = 0.0
            for (index, value) in tapered.enumerated() {
                let phase = step * Double(index)
                real += value * cos(phase)
                imaginary += value * sin(phase)
            }
            return real * real + imaginary * imaginary
        }
        let total = powers.reduce(0, +)
        guard total > 0, let peak = powers.indices.max(by: { powers[$0] < powers[$1] }) else { return nil }
        let near = powers.indices.filter { abs(band[$0] - band[peak]) <= 0.0201 }.map { powers[$0] }
            .reduce(0, +)
        guard near / total >= minimumPeakConcentration else { return nil }
        return band[peak] * 60
    }
}
