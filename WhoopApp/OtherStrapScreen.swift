import SwiftUI

/// Read-only look at a second WHOOP: connection, battery, heart rate, signal.
struct OtherStrapScreen: View {
    let mainStrap: UUID?
    @State private var monitor = WhoopSecondaryMonitor()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Layout.sectionSpacing) {
                    VStack(spacing: 0) {
                        row("Status", status, color: statusColor)
                        RowDivider()
                        row("Battery", monitor.batteryLevel.map { "\($0)%" })
                        RowDivider()
                        row("Heart rate", monitor.heartRate.map { "\($0) bpm" })
                        RowDivider()
                        row("Signal", monitor.signal.map { "\($0) dBm" })
                        RowDivider()
                        row("Firmware", monitor.firmwareVersion)
                    }
                    .cardBackground()

                    if monitor.phase == .notFound {
                        Button("Try again") { monitor.start(excluding: mainStrap) }
                            .buttonStyle(
                                ActionButtonStyle(
                                    fill: Theme.Palette.surfaceRaised, foreground: Theme.Palette.text))
                    }
                }
                .padding(Theme.Layout.screenInset)
            }
            .background(Theme.Palette.canvas)
            .navigationTitle(monitor.name ?? "Other WHOOP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(Theme.Palette.text)
        .preferredColorScheme(.dark)
        .onAppear { monitor.start(excluding: mainStrap) }
        .onDisappear { monitor.stop() }
    }

    private var status: String {
        switch monitor.phase {
        case .off, .searching: "Searching"
        case .connected: "Connected"
        case .notFound: "Not found"
        }
    }

    private var statusColor: Color {
        switch monitor.phase {
        case .connected: Theme.Palette.positive
        case .notFound: Theme.Palette.negative
        default: Theme.Palette.muted
        }
    }

    private func row(_ label: String, _ value: String?, color: Color = Theme.Palette.text) -> some View {
        HStack {
            Text(label)
                .font(Theme.Typography.row)
                .foregroundStyle(Theme.Palette.muted)
            Spacer()
            Text(value ?? "–")
                .font(Theme.Typography.row)
                .foregroundStyle(value == nil ? Theme.Palette.muted : color)
                .monospacedDigit()
        }
        .padding(.horizontal, Theme.Layout.cardPadding)
        .frame(minHeight: Theme.Layout.rowHeight)
    }
}
