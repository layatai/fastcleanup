import SwiftUI
import AppKit

/// A full, native results window: overview and categories in the sidebar, a sortable item
/// table, and a details pane that explains each rating. Opened from the menu-bar panel.
struct DetailWindowView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var model = WindowModel.shared

    enum ItemFilter: String, CaseIterable, Identifiable {
        case all = "All items", first = "Clean first", review = "Review", keep = "Keep for now", inUse = "In use"
        var id: Self { self }

        func matches(_ item: ScanItem) -> Bool {
            switch self {
            case .all: true
            case .first: item.ratingOrder == 0
            case .review: item.ratingOrder == 1
            case .keep: item.ratingOrder == 2
            case .inUse: item.advice?.inUse == true
            }
        }
    }

    @State private var selection = Set<ScanItem.ID>()
    @State private var sortOrder = [KeyPathComparator(\ScanItem.size, order: .reverse)]
    @State private var search = ""

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var current: CategoryResult? { state.visibleResults.first { $0.id == model.page } }

    private var isOverview: Bool { model.page == WindowModel.overviewID }

    private func rows(_ category: CategoryResult) -> [ScanItem] {
        category.items
            .filter { model.filter.matches($0) && (search.isEmpty || $0.path.localizedCaseInsensitiveContains(search)) }
            .sorted(using: sortOrder)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $model.columns) {
            sidebar
        } detail: {
            detail
                .overlay(alignment: .bottom) { statusToast }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.statusMessage)
        }
        // Room for the sidebar, table and details side by side.
        .frame(minWidth: 960, minHeight: 480)
        .toolbar { toolbar }
        .sheet(item: $model.reviewing) { request in
            CleanReviewView(categoryIDs: request.categories) { model.reviewing = nil }
                .frame(width: 440)
        }
        .onChange(of: state.isScanning ? nil : state.visibleResults.map(\.id)) { _, ids in
            if let ids { model.keepPages(ids) }
        }
        .onChange(of: model.page) { selection = []; model.filter = .all; search = "" }
    }

    /// Floats over the content, so long errors aren't cut off in the toolbar.
    @ViewBuilder private var statusToast: some View {
        if let message = state.statusMessage {
            Text(message).font(.callout).multilineTextAlignment(.center)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .shadow(radius: 6, y: 2)
                .padding(16)
                .transition(.opacity)
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: Binding<String?>(get: { model.page }, set: { if let id = $0 { model.page = id } })) {
            Label("Overview", systemImage: "gauge.with.dots.needle.33percent").tag(WindowModel.overviewID)
            // Grouped as on Overview, so "Check first" is said once and not on every row.
            ForEach(CleanCost.allCases, id: \.self) { cost in
                let group = state.visibleResults.filter { $0.definition.cleanCost == cost }
                if !group.isEmpty {
                    Section(cost.title) { ForEach(group) { sidebarRow($0).tag($0.id) } }
                }
            }
        }
        .listStyle(.sidebar)
        .toolbar(removing: .sidebarToggle)   // ours stays visible when the sidebar is hidden
        .navigationSplitViewColumnWidth(min: 230, ideal: 290, max: 300)
    }

    private func sidebarRow(_ r: CategoryResult) -> some View {
        HStack(spacing: 8) {
            SelectionToggle(result: r)
            HoverCategoryActionIcon(
                result: r,
                size: 22,
                actionOnHover: !r.definition.isCommandBased,
                onRequestCleanup: { model.review([$0.id]) }
            )
            Text(r.definition.title).lineLimit(1)
            Spacer(minLength: 4)
            Text(r.sizeText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .help("\(r.definition.title)\n\(r.definition.subtitle)")   // long titles are cut off here
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if state.isScanning && current == nil && (state.results.isEmpty || !isOverview) {
            ScanningView().navigationTitle("Scanning…").navigationSubtitle("")
        } else if state.results.isEmpty {
            Group {
                ContentUnavailableView {
                    Label("No results yet", systemImage: "sparkles")
                } description: {
                    Text("Scan to find caches, build artifacts, and junk you can remove.")
                } actions: {
                    Button("Scan Now") { state.scan() }.buttonStyle(.borderedProminent)
                }
            }
            .navigationTitle("Overview").navigationSubtitle("")
        } else if let category = current {
            categoryPage(category)
        } else {
            OverviewView(onOpen: { model.page = $0 }, onReview: model.review)
        }
    }

    private func categoryPage(_ category: CategoryResult) -> some View {
        let rows = rows(category)
        // Not `.inspector`: AppKit throws in layout when a rescan replaces a page that has one.
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                FclonesSuggestionBanner()
                if let report = state.lastClean {
                    CleanReportView(report: report) { state.lastClean = nil }.padding(10)
                }
                table(category, rows: rows)
                    .overlay {
                        if rows.isEmpty && !category.items.isEmpty {
                            ContentUnavailableView("No matching items", systemImage: "line.3.horizontal.decrease.circle",
                                                   description: Text("Change the filter or search."))
                        }
                    }
            }
            .frame(minWidth: 480)   // all four columns, so Size is never pushed out of view
            if model.showDetails {
                Divider()
                details(category, rows: rows).frame(width: 240)
            }
        }
        .navigationTitle(category.definition.title)
        .navigationSubtitle(rows.count == category.count
                            ? "\(category.countText) · \(category.sizeText)"
                            : "\(rows.count.formatted()) of \(category.countText)"
                                + (model.filter == .all ? "" : " · \(model.filter.rawValue)"))
    }

    private func table(_ cat: CategoryResult, rows: [ScanItem]) -> some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { item in
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Text(item.location).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                }
                .help(item.path)
            }
            .width(min: 150, ideal: 170)
            TableColumn("Rating", value: \.ratingOrder) { RatingBadge(advice: $0.advice) }
                .width(min: 90, ideal: 95)
            TableColumn("Modified", value: \.sortableModified) { item in
                Text(item.modified.map(Format.relativeDate) ?? "—").foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 85)
            TableColumn("Size", value: \.size) { item in
                Text(cat.definition.isCommandBased ? cat.sizeText : Format.bytes(item.size)).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 75)
        }
        .contextMenu(forSelectionType: ScanItem.ID.self) { ids in
            rowMenu(ids, in: cat)
        } primaryAction: { ids in
            if let item = cat.items.first(where: { ids.contains($0.id) }) { FileActions.reveal(item.url) }
        }
    }

    @ViewBuilder private func rowMenu(_ ids: Set<ScanItem.ID>, in cat: CategoryResult) -> some View {
        let chosen = cat.items.filter { ids.contains($0.id) }
        if chosen.count == 1, let one = chosen.first {
            Button { FileActions.open(one.url) } label: { Label("Open", systemImage: "arrow.up.forward.app") }
            Button { FileActions.reveal(one.url) } label: { Label("Reveal in Finder", systemImage: "folder") }
            Divider()
            Button { FileActions.copy(one.path) } label: { Label("Copy Path", systemImage: "doc.on.doc") }
            Divider()
        }
        if !chosen.isEmpty && !cat.definition.isCommandBased { trashButton(chosen, in: cat) }
    }

    private func trashButton(_ items: [ScanItem], in cat: CategoryResult) -> some View {
        Button(role: .destructive) {
            state.trashItems(items, inCategory: cat.id)
            selection = []
        } label: {
            Label(items.count > 1 ? "Move \(items.count) Items to Trash" : "Move to Trash", systemImage: "trash")
        }
        .disabled(state.isCleaning)
    }

    // MARK: Details

    @ViewBuilder private func details(_ cat: CategoryResult, rows: [ScanItem]) -> some View {
        // Only visible rows: search and filters keep the selection of rows they hide.
        let chosen = rows.filter { selection.contains($0.id) }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if chosen.count == 1, let item = chosen.first {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).font(.headline)
                        Text(Format.displayPath(item.url)).font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
                        fact("Size", Format.bytes(item.size))
                        if let used = item.advice?.lastUsed { fact("Last used", Format.relativeDate(used)) }
                        if let project = item.advice?.project { fact("Project", Format.displayPath(project)) }
                    }
                    if let advice = item.advice {
                        VStack(alignment: .leading, spacing: 3) {
                            RatingBadge(advice: advice).font(.headline)
                            Text(advice.reason).foregroundStyle(.secondary)
                        }
                    }
                    Button("Reveal in Finder") { FileActions.reveal(item.url) }
                } else if chosen.count > 1 {
                    Text("\(chosen.count) items selected").font(.headline)
                    Text(Format.bytes(chosen.reduce(0) { $0 + $1.size })).foregroundStyle(.secondary)
                } else {
                    Text(cat.definition.title).font(.headline)
                    Text(cat.definition.subtitle).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("When cleaned").font(.headline)
                    Text(cat.definition.whenCleaned(useTrash: state.useTrash)).foregroundStyle(.secondary)
                }
                if !chosen.isEmpty && !cat.definition.isCommandBased { trashButton(chosen, in: cat) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary)
            Text(value).monospacedDigit().textSelection(.enabled)
        }
    }

    // MARK: Toolbar

    /// Items depend on the page, not on results: a rescan empties those and would make the toolbar jump.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.toggleSidebar() } label: { Label("Sidebar", systemImage: "sidebar.leading") }
                .help(model.isSidebarHidden ? "Show the sidebar (⌃⌘S)" : "Hide the sidebar (⌃⌘S)")
            HistoryButton(isBack: true)
            HistoryButton(isBack: false)
        }
        if !isOverview {
            // Has a title: a bare trash icon looks like it acts on the selected rows.
            ToolbarItem(placement: .primaryAction) {
                CleanCategoryButton(state: state)
            }
            toolbarGap
        }
        ToolbarItemGroup(placement: .primaryAction) {
            ScanButton(state: state)
            if !isOverview {
                Button { model.showDetails.toggle() } label: { Label("Details", systemImage: "sidebar.trailing") }
                    .help(model.showDetails ? "Hide details (⌥⌘I)" : "Show details (⌥⌘I)")
            }
        }
        if !isOverview {
            toolbarGap
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Filter", selection: $model.filter) {
                        ForEach(ItemFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                } label: {
                    Label(model.filter == .all ? "Filter" : "Filter: \(model.filter.rawValue)",
                          systemImage: "line.3.horizontal.decrease" + (model.filter == .all ? "" : ".circle.fill"))
                }
                .help(current?.hasRatings == true ? "Show items by rating" : "Items here aren't rated")
                .disabled(current?.hasRatings != true)
            }
            ToolbarItem(placement: .primaryAction) {
                SearchField(text: $search) { model.searchField = $0 }
                    .frame(minWidth: 120, idealWidth: 200, maxWidth: 200)
            }
        }
    }

    /// macOS 26 and later join neighboring items into one capsule unless they're spaced.
    @ToolbarContentBuilder private var toolbarGap: some ToolbarContent {
        if #available(macOS 26.0, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
    }
}

