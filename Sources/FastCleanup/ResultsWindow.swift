import AppKit
import SwiftUI

/// What the results window shows, shared with the menu bar's commands.
@MainActor
final class WindowModel: ObservableObject {
    static let shared = WindowModel()
    static let overviewID = "overview"

    struct ReviewRequest: Identifiable {
        let id = UUID()
        let categories: Set<String>
    }

    @Published var page = overviewID {
        didSet {
            guard page != oldValue, !isTraveling else { return }
            backStack.append(oldValue)
            forwardStack = []
        }
    }
    @Published private(set) var backStack: [String] = []
    @Published private(set) var forwardStack: [String] = []
    private var isTraveling = false
    @Published var columns = NavigationSplitViewVisibility.all
    @Published var filter = DetailWindowView.ItemFilter.all
    @Published var showDetails = true
    @Published var reviewing: ReviewRequest?
    weak var searchField: NSSearchField?

    var isSidebarHidden: Bool { columns == .detailOnly }
    func toggleSidebar() { columns = isSidebarHidden ? .all : .detailOnly }

    func goBack() {
        guard let target = backStack.popLast() else { return }
        forwardStack.append(page)
        travel(to: target)
    }

    func goForward() {
        guard let target = forwardStack.popLast() else { return }
        backStack.append(page)
        travel(to: target)
    }

    /// Forgets pages that a scan or cleanup removed, so Back never lands on one.
    func keepPages(_ categories: [String]) {
        let valid = Set(categories + [Self.overviewID])
        if !valid.contains(page) { travel(to: Self.overviewID) }
        func pruned(_ stack: [String]) -> [String] {
            var kept: [String] = []
            for id in stack where valid.contains(id) && id != kept.last { kept.append(id) }
            if kept.last == page { kept.removeLast() }
            return kept
        }
        backStack = pruned(backStack)
        forwardStack = pruned(forwardStack)
    }

    private func travel(to target: String) {
        isTraveling = true
        page = target
        isTraveling = false
    }

    func review(_ categories: Set<String>) { reviewing = ReviewRequest(categories: categories) }
    func focusSearch() { searchField?.window?.makeFirstResponder(searchField) }
}

/// Lazily creates and shows the native results window on demand. Using an AppKit
/// window (rather than a SwiftUI `Window` scene) keeps this menu-bar/agent app from
/// auto-opening a window at launch, and lets us flip the activation policy to
/// `.regular` only while the window is visible — so a Dock icon and app menu appear
/// when there's a real window, and disappear again once it closes.
@MainActor
final class ResultsWindowController {
    static let shared = ResultsWindowController()
    private var window: NSWindow?

    func show(state: AppState) {
        if window == nil {
            let host = NSHostingController(rootView: DetailWindowView().environmentObject(state))
            // Bridge SwiftUI navigationTitle / .toolbar into the real window chrome.
            host.sceneBridgingOptions = [.all]

            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.title = "FastCleanup"
            w.titlebarAppearsTransparent = false
            w.setContentSize(NSSize(width: 1100, height: 680))
            w.contentMinSize = NSSize(width: 960, height: 480)
            w.isReleasedWhenClosed = false
            w.center()
            w.setFrameAutosaveName("FastCleanupResultsWindow")
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
