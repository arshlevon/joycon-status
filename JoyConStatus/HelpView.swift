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
                    Label("A Joy-Con talks to one device at a time. If a console or another app has it, close that first.",
                          systemImage: "arrow.left.arrow.right")
                    #endif
                }

                Section {
                    Text("Each Joy-Con reports its battery level, from 0 to 9, and whether it has external power and is charging, many times a second. The level is shown as a percentage to the nearest 10%. “Plugged In, Not Charging” means it has external power but isn't charging; with a full battery that shows as “Charged”.")
                } header: {
                    Text("About the Readings")
                }

                Section {
                    Text("A connected Joy-Con's card shows the Joy-Con held upright, with its shoulder buttons above it and SL and SR on the rail beside it. Each button lights up while you press it. The stick's cap moves with the stick, and lights up when you press the stick in.")
                } header: {
                    Text("Buttons and Stick")
                }

                ForEach(JoyConSide.allCases, id: \.self) { side in
                    Section(side.title) {
                        readings(for: monitor.status(side))
                    }
                }

                Section {
                } footer: {
                    MakerMark()
                        .padding(.top, 8)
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
            LabeledContent("Battery level") {
                Text(status.level.map { "\($0) of 9" } ?? "—")
                    .monospacedDigit()
            }
            LabeledContent("Power info") {
                Text(status.powerInfoRaw.map { String(format: "0x%02X", $0) } ?? "—")
                    .monospacedDigit()
            }
            LabeledContent("Battery voltage") {
                Text(status.millivolts.map { "\($0) mV" } ?? "—")
                    .monospacedDigit()
            }
        } else {
            Text("Not connected")
                .foregroundStyle(.secondary)
        }
    }
}
