import SwiftUI

struct ContentView: View {
    let monitor: JoyConMonitor
    /// Also set by the Help menu command (JoyConStatusApp).
    @Binding var showingHelp: Bool

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Joy-Con")
                .toolbar {
                    ToolbarItem(placement: helpPlacement) {
                        Button("Help", systemImage: "questionmark") {
                            showingHelp = true
                        }
                    }
                    if monitor.isSearching {
                        ToolbarItem(placement: .status) {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Looking for Joy-Con…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .sheet(isPresented: $showingHelp) {
                    HelpView(monitor: monitor)
                }
        }
    }

    private var helpPlacement: ToolbarItemPlacement {
        #if os(macOS)
        .primaryAction
        #else
        .topBarTrailing
        #endif
    }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        // The Mac reads USB only: there is no Bluetooth state to explain.
        cards
        #else
        switch monitor.bluetooth {
        case .off:
            ContentUnavailableView {
                Label("Bluetooth Is Off", systemImage: "antenna.radiowaves.left.and.right.slash")
            } description: {
                Text("Turn on Bluetooth in Control Center or Settings to see your Joy-Con.")
            }
        case .unauthorized:
            ContentUnavailableView {
                Label("Bluetooth Access Needed", systemImage: "hand.raised")
            } description: {
                Text("Joy-Con Status reads your Joy-Con over Bluetooth. Allow access in Settings.")
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        case .unsupported:
            ContentUnavailableView(
                "Bluetooth Isn't Available",
                systemImage: "antenna.radiowaves.left.and.right.slash",
                description: Text("This device can't connect to Bluetooth controllers."))
        case .starting, .on:
            cards
        }
        #endif
    }

    private var cards: some View {
        let layout = isCompact || dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 20))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                layout {
                    JoyConCard(status: monitor.left)
                    JoyConCard(status: monitor.right)
                }
                Text("Battery level is estimated from each Joy-Con's battery voltage, because a Joy-Con doesn't report a percentage. The estimate reads high while charging.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            }
            .padding(20)
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
        }
        .background(Color.groupedBackground)
    }
}
