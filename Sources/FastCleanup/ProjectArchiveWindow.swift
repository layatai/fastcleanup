import AppKit
import SwiftUI

@MainActor
final class ProjectArchiveWindowController {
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
            newWindow.center()
            newWindow.setFrameAutosaveName("FastCleanupProjectArchiveWindow")
            window = newWindow
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
