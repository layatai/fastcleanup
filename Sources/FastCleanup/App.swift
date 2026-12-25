import SwiftUI

@main
struct FastCleanupApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        MenuBarExtra {
            RootView().environmentObject(state)
        } label: {
            Image(systemName: state.disk.usedFraction > 0.9
                  ? "externaldrive.fill.badge.exclamationmark" : "sparkles")
                .accessibilityLabel(state.disk.usedFraction > 0.9 ? "FastCleanup, disk almost full" : "FastCleanup")
        }
        .menuBarExtraStyle(.window)
        .commands { AppCommands(state: state, window: .shared) }

        Settings { SettingsView().environmentObject(state) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false    // one window of each kind; no tab commands
        // Back to a pure menu-bar utility once the last real window closes.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated {
                let hasWindow = NSApp.windows.contains {
                    $0 !== closing && ($0.isVisible || $0.isMiniaturized) && $0.styleMask.contains(.titled)
                }
                if !hasWindow { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }

    /// Opening the app again (Finder, Spotlight, Dock) shows its window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { ResultsWindowController.shared.show(state: .shared) }
        return true
    }
}

/// Every toolbar action, reachable from the menu bar too.
struct AppCommands: Commands {
    @ObservedObject var state: AppState
    @ObservedObject var window: WindowModel

    private var category: CategoryResult? { state.visibleResults.first { $0.id == window.page } }

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button("Find") { window.focusSearch() }
                .keyboardShortcut("f").disabled(category == nil)
        }
        CommandGroup(before: .toolbar) {
            Button(window.isSidebarHidden ? "Show Sidebar" : "Hide Sidebar") { window.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            Button(window.showDetails ? "Hide Details" : "Show Details") { window.showDetails.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option]).disabled(category == nil)
            Picker("Show Items", selection: $window.filter) {
                ForEach(DetailWindowView.ItemFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .disabled(category?.hasRatings != true)
            Divider()
        }
        CommandMenu("Go") {
            Button("Back") { window.goBack() }.keyboardShortcut("[").disabled(window.backStack.isEmpty)
            Button("Forward") { window.goForward() }.keyboardShortcut("]").disabled(window.forwardStack.isEmpty)
            Divider()
            Button("Overview") {     // also brings back a closed window
                window.page = WindowModel.overviewID
                ResultsWindowController.shared.show(state: state)
            }
            .keyboardShortcut("1")
        }
        CommandMenu("Cleanup") {
            Button("Scan Again") { state.scan() }.keyboardShortcut("r").disabled(state.isBusy)
            Button("Stop Scanning") { state.cancelScan() }.keyboardShortcut(".").disabled(!state.isScanning)
            Divider()
            Button("Clean Selected Categories…") { review(state.selected) }.disabled(!state.canCleanSelection)
            Button("Clean This Category…") { if let category { review([category.id]) } }
                .disabled(category == nil || state.isBusy)
            Divider()
            Button("Archive Inactive Projects…") { ProjectArchiveWindowController.shared.show(state: state) }
        }
    }

    private func review(_ categories: Set<String>) {
        ResultsWindowController.shared.show(state: state)
        window.review(categories)
    }
}
