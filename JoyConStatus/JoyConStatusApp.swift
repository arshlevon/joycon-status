import SwiftUI

@main
struct JoyConStatusApp: App {
    @State private var monitor = JoyConMonitor()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        #if os(macOS)
        // One window; the app quits when it closes.
        Window("Joy-Con", id: "main") {
            ContentView(monitor: monitor)
                .frame(minWidth: 620, minHeight: 460)
                .task { monitor.start() }
        }
        .defaultSize(width: 760, height: 540)
        .windowResizability(.contentMinSize)
        .onChange(of: scenePhase) { _, phase in phaseChanged(phase) }
        #else
        WindowGroup {
            ContentView(monitor: monitor)
                .task { monitor.start() }
        }
        .onChange(of: scenePhase) { _, phase in phaseChanged(phase) }
        #endif
    }

    private func phaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active: monitor.start()
        case .background: monitor.stop()
        default: break
        }
    }
}
