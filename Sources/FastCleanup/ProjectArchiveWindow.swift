import AppKit
import SwiftUI

@MainActor
final class ProjectArchiveWindowController: NSObject, NSWindowDelegate {
    static let shared = ProjectArchiveWindowController()
    private var window: NSWindow?

    func show(state: AppState) {
        if window == nil {
            let host = NSHostingController(
                rootView: ProjectArchiveView().environmentObject(state)
            )
            host.sceneBridgingOptions = [.all]
            let newWindow = NSWindow(contentViewController: host)
            newWindow.styleMask = [
                .titled, .closable, .miniaturizable, .resizable, .fullSizeContentView,
            ]
            newWindow.title = "Archive Projects"
            newWindow.setContentSize(NSSize(width: 820, height: 640))
            newWindow.contentMinSize = NSSize(width: 680, height: 500)
            newWindow.isReleasedWhenClosed = false
            newWindow.delegate = self
            newWindow.center()
            newWindow.setFrameAutosaveName("FastCleanupProjectArchiveWindow")
            window = newWindow
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        let closingWindow = notification.object as? NSWindow
        let hasAnotherVisibleWindow = NSApp.windows.contains {
            $0 !== closingWindow && $0.isVisible && $0.styleMask.contains(.titled)
        }
        if !hasAnotherVisibleWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
