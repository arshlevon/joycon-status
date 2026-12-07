import SwiftUI

/// One Joy-Con: connection, battery level and whether it is charging, and once it is connected,
/// its buttons and stick, live.
struct JoyConCard: View {
    let status: JoyConStatus
    let monitor: JoyConMonitor

    @ScaledMetric(relativeTo: .largeTitle) private var percentSize: CGFloat = 64
    @ScaledMetric(relativeTo: .largeTitle) private var batterySymbolSize: CGFloat = 34

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 20) {
                header
                switch status.link {
                case .connected:
                    battery
                case .connecting:
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(connectingText)
                            .foregroundStyle(.secondary)
                    }
                case .notConnected:
                    Text(notConnectedHint)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)

            if status.link == .connected {
                LiveJoyConDiagram(monitor: monitor, side: status.side)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .transition(.opacity)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
        .background(Color.cardBackground,
                    in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .animation(.smooth, value: status)
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 14) {
            JoyConGlyph(side: status.side, lit: status.link == .connected)
                .frame(width: 30, height: 60)
            VStack(alignment: .leading, spacing: 4) {
                Text(status.side.title)
                    .font(.title3)
                    .fontWeight(.semibold)
                HStack(spacing: 6) {
                    Circle()
                        .fill(linkColor)
                        .frame(width: 8, height: 8)
                    Text(linkText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var battery: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Group {
                    if let percent = status.percent {
                        Text(percent, format: .percent)
                            .contentTransition(.numericText(value: Double(percent)))
                    } else {
                        Text("—")
                    }
                }
                .font(.system(size: percentSize, weight: .semibold, design: .rounded))
                .monospacedDigit()
                Spacer()
                Image(systemName: batterySymbol)
                    .font(.system(size: batterySymbolSize))
                    .foregroundStyle(levelColor)
                    .contentTransition(.symbolEffect(.replace))
            }
            Gauge(value: Double(status.percent ?? 0), in: 0...100) {
                EmptyView()
            }
            .gaugeStyle(.linearCapacity)
            .labelsVisibility(.hidden)
            .tint(levelColor)

            Label(powerText, systemImage: powerSymbol)
                .font(.headline)
                .foregroundStyle(powerColor)
                .contentTransition(.symbolEffect(.replace))

        }
    }

    // MARK: Wording, symbols, colors

    #if os(macOS)
    private static let cornerRadius: CGFloat = 18

    private var linkText: String {
        switch status.link {
        case .connected: "Connected by USB"
        case .connecting: "Starting"
        case .notConnected: "Not Connected"
        }
    }

    private let connectingText = "Starting…"
    private let notConnectedHint = "Plug the Joy-Con into this Mac with a USB adapter or cable that carries data. A charge-only cable charges it, but the Mac can't see it."
    #else
    private static let cornerRadius: CGFloat = 28

    private var linkText: String {
        switch status.link {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .notConnected: "Not Connected"
        }
    }

    private let connectingText = "Connecting…"
    private let notConnectedHint = "Press any button on the Joy-Con to connect it. Not paired yet? Hold the sync button on its rail until the lights sweep."
    #endif

    private var linkColor: Color {
        switch status.link {
        case .connected: .green
        case .connecting: .orange
        case .notConnected: Color.tertiaryLabel
        }
    }

    private var isCharging: Bool {
        status.power == .charging
    }

    /// On external power, not charging, and the Joy-Con says its battery is full.
    private var isCharged: Bool {
        status.power == .pluggedIn && status.level == 9
    }

    /// As in the system battery widget: green on power, red when low, neutral otherwise.
    private var levelColor: Color {
        if isCharging || isCharged {
            return .green
        }
        if let percent = status.percent, percent <= 20 {
            return .red
        }
        return .primary
    }

    private var batterySymbol: String {
        if isCharging { return "battery.100percent.bolt" }
        switch status.percent ?? 0 {
        case 88...: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private var powerText: String {
        switch status.power {
        case .charging: "Charging"
        case .pluggedIn: isCharged ? "Charged" : "Plugged In, Not Charging"
        case .battery: "Not Charging"
        case nil: "Charging Unknown"
        }
    }

    private var powerSymbol: String {
        switch status.power {
        case .charging: "bolt.fill"
        case .pluggedIn: isCharged ? "checkmark.circle.fill" : "powerplug"
        case .battery: "bolt.slash"
        case nil: "questionmark.circle"
        }
    }

    private var powerColor: Color {
        isCharging || isCharged ? .green : .secondary
    }

    private var accessibilityText: String {
        var parts = [status.side.title, linkText]
        if status.link == .connected {
            if let percent = status.percent {
                parts.append("battery about \(percent) percent")
            }
            parts.append(powerText)
        }
        return parts.joined(separator: ", ")
    }
}

/// A plain Joy-Con silhouette: rounded on the outer side, with its stick.
struct JoyConGlyph: View {
    let side: JoyConSide
    let lit: Bool

    var body: some View {
        let outer: CGFloat = 15, inner: CGFloat = 4
        let shape = side == .left
            ? UnevenRoundedRectangle(topLeadingRadius: outer, bottomLeadingRadius: outer,
                                     bottomTrailingRadius: inner, topTrailingRadius: inner,
                                     style: .continuous)
            : UnevenRoundedRectangle(topLeadingRadius: inner, bottomLeadingRadius: inner,
                                     bottomTrailingRadius: outer, topTrailingRadius: outer,
                                     style: .continuous)
        shape
            .fill(side.color.gradient)
            .opacity(lit ? 1 : 0.35)
            .overlay {
                VStack {
                    if side == .right { Spacer().frame(height: 26) }
                    Circle()
                        .fill(.black.opacity(0.3))
                        .frame(width: 13, height: 13)
                    Spacer()
                }
                .padding(.top, 11)
            }
            .accessibilityHidden(true)
    }
}

extension Color {
    /// Behind the cards.
    static var groupedBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemGroupedBackground)
        #endif
    }

    /// A card's background.
    static var cardBackground: Color {
        #if os(macOS)
        Color(nsColor: .quaternarySystemFill)
        #else
        Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }

    static var tertiaryLabel: Color {
        #if os(macOS)
        Color(nsColor: .tertiaryLabelColor)
        #else
        Color(uiColor: .tertiaryLabel)
        #endif
    }
}
