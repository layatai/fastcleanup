import SwiftUI
import AppKit

struct RootView: View {
    @EnvironmentObject var state: AppState
    @State private var showSettings = false
    @State private var expanded: Set<String> = []
    @State private var reviewing: Set<String>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // User-resizable panel size, persisted across launches. MenuBarExtra windows
    // aren't natively resizable, so we drive the frame from storage and resize it
    // via the corner grip below.
    @AppStorage("panelWidth") private var panelWidth: Double = 400
    @AppStorage("panelHeight") private var panelHeight: Double = 540
    @State private var resizeBase: CGSize?

    static let minSize = CGSize(width: 360, height: 420)
    static let maxSize = CGSize(width: 760, height: 1040)

    var body: some View {
        VStack(spacing: 0) {
            if showSettings {
                SettingsView(showSettings: $showSettings)
            } else {
                content
                Divider()
                FooterView(showSettings: $showSettings)
            }
        }
        .frame(width: panelWidth, height: panelHeight)
        .background(.background)
        .overlay { reviewOverlay }
        .overlay(alignment: .bottomTrailing) { resizeGrip }
    }

    @ViewBuilder private var content: some View {
        if state.isScanning && state.results.isEmpty {
            ScanningView().frame(maxHeight: .infinity)
        } else if state.results.isEmpty {
            EmptyStateView().frame(maxHeight: .infinity)
        } else {
            PanelHeader(onClean: { reviewing = state.selected })
            Divider()
            ScrollView {
                VStack(spacing: 10) {
                    if let report = state.lastClean {
                        CleanReportView(report: report) { state.lastClean = nil }
                    }
                    CategoryList(expanded: $expanded, onReview: { reviewing = [$0] })
                }
                .padding(8)
            }
            .frame(maxHeight: .infinity)
            FclonesSuggestionBanner()
        }
    }

    private var resizeGrip: some View {
        ResizeGrip()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let base = resizeBase ?? CGSize(width: panelWidth, height: panelHeight)
                        if resizeBase == nil { resizeBase = base }
                        panelWidth = min(max(base.width + value.translation.width,
                                             Self.minSize.width), Self.maxSize.width)
                        panelHeight = min(max(base.height + value.translation.height,
                                             Self.minSize.height), Self.maxSize.height)
                    }
                    .onEnded { _ in resizeBase = nil }
            )
            .help("Drag to resize")
    }

    // In the panel itself: a menu-bar panel closes when another window takes focus.
    private var reviewOverlay: some View {
        ZStack {
            if let reviewing {
                Color.black.opacity(0.22)
                    .onTapGesture { self.reviewing = nil }
                    .accessibilityHidden(true)
                CleanReviewView(categoryIDs: reviewing) { self.reviewing = nil }
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .shadow(radius: 20, y: 6)
                    .padding(16)
                    .accessibilityAddTraits(.isModal)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: reviewing)
    }
}

/// Classic macOS bottom-right resize grip (diagonal ticks). Shows a frame-resize
/// pointer on hover where the OS supports it (macOS 15+).
struct ResizeGrip: View {
    var body: some View {
        let grip = Canvas { ctx, size in
            var p = Path()
            for off in stride(from: 1.0, through: 9.0, by: 4.0) {
                p.move(to: CGPoint(x: size.width - 1, y: size.height - off))
                p.addLine(to: CGPoint(x: size.width - off, y: size.height - 1))
            }
            ctx.stroke(p, with: .color(.secondary.opacity(0.55)), lineWidth: 1.3)
        }
        .frame(width: 15, height: 15)

        if #available(macOS 15.0, *) {
            grip.pointerStyle(.frameResize(position: .bottomTrailing))
        } else {
            grip
        }
    }
}

/// Free space, the goal, and the one main action.
struct PanelHeader: View {
    @EnvironmentObject var state: AppState
    let onClean: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                FreeSpaceText()
                GoalLine()
            }
            if state.isScanning {
                HStack(spacing: 8) {
                    ProgressView(value: state.progress.fraction)
                        .accessibilityLabel("Scanning")
                    Button("Cancel") { state.cancelScan() }.controlSize(.small)
                }
            } else {
                Button(action: onClean) {
                    Group {
                        if state.isCleaning { Text("Cleaning…") }
                        else if state.selected.isEmpty { Text("Select something to clean") }
                        else { Text("Clean \(Format.bytes(state.selectedSize))…").monospacedDigit() }
                    }
                    .frame(maxWidth: .infinity)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!state.canCleanSelection)
            }
        }
        .padding(14)
    }
}

