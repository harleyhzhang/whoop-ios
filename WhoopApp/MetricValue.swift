import SwiftUI

/// A metric's value in its own color, with the unit set smaller beside it.
struct MetricValue: View {
    let metric: HealthMetric
    let value: Double?

    private func number(_ text: String) -> Text {
        Text(text).font(Theme.Typography.value)
    }

    private func unit(_ text: String) -> Text {
        Text(text).font(Theme.Typography.unit)
    }

    private var label: Text {
        guard let value else { return number("—") }
        switch metric {
        case .duration:
            let minutes = Int(value.rounded())
            return Text(
                "\(number(String(minutes / 60)))\(unit("h")) \(number(String(minutes % 60)))\(unit("m"))")
        case .sleep, .recovery:
            return Text("\(number(String(Int(value.rounded()))))\(unit("%"))")
        case .hrv, .rhr, .respiratory:
            return Text("\(number(metric.formatted(value)))\(unit(metric.unit.uppercased()))")
        case .steps, .strain:
            return number(metric.formatted(value))
        }
    }

    var body: some View {
        label.monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            .foregroundStyle(metric.color(for: value))
    }
}
