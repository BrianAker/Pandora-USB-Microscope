import SwiftUI

@main
struct PandoraUSBMicroscopeApp: App {
    @StateObject private var captureController = CaptureController()

    var body: some Scene {
        WindowGroup {
            MainWindowView()
                .environmentObject(captureController)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Capture Snapshot") {
                    captureController.captureSnapshot()
                }
                .keyboardShortcut("s", modifiers: [.command])

                Button(captureController.isRecording ? "Stop Recording" : "Start Recording") {
                    captureController.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [.command])
            }
        }

        Settings {
            SettingsView()
                .environmentObject(captureController)
        }
    }
}