struct CategoryList: View {
    @EnvironmentObject var state: AppState
    @Binding var expanded: Set<String>
    let onReview: (String) -> Void

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(state.visibleResults) { r in
                CategoryRow(result: r,
                            isSelected: state.selected.contains(r.id),
                            isExpanded: expanded.contains(r.id),
                            onToggleSelect: { state.toggle(r.id) },
                            onToggleExpand: { expanded.formSymmetricDifference([r.id]) },
                            onRequestCleanCategory: { onReview(r.id) })
            }
        }
    }
}

private struct CategoryCleanupTriggerButton: View {
    @EnvironmentObject private var state: AppState
    let result: CategoryResult
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(
                result.separateCleanupButtonTitle(useTrash: state.useTrash),
                systemImage: result.definition.actionLabel.icon
            )
        }
        .disabled(state.isCleaning || state.isScanning)
    }
}

private struct CategoryCleanupConfirmationModifier: ViewModifier {
    @EnvironmentObject private var state: AppState
    let result: CategoryResult
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content
        .confirmationDialog(
            "\(result.separateCleanupButtonTitle(useTrash: state.useTrash)): \(result.definition.title)?",
            isPresented: $isPresented,
            titleVisibility: .visible
        ) {
            Button(
                result.separateCleanupActionTitle(useTrash: state.useTrash),
                role: .destructive
            ) {
                state.cleanCategory(result.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(result.separateCleanupConfirmationMessage(useTrash: state.useTrash))
        }
    }
}

extension View {
    fileprivate func categoryCleanupConfirmation(
        result: CategoryResult,
        isPresented: Binding<Bool>
    ) -> some View {
        modifier(CategoryCleanupConfirmationModifier(result: result, isPresented: isPresented))
    }
}

enum CategoryActionIconPresentation {
    static func showsAction(actionOnHover: Bool, isHovered: Bool, isConfirming: Bool) -> Bool {
        actionOnHover && (isHovered || isConfirming)
    }

    static func usesExternalConfirmation(hasExternalHandler: Bool) -> Bool {
        hasExternalHandler
    }
}

/// Shows the category glyph at rest and turns it into the category-only action
/// when the pointer hovers over the icon.
struct HoverCategoryActionIcon: View {
    @EnvironmentObject private var state: AppState
    let result: CategoryResult
    var size: CGFloat = 28
    var actionOnHover = true
    var onRequestCleanup: ((CategoryResult) -> Void)?
    @State private var isHovered = false
    @State private var isConfirmingCleanup = false

    private var definition: CategoryDefinition { result.definition }
    private var showsAction: Bool {
        CategoryActionIconPresentation.showsAction(
            actionOnHover: actionOnHover,
            isHovered: isHovered,
            isConfirming: isConfirmingCleanup
        )
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: max(5, size / 4))
                .fill(definition.tint.opacity(showsAction ? 0.28 : 0.18))

            Image(systemName: definition.systemImage)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(definition.tint)
                .opacity(showsAction ? 0 : 1)

            CategoryCleanupTriggerButton(result: result) {
                if CategoryActionIconPresentation.usesExternalConfirmation(
                    hasExternalHandler: onRequestCleanup != nil
                ), let onRequestCleanup {
                    onRequestCleanup(result)
                } else {
                    isConfirmingCleanup = true
                }
            }
                .labelStyle(.iconOnly)
                .font(.system(size: size * 0.52, weight: .semibold))
                .foregroundStyle(definition.tint)
                .buttonStyle(.plain)
                .opacity(showsAction ? 1 : 0)
                .allowsHitTesting(showsAction)
        }
        .categoryCleanupConfirmation(result: result, isPresented: $isConfirmingCleanup)
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .onHover { isHovered = actionOnHover && $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .help(showsAction
              ? result.separateCleanupButtonTitle(useTrash: state.useTrash)
              : definition.title)
    }
}

struct CategoryRow: View {
    @EnvironmentObject var state: AppState
    let result: CategoryResult
    let isSelected: Bool
    let isExpanded: Bool
    let onToggleSelect: () -> Void
    let onToggleExpand: () -> Void
    let onRequestCleanCategory: () -> Void
    @State private var hoveredItem: ScanItem.ID?
    private var def: CategoryDefinition { result.definition }
    private var revealURL: URL? { result.topItems.first?.url ?? def.roots.first }

