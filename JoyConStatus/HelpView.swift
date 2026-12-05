import SwiftUI

/// How to connect a Joy-Con, what the readings mean, and the raw values behind them.
struct HelpView: View {
    let monitor: JoyConMonitor

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Connect a Joy-Con") {
                    #if os(macOS)
                    Label("Plug each Joy-Con into this Mac with a USB adapter or cable that carries data.",
                          systemImage: "cable.connector")
                    Label("A charge-only cable charges the Joy-Con, but the Mac can't see it.",
                          systemImage: "bolt")
                    Label("The Mac reads Joy-Cons over USB only, so their Bluetooth link stays free for your iPad or a console.",
                          systemImage: "arrow.left.arrow.right")
                    #else
                    Label("Press any button on a Joy-Con that's already paired with a console.",
                          systemImage: "hand.tap")
                    Label("To pair a new one, hold the small sync button on its rail until the player lights sweep.",
                          systemImage: "dot.radiowaves.left.and.right")
                    Label("A Joy-Con talks to one device at a time. If a console or another app such as SHARiT has it, close that first.",
                          systemImage: "arrow.left.arrow.right")
                    #endif
                }

                Section {
                    Text("Each Joy-Con sends its battery voltage and a charge-state value many times a second. The level shown is estimated from the voltage and rounded to 5%. “Charging” means the Joy-Con reports it is charging. “Plugged In, Not Charging” means it has external power but isn't charging; with a nearly full battery that shows as “Charged”.")
                } header: {
                    Text("About the Readings")
                }

                ForEach(JoyConSide.allCases, id: \.self) { side in
                    Section(side.title) {
                        readings(for: monitor.status(side))
                    }
                }
            }
            .navigationTitle("Help")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(macOS)
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
                #else
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
                #endif
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 500, minHeight: 540, idealHeight: 600)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    @ViewBuilder
    private func readings(for status: JoyConStatus) -> some View {
        if status.link == .connected {
            LabeledContent("Battery voltage") {
                Text(status.millivolts.map { "\($0) mV" } ?? "—")
                    .monospacedDigit()
            }
            LabeledContent("Charge state") {
                Text(status.chargeStateRaw.map { String(format: "0x%02X", $0) } ?? "—")
                    .monospacedDigit()
            }
            LabeledContent("Current (raw)") {
                Text(status.currentRaw.map { "\($0)" } ?? "—")
                    .monospacedDigit()
            }
        } else {
            Text("Not connected")
                .foregroundStyle(.secondary)
        }
    }
}
