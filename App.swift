import SwiftUI

@main
struct NASManagerApp: App {
    @StateObject private var settings: SettingsStore
    @StateObject private var monitor: ConnectionMonitor

    init() {
        let settings = SettingsStore()
        _settings = StateObject(wrappedValue: settings)
        _monitor = StateObject(wrappedValue: ConnectionMonitor(settings: settings))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settings)
                .environmentObject(monitor)
        }
    }
}
