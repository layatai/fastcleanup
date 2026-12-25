import SwiftUI
import AppKit

/// A full, native results window: overview and categories in the sidebar, a sortable item
/// table, and an inspector that explains each rating. Opened from the menu-bar panel.
struct DetailWindowView: View {
    @EnvironmentObject var state: AppState
    private static let overviewID = "overview"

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

    @State private var page: String? = overviewID
    @State private var selection = Set<ScanItem.ID>()
    @State private var sortOrder = [KeyPathComparator(\ScanItem.size, order: .reverse)]
    @State private var search = ""
    @State private var filter = ItemFilter.all
    @State private var showInspector = true
    @State private var reviewing: ReviewRequest?

    private struct ReviewRequest: Identifiable {
        let id = UUID()
        let categories: Set<String>
    }

    private var current: CategoryResult? { state.visibleResults.first { $0.id == page } }

    private func rows(_ category: CategoryResult) -> [ScanItem] {
        category.items
            .filter { filter.matches($0) && (search.isEmpty || $0.path.localizedCaseInsensitiveContains(search)) }
            .sorted(using: sortOrder)
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        // AppKit crashes in layout if the sidebar, table and inspector can't all fit (below ~840).
        .frame(minWidth: 940, minHeight: 480)
        .toolbar { toolbar }
        .sheet(item: $reviewing) { request in
            CleanReviewView(categoryIDs: request.categories) { reviewing = nil }
                .frame(width: 440)
        }
        .onChange(of: page) { selection = []; filter = .all; search = "" }
    }

    private func review(_ categories: Set<String>) { reviewing = ReviewRequest(categories: categories) }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $page) {
            Label("Overview", systemImage: "gauge.with.dots.needle.33percent").tag(Self.overviewID)
            if !state.visibleResults.isEmpty {
                Section("Categories") {
                    ForEach(state.visibleResults) { sidebarRow($0).tag($0.id) }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 230, ideal: 290, max: 300)
    }

    private func sidebarRow(_ r: CategoryResult) -> some View {
        HStack(spacing: 8) {
            SelectionToggle(result: r)
            HoverCategoryActionIcon(
                result: r,
                size: 22,
                actionOnHover: !r.definition.isCommandBased,
                onRequestCleanup: { review([$0.id]) }
            )
            Text(r.definition.title).lineLimit(1)
            if r.definition.safety == .caution {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 8)).foregroundStyle(.orange)
                    .accessibilityLabel("Check first")
            }
            Spacer(minLength: 4)
            Text(r.sizeText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .help(r.definition.subtitle)
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if state.results.isEmpty {
            if state.isScanning {
                ScanningView()
            } else {
                ContentUnavailableView {
                    Label("No results yet", systemImage: "sparkles")
                } description: {
                    Text("Scan to find caches, build artifacts, and junk you can remove.")
                } actions: {
                    Button("Scan Now") { state.scan() }.buttonStyle(.borderedProminent)
                }
            }
        } else if let category = current {
            categoryPage(category)
        } else {
            OverviewView(onOpen: { page = $0 }, onReview: review)
        }
    }

    private func categoryPage(_ category: CategoryResult) -> some View {
        let rows = rows(category)
        return VStack(spacing: 0) {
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
        .navigationTitle(category.definition.title)
        .navigationSubtitle(rows.count == category.count
                            ? "\(category.countText) · \(category.sizeText)"
                            : "\(rows.count.formatted()) of \(category.countText)")
        .inspector(isPresented: $showInspector) {
            inspector(category, rows: rows).inspectorColumnWidth(min: 200, ideal: 240, max: 260)
        }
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
            .width(min: 150, ideal: 280)
            TableColumn("Rating", value: \.ratingOrder) { RatingBadge(advice: $0.advice) }
                .width(min: 90, ideal: 110)
            TableColumn("Modified", value: \.sortableModified) { item in
                Text(item.modified.map(Format.relativeDate) ?? "—").foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 95)
            TableColumn("Size", value: \.size) { item in
                Text(cat.definition.isCommandBased ? cat.sizeText : Format.bytes(item.size)).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 70, ideal: 85)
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

    // MARK: Inspector

    @ViewBuilder private func inspector(_ cat: CategoryResult, rows: [ScanItem]) -> some View {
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

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if let message = state.statusMessage {
                Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Button { state.scan() } label: {
                Label(state.isScanning ? "Scanning…" : "Scan Again", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r")
            .help("Scan again (⌘R)")
            .disabled(state.isScanning || state.isCleaning || state.isArchiving)

            if let category = current {
                Picker("Filter", selection: $filter) {
                    ForEach(ItemFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .help("Show items by rating")
                Button { review([category.id]) } label: {
                    Label(category.separateCleanupButtonTitle(useTrash: state.useTrash) + "…",
                          systemImage: category.definition.actionLabel.icon)
                }
                .help(category.definition.actionLabel.text)
                .disabled(state.isCleaning || state.isScanning || state.isArchiving)
                Button { showInspector.toggle() } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .help("Show or hide details")
            }
        }
        if current != nil {
            ToolbarItem(placement: .primaryAction) {
                SearchField(text: $search).frame(minWidth: 120, idealWidth: 200, maxWidth: 200)
            }
        }
    }
}

/// `.searchable` misses the ✕ button when the field isn't focused, leaving the list filtered.
private struct SearchField: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Name or path"
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed)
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
