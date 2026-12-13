import SwiftUI

@main
struct OpenScreenshotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        // Placeholder scene: settings live in SettingsWindowController
        // (the Settings scene can't be opened from an AppKit menu on
        // macOS 14+ without deprecation warnings).
        SwiftUI.Settings {
            EmptyView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppServices.shared.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppServices.shared.willTerminate()
        return .terminateNow
    }

    // Handle `openscreenshot://` URL scheme actions and image files opened into the editor.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme?.lowercased() == "openscreenshot" {
                AppServices.shared.capture.handleExternalURL(url)
                continue
            }
            if let image = NSImage(contentsOf: url)?.cgImage {
                EditorWindowController.open(image: image, sourceURL: url)
            }
        }
    }
}