    @ViewBuilder private func itemMenu(_ item: ScanItem) -> some View {
        Button { FileActions.open(item.url) } label: { Label("Open", systemImage: "arrow.up.forward.app") }
        Button { FileActions.reveal(item.url) } label: { Label("Reveal in Finder", systemImage: "folder") }
        Divider()
        Button { FileActions.copy(item.path) } label: { Label("Copy Path", systemImage: "doc.on.doc") }
        Button { FileActions.copy(item.name) } label: { Label("Copy Name", systemImage: "textformat") }
        Divider()
        Button(role: .destructive) { state.trashItem(item, inCategory: def.id) } label: {
            Label("Move to Trash", systemImage: "trash")
        }
    }

    @ViewBuilder private var categoryMenu: some View {
        if let u = revealURL {
            Button { FileActions.reveal(u) } label: { Label("Reveal in Finder", systemImage: "folder") }
        }
        Button(action: onToggleSelect) {
            Label(isSelected ? "Deselect" : "Select",
                  systemImage: isSelected ? "circle" : "checkmark.circle.fill")
        }
        Button(action: onToggleExpand) {
            Label(isExpanded ? "Collapse" : "Expand Items",
                  systemImage: isExpanded ? "chevron.down" : "chevron.right")
        }
        Divider()
        if let root = def.roots.first {
            Button { FileActions.copy(root.path) } label: { Label("Copy Path", systemImage: "doc.on.doc") }
        }
        Button { FileActions.copy(Format.bytes(result.totalSize)) } label: {
            Label("Copy Size", systemImage: "number")
        }
        Divider()
        Button(role: .destructive) { onRequestCleanCategory() } label: {
            Label(def.actionLabel.text, systemImage: def.actionLabel.icon)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: onToggleSelect) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18))
                        .foregroundStyle(isSelected ? def.tint : Color.secondary.opacity(0.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Select \(def.title)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])

                HoverCategoryActionIcon(
                    result: result,
                    size: 24,
                    actionOnHover: !def.isCommandBased,
                    onRequestCleanup: { _ in onRequestCleanCategory() }
                )

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(def.title).lineLimit(1)
                            if def.safety == .caution {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 9)).foregroundStyle(.orange)
                                    .accessibilityLabel("Check first")
                            }
                        }
                        Text(result.detailText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(result.sizeText).monospacedDigit()
                        .foregroundStyle(result.totalSize == 0 ? .secondary : .primary)
                }
                .help(def.subtitle)
                .contentShape(Rectangle())
                .onTapGesture(perform: onToggleSelect)
                if def.isCommandBased {
                    Button(action: onRequestCleanCategory) {
                        Image(systemName: "play.circle.fill").font(.system(size: 18))
                            .foregroundStyle(def.tint)
                    }
                    .buttonStyle(.plain)
                    .disabled(state.isCleaning || state.isScanning)
                    .help(def.actionLabel.text)
                    .accessibilityLabel(def.actionLabel.text)
                }
                // Nothing to disclose when the category has no measured items.
                Button(action: onToggleExpand) {
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "Hide items" : "Show items")
                .accessibilityLabel(isExpanded ? "Hide items" : "Show items")
                .opacity(result.items.isEmpty ? 0 : 1)
                .disabled(result.items.isEmpty)
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .contextMenu { categoryMenu }

            if isExpanded {
                VStack(spacing: 0) {
                    ForEach(result.topItems.prefix(8)) { item in
                        HStack(spacing: 8) {
                            Image(systemName: "doc").font(.system(size: 10)).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name).font(.caption2).lineLimit(1).truncationMode(.middle)
                                // Where it lives — disambiguates many same-named items (node_modules, dist…).
                                Text(Format.locationPath(item.url))
                                    .font(.system(size: 9)).foregroundStyle(.tertiary)
                                    .lineLimit(1).truncationMode(.head)
                            }
                            Spacer(minLength: 8)
                            if item.advice != nil {
                                RatingBadge(advice: item.advice).font(.caption2).foregroundStyle(.secondary)
                            }
                            Text(Format.bytes(item.size)).font(.caption2).foregroundStyle(.secondary)
                                .monospacedDigit()
                            if !def.isCommandBased {
                                Button { state.trashItem(item, inCategory: def.id) } label: {
                                    Image(systemName: "trash").font(.system(size: 11))
                                }
                                .buttonStyle(.plain).foregroundStyle(.red)
                                .opacity(hoveredItem == item.id ? 1 : 0)
                                .help("Move to Trash")
                                .frame(width: 16)
                            }
                        }
                        .padding(.vertical, 4).padding(.leading, 44).padding(.trailing, 12)
                        .contentShape(Rectangle())
                        .help(item.path)
                        .onHover { inside in
                            if inside { hoveredItem = item.id }
                            else if hoveredItem == item.id { hoveredItem = nil }
                        }
                        .onTapGesture(count: 2) { FileActions.reveal(item.url) }
                        .contextMenu { itemMenu(item) }
                    }
                    if result.count > 8 {
                        Text("+ \(result.count - 8) more").font(.caption2).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 44).padding(.bottom, 4)
                    }
                }
            }
        }
    }
}

