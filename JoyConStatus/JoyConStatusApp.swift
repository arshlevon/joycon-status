import SwiftUI

@main
struct JoyConStatusApp: App {
    @State private var monitor = JoyConMonitor()
    @State private var showingHelp = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        #if os(macOS)
        // One window; the app quits when it closes.
        Window("Joy-Con", id: "main") {
            ContentView(monitor: monitor, showingHelp: $showingHelp)
                .frame(minWidth: 620, minHeight: 460)
                .task { monitor.start() }
        }
        // Tall enough for a connected Joy-Con's card with its buttons.
        .defaultSize(width: 760, height: 780)
        .windowResizability(.contentMinSize)
        .onChange(of: scenePhase) { _, phase in phaseChanged(phase) }
        .commands { helpCommand }
        #else
        WindowGroup {
            ContentView(monitor: monitor, showingHelp: $showingHelp)
                .task { monitor.start() }
        }
        .onChange(of: scenePhase) { _, phase in phaseChanged(phase) }
        .commands { helpCommand }
        #endif
    }

    /// The toolbar's Help button, also in the Help menu (and the iPad's menu bar).
    private var helpCommand: some Commands {
        CommandGroup(replacing: .help) {
            Button("Joy-Con Status Help") {
                showingHelp = true
            }
            .keyboardShortcut("?", modifiers: .command)
        }
    }

    private func phaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active: monitor.start()
        case .background: monitor.stop()
        default: break
        }
    }
}
