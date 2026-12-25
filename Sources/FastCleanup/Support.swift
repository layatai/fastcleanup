import SwiftUI

enum Format {
    static func bytes(_ b: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false    // "0 bytes", not "Zero KB"
        return f.string(fromByteCount: b)
    }
    static func relativeDate(_ d: Date?) -> String {
        guard let d else { return "never" }
        if abs(d.timeIntervalSinceNow) < 60 { return "just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: d, relativeTo: Date())
    }
    /// Full path with the home directory abbreviated to `~` (e.g. `~/projects/app`).
    static func displayPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let p = url.path
        guard p.hasPrefix(home) else { return p }
        let rest = p.dropFirst(home.count)
        return rest.isEmpty ? "~" : "~" + rest
    }
    /// The containing directory, home-abbreviated — what disambiguates same-named
    /// items like many `node_modules` folders.
    static func locationPath(_ url: URL) -> String {
        displayPath(url.deletingLastPathComponent())
    }
}

extension Color {
    init(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        self.init(.sRGB,
                  red: Double((v >> 16) & 0xFF) / 255.0,
                  green: Double((v >> 8) & 0xFF) / 255.0,
                  blue: Double(v & 0xFF) / 255.0,
                  opacity: 1.0)
    }
}

extension CategoryDefinition {
    var tint: Color { Color(hex: tintHex) }
    /// Label + icon describing what a category's Clean/Run action does.
    var actionLabel: (text: String, icon: String) {
        switch action {
        case .trash:              return ("Move All to Trash", "trash")
        case .gitCompact:         return ("Compact with git gc", "arrow.triangle.2.circlepath")
        case .removeWorktree:     return ("Move Worktrees to Trash", "trash")
        case .command(let c):     return ("Run \(c.display)", "terminal")
        case .dedupeNodeModules:  return ("Deduplicate (APFS clones)", "square.on.square.dashed")
        }
    }
}

extension CategoryResult {
    var hasRatings: Bool { items.contains { $0.advice != nil } }

    func separateCleanupButtonTitle(useTrash: Bool) -> String {
        switch definition.action {
        case .trash: return useTrash ? "Clean Category" : "Delete Category"
        case .removeWorktree: return "Clean Category"
        case .gitCompact, .command, .dedupeNodeModules: return "Run Category"
        }
    }

    func separateCleanupConfirmationMessage(useTrash: Bool) -> String {
        switch definition.action {
        case .trash:
            let itemText = "\(count) item\(count == 1 ? "" : "s")"
            if useTrash {
                return "\(itemText) from \(definition.title) will move to the Trash and can be recovered."
            }
            return "\(itemText) from \(definition.title) will be permanently deleted. This cannot be undone."
        case .removeWorktree:
            return "\(countText) will be checked again, then moved to the Trash. Branches are kept. "
                + "Restoring from the Trash brings back the files, not a working worktree."
        case .gitCompact:
            return "Run git gc for \(count) repositories in \(definition.title). Every commit is preserved."
        case .command(let command):
            return "Run \(command.display) for \(definition.title)."
        case .dedupeNodeModules:
            return "Deduplicate node_modules in \(definition.title) with APFS clones. Projects remain usable."
        }
    }

    func separateCleanupActionTitle(useTrash: Bool) -> String {
        if definition.action == .trash {
            return useTrash ? "Move Category to Trash" : "Delete Category Permanently"
        }
        return definition.actionLabel.text
    }
}

/// What you pay to get a cleaned category back.
enum CleanCost: CaseIterable {
    case nothing, rebuild, download, check

    var title: String {
        switch self {
        case .nothing: "Nothing to redo"
        case .rebuild: "Rebuilds next time you build"
        case .download: "Downloads again when needed"
        case .check: "Check first"
        }
    }
}

extension CategoryDefinition {
    var cleanCost: CleanCost {
        if safety == .caution { return .check }
        switch id {
        case "xcode-derived", "build-artifacts", "codex-artifacts": return .rebuild
        case "node-modules", "pkg-stores", "validated-caches", "brew-cleanup", "pnpm-store-prune": return .download
        case "trash", "old-screenshots": return .check      // your own files, not caches
        default: return .nothing
        }
    }
}

extension CategoryDefinition {
    func whenCleaned(useTrash: Bool) -> String {
        if action == .removeWorktree {
            return "Checked again, then moved to the Trash. The branch stays, and Git forgets the worktree."
        }
        guard action == .trash else { return actionLabel.text + "." }
        let how = useTrash ? "Moves to the Trash; space returns when you empty it." : "Deleted permanently."
        switch cleanCost {
        case .rebuild: return how + " Your next build recreates it."
        case .download: return how + " Tools download it again when needed."
        case .nothing: return how
        case .check: return how + " Check the contents first."
        }
    }
}

extension CategoryResult {
    var countText: String { "\(count.formatted()) item\(count == 1 ? "" : "s")" }
    /// "0 B" would imply nothing to reclaim; some tools just can't be measured up front.
    var sizeText: String { totalSize == 0 && definition.isCommandBased ? "—" : Format.bytes(totalSize) }
    var inUseCount: Int { items.filter { $0.advice?.inUse == true }.count }
    var cleanFirstSize: Int64 {
        items.reduce(0) { $0 + ($1.ratingOrder == 0 ? $1.size : 0) }
    }
    /// One line under the title: how much there is and when it was last used.
    var detailText: String {
        if let command = definition.action.commandDisplay { return "Runs \(command)" }
        if definition.isCommandBased { return definition.subtitle }
        guard let used = items.compactMap({ $0.advice?.lastUsed }).max() else { return countText }
        return "\(countText) · used \(Format.relativeDate(used))"
    }
}

extension ItemAdvice {
    var label: (text: String, icon: String, color: Color) {
        if inUse { return ("In use", "bolt.fill", .orange) }
        switch rating {
        case .first: return ("Clean first", "checkmark.circle.fill", .green)
        case .review: return ("Review", "eye.fill", .blue)
        case .keep: return ("Keep for now", "clock.fill", .secondary)
        case nil: return ("Merged", "arrow.triangle.merge", .purple)
        }
    }
}

struct RatingBadge: View {
    let advice: ItemAdvice?
    var body: some View {
        if let advice {
            let label = advice.label
            Label { Text(label.text) } icon: { Image(systemName: label.icon).foregroundStyle(label.color) }
                .lineLimit(1)
                .help(advice.reason)
        } else {
            Text("—").foregroundStyle(.tertiary).accessibilityLabel("Not rated")
        }
    }
}

struct SelectionToggle: View {
    @EnvironmentObject private var state: AppState
    let result: CategoryResult
    var body: some View {
        Toggle("Select \(result.definition.title)", isOn: Binding(
            get: { state.selected.contains(result.id) },
            set: { _ in state.toggle(result.id) }))
            .toggleStyle(.checkbox).labelsHidden()
            .disabled(state.isScanning)
    }
}