struct FooterView: View {
    @EnvironmentObject var state: AppState
    @Binding var showSettings: Bool

    var body: some View {
        HStack(spacing: 12) {
            Button("Open FastCleanup") { ResultsWindowController.shared.show(state: state) }
                .keyboardShortcut("o")
            Spacer()
            if let message = state.statusMessage {
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Button { state.scan() } label: { Image(systemName: "arrow.clockwise") }
                .keyboardShortcut("r")
                .disabled(state.isScanning || state.isCleaning || state.isArchiving)
                .help(state.lastScan.map { "Scanned \(Format.relativeDate($0)). Scan again (⌘R)" } ?? "Scan (⌘R)")
                .accessibilityLabel("Scan again")
            Menu {
                Button("Archive Inactive Projects…") { ProjectArchiveWindowController.shared.show(state: state) }
                Button("Settings…") { showSettings = true }.keyboardShortcut(",")
                Divider()
                Button("Quit FastCleanup") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More")
        }
        .buttonStyle(.borderless)
        .padding(.leading, 14).padding(.trailing, 22).padding(.vertical, 9)
    }
}

/// Shown when `fclones` isn't installed on an APFS volume — offers a one-click
/// Homebrew install that unlocks the non-destructive node_modules dedupe action.
struct FclonesSuggestionBanner: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        if state.canSuggestFclones {
            HStack(spacing: 10) {
                Image(systemName: "wand.and.stars").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Shrink node_modules without deleting")
                        .font(.system(size: 12, weight: .medium))
                    Text("Install fclones to dedupe identical files via APFS clones.")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 8)
                Button { state.installFclones() } label: {
                    if state.isInstallingTool { ProgressView().controlSize(.small) }
                    else { Text("Install") }
                }
                .controlSize(.small)
                .disabled(state.isInstallingTool)
                .help("brew install fclones")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.tint.opacity(0.08))
        }
    }
}

struct EmptyStateView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                FreeSpaceText()
                Text("Scan to find caches, build artifacts, and junk you can safely remove.")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal, 30)
            }
            Button { state.scan() } label: {
                Label("Scan Now", systemImage: "magnifyingglass").frame(maxWidth: 160)
            }.controlSize(.large).buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
    }
}

struct ScanningView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(spacing: 18) {
            ProgressView(value: state.progress.fraction) {
                Text("Scanning…").font(.headline)
            } currentValueLabel: {
                Text(state.progress.current ?? "Preparing").font(.caption).foregroundStyle(.secondary)
            }
            .progressViewStyle(.linear).frame(width: 260)
            Text("\(state.progress.completed) / \(state.progress.total) categories")
                .font(.caption).foregroundStyle(.secondary)
            Button("Cancel", role: .cancel) { state.cancelScan() }.controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
    }
}

enum FileActions {
    static func open(_ url: URL) { _ = NSWorkspace.shared.open(url) }
    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    static func copy(_ string: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(string, forType: .string)
    }
}

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @Binding var showSettings: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Settings").font(.headline)
                Spacer()
                Button("Done") { showSettings = false }.keyboardShortcut(.cancelAction)
            }
            Toggle(isOn: $state.useTrash) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Move to Trash").font(.system(size: 13, weight: .medium))
                    Text("Recommended — items can be recovered. Turn off to delete permanently.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Stepper(value: $state.freeSpaceGoalGiB, in: 10...200, step: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Free-space goal: \(state.freeSpaceGoalGiB) GiB")
                        .font(.system(size: 13, weight: .medium))
                    Text("Current gap: \(Format.bytes(state.freeSpaceGap))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Text("FastCleanup \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development build")").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Quit", role: .destructive) { NSApplication.shared.terminate(nil) }.controlSize(.small)
            }
        }
        .padding(16).frame(maxHeight: .infinity, alignment: .top)
    }
}