// These watch their state themselves: written inline in the toolbar, buttons kept looking
// enabled or disabled after that changed.

private struct HistoryButton: View {
    @ObservedObject private var model = WindowModel.shared
    let isBack: Bool

    var body: some View {
        Button { isBack ? model.goBack() : model.goForward() } label: {
            Label(isBack ? "Back" : "Forward", systemImage: isBack ? "chevron.backward" : "chevron.forward")
        }
        .help(isBack ? "Back (⌘[)" : "Forward (⌘])")
        .disabled((isBack ? model.backStack : model.forwardStack).isEmpty)
    }
}

private struct ScanButton: View {
    @ObservedObject var state: AppState

    var body: some View {
        if state.isScanning {
            Button { state.cancelScan() } label: { Label("Stop Scanning", systemImage: "xmark") }
                .help("Stop scanning (⌘.)")
        } else {
            Button { state.scan() } label: { Label("Scan Again", systemImage: "arrow.clockwise") }
                .help("Scan again (⌘R)")
                .disabled(state.isBusy)
        }
    }
}

private struct CleanCategoryButton: View {
    @ObservedObject var state: AppState
    @ObservedObject private var model = WindowModel.shared

    var body: some View {
        let category = state.visibleResults.first { $0.id == model.page }
        Button { if let category { model.review([category.id]) } } label: {
            Label((category?.separateCleanupButtonTitle(useTrash: state.useTrash) ?? "Clean Category") + "…",
                  systemImage: category?.definition.actionLabel.icon ?? "trash")
                .labelStyle(.titleAndIcon)
        }
        .help(category.map { "\($0.definition.title): \($0.definition.actionLabel.text)…" } ?? "")
        .disabled(category == nil || state.isBusy)
    }
}

/// `.searchable` misses the ✕ button when the field isn't focused, leaving the list filtered.
private struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let onCreate: (NSSearchField) -> Void

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Name or path"
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed)
        onCreate(field)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    @MainActor final class Coordinator: NSObject {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        @objc func changed(_ field: NSSearchField) { text.wrappedValue = field.stringValue }
    }
}
