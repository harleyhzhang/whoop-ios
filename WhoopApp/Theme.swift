import SwiftUI
import UIKit

/// The app's only source of color, type, and shape values. Views reference
/// these tokens instead of literal sizes or RGB values.
enum Theme {
    /// Neutral greys from black to white, plus the few status accents.
    enum Palette {
        static let canvas = Color.black
        static let surface = Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255)
        static let surfaceRaised = Color(white: 36 / 255)
        static let guide = Color(white: 0.21)
        static let chartDate = Color(white: 0.4)
        static let muted = Color(uiColor: .systemGray)
        static let mutedDark = Color(uiColor: .systemGray3)
        static let text = Color.white
        static let inverseText = Color.black

        static let positive = Color.green
        static let caution = Color.yellow
        static let negative = Color.red

        /// Per-metric chart accents.
        static let steps = Color(red: 0.64, green: 0.56, blue: 0.86)
        static let sleep = Color(red: 0.39, green: 0.69, blue: 1.0)
        static let strain = Color.blue
        static let respiratory = Color.teal

        /// Heart-rate zones 1 through 5.
        static let zones: [Color] = [
            Color(red: 0.55, green: 0.6, blue: 0.68),
            Color(red: 0.27, green: 0.6, blue: 1),
            Color(red: 0.2, green: 0.8, blue: 0.45),
            Color(red: 1, green: 0.62, blue: 0.1),
            Color(red: 1, green: 0.25, blue: 0.3),
        ]

        /// WHOOP's published recovery band colors.
        static let recoveryLow = Color(red: 1, green: 0, blue: 38 / 255)
        static let recoveryModerate = Color(red: 1, green: 222 / 255, blue: 0)
        static let recoveryHigh = Color(red: 22 / 255, green: 236 / 255, blue: 6 / 255)
    }

    /// Plain system type for text; rounded system type only for numeric readings.
    enum Typography {
        /// Chart date labels.
        static let caption = font(9, .medium)
        /// Numeric chart averages.
        static let numericCaption = numericFont(9, .medium)
        /// Inline status text.
        static let small = font(11, .bold)
        /// Battery percentages.
        static let battery = numericFont(13, .bold)
        /// Battery percentage when "100" must share the shell with the charging bolt.
        static let batteryCompact = numericFont(12, .bold)
        /// Card and summary metric labels.
        static let body = font(14, .regular)
        /// List rows and form labels.
        static let row = font(16, .regular)
        /// Primary buttons.
        static let action = font(17, .semibold)
        /// Header date.
        static let title = font(22, .semibold)
        /// Units beside a metric value.
        static let unit = numericFont(16, .semibold)
        /// Metric values.
        static let value = numericFont(24, .semibold)
        /// Live activity timer.
        static let hero = numericFont(56, .semibold)

        static func font(_ size: CGFloat, _ weight: Font.Weight) -> Font {
            .system(size: size, weight: weight)
        }

        static func numericFont(_ size: CGFloat, _ weight: Font.Weight) -> Font {
            .system(size: size, weight: weight, design: .rounded)
        }
    }

    /// SF Symbol sizes; symbols are not text and stay outside the type scale.
    enum Icon {
        static let glyph = Typography.font(7, .bold)
        static let ring = Typography.font(10, .bold)
        static let label = Typography.font(12, .regular)
        static let row = Typography.font(16, .semibold)
        static let hero = Typography.font(34, .semibold)
    }

    enum Layout {
        static let historyTapHeight: CGFloat = 44
        static let historyChartHeight: CGFloat = 200
        static let historyLabelSpacing: CGFloat = 4
        static let sectionSpacing: CGFloat = 24
        static let rowHeight: CGFloat = 56
        /// Last-known readings shown while the strap is out of range.
        static let staleOpacity: Double = 0.4
        static let rowBadge: CGFloat = 34
        static let heroBadge: CGFloat = 76
        static let rowDividerInset: CGFloat = 63
        static let hairline: CGFloat = 0.5
        static let actionHeight: CGFloat = 52
        static let zoneBarHeight: CGFloat = 8
        static let zoneSpacing: CGFloat = 3
        static let spacing: CGFloat = 12
        static let cornerRadius: CGFloat = 22
        static let cardPadding: CGFloat = 17
        static let metricCardBottomPadding: CGFloat = 12
        static let screenInset: CGFloat = 16
        static let screenTopInset: CGFloat = 0
        static let summaryHorizontalPadding: CGFloat = 22
        static let summaryVerticalPadding: CGFloat = 18
        static let summaryLeadingInset: CGFloat = 6
        static let summaryColumnSpacing: CGFloat = 40
        static let chartDateOffset: CGFloat = 8
        static let chartPlotHeight: CGFloat = 62
        static let chartDateBandHeight: CGFloat = 14
        static let batteryTerminalSpacing: CGFloat = 1
        static let batteryTerminalWidth: CGFloat = 2
        static let batteryTerminalHeight: CGFloat = 5.6
        static let batteryTerminalRadius: CGFloat = 2.8
    }

    /// Each chart stroke keeps its metric hue and becomes gently lighter at the tip.
    static func chartStrokeGradient(
        _ color: Color, environment: EnvironmentValues, opacity: Double
    ) -> Gradient {
        let resolved = color.resolve(in: environment)
        let highlightMix = 0.3
        let highlight = Color(
            red: Double(resolved.red) + (1 - Double(resolved.red)) * highlightMix,
            green: Double(resolved.green) + (1 - Double(resolved.green)) * highlightMix,
            blue: Double(resolved.blue) + (1 - Double(resolved.blue)) * highlightMix
        )
        return Gradient(colors: [color.opacity(opacity), highlight.opacity(opacity)])
    }

    /// Diagonal neutral gradient shared by every card.
    static var cardBackground: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: Palette.surface, location: 0),
                .init(color: Palette.surface, location: 0.65),
                .init(color: Palette.surfaceRaised, location: 1),
            ],
            startPoint: .bottomLeading,
            endPoint: .topTrailing
        )
    }
}

extension View {
    /// Applies the shared card gradient and corner radius.
    func cardBackground() -> some View {
        background(
            Theme.cardBackground,
            in: RoundedRectangle(cornerRadius: Theme.Layout.cornerRadius, style: .continuous)
        )
    }
}
