import Foundation

struct ScanItem: Identifiable, Hashable, Sendable {
    let id = UUID()
    let url: URL
    let size: Int64
    let modified: Date?
    /// Newest change anywhere inside the item, unlike `modified`, which is its own date.
    var lastUsed: Date? = nil
    var advice: ItemAdvice? = nil
    var name: String { url.lastPathComponent }
    var path: String { url.path }
    /// Containing directory, home-abbreviated — disambiguates same-named items.
    var location: String { Format.locationPath(url) }
    /// Non-optional key for Table sorting.
    var sortableModified: Date { modified ?? .distantPast }
    /// Table order: cleanable first, in use after that, unrated last.
    var ratingOrder: Int {
        guard let advice else { return 4 }
        if advice.inUse { return 3 }
        return advice.rating.flatMap(Rating.allCases.firstIndex) ?? 4
    }
}

/// The model's suggestion, in the order worth cleaning.
enum Rating: String, CaseIterable, Sendable {
    case first, review
    case keep = "defer"
}

/// Advice shown next to an item. It never changes what is selected or cleaned.
struct ItemAdvice: Hashable, Sendable {
    /// Nil when in use without a model, and for merged worktrees, which Git's checks vouch for.
    let rating: Rating?
    let inUse: Bool
    /// Newer of the item's own last change and its project's.
    let lastUsed: Date?
    let project: URL?
    let reason: String
}

enum Safety: Sendable { case safe, caution }

enum CollectStrategy: Sendable {
    case children
    /// Immediate children, excluding names owned by a more specific category.
    /// Keeps category totals disjoint so reclaimable space is never double-counted.
    case childrenExcluding([String])
    /// Immediate children excluding any name with one of the supplied prefixes.
    case childrenExcludingPrefixes([String])
    case namedDirectories([String])
    /// The same, but not inside hidden folders at the root: ~/.nvm, ~/.vscode and the like
    /// hold installed tools, which stop working without their node_modules or dist.
    case projectDirectories([String])
    case cacheDirectories([String])
    case namedFiles(suffixes: [String])
    case largeFiles(minBytes: Int64)
    case oldFiles(olderThanDays: Int)
    /// Files directly inside each root whose name contains a configured token and are old enough.
    case oldNamedFiles(containing: [String], olderThanDays: Int)
    /// Conservative Codex cleanup: stale OS temp files plus stale, Git-ignored
    /// build/work directories from Codex-created workspaces.
    case codexArtifacts(workspacesRoot: URL, temporaryRoot: URL, olderThanDays: Int)
    /// Stale top-level entries in a shared temporary directory, limited to the
    /// current owner and filtered for open handles.
    case systemTemporaryArtifacts(root: URL, ownerID: UInt32, olderThanHours: Int)
    case paths
    case gitRepositories(minBytes: Int64)
    /// Linked worktrees of repositories under the roots whose work is merged and idle.
    case gitWorktrees(home: URL)
    /// A command-based cleanup. Yields one representative item whose size is the
    /// sum of the existing `sizingRoots` (the command's backing cache dirs, if any;
    /// may be empty for tools like `docker prune` with no cheap size estimate).
    case command(sizingRoots: [URL])
}

/// An external tool invocation used by command-based cleanups.
struct ShellCommand: Sendable, Hashable {
    let executable: String
    let arguments: [String]
    var display: String { ([executable] + arguments).joined(separator: " ") }
}

enum CleanupAction: Equatable, Sendable {
    case trash              // move items to Trash (or delete permanently)
    case gitCompact         // run `git gc` to repack history (keeps all commits)
    case command(ShellCommand)   // run an external tool (brew/docker/pnpm …) to reclaim space
    case removeWorktree     // re-check, move to Trash, clear the worktree's Git record
    case dedupeNodeModules  // APFS clone-dedupe of node_modules under the category roots

    /// The command line this action runs, for actions that shell out to a tool.
    var commandDisplay: String? {
        if case .command(let c) = self { return c.display }
        return nil
    }
}

struct CategoryDefinition: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let systemImage: String
    let tintHex: String
    let safety: Safety
    let roots: [URL]
    let strategy: CollectStrategy
    var action: CleanupAction = .trash
    // Auto-selected only when both safe AND a plain trash-delete.
    var defaultSelected: Bool { safety == .safe && action == .trash }
    // Command/dedupe categories run a tool; they stay visible even at 0 measured bytes.
    var isCommandBased: Bool {
        switch action {
        case .command, .dedupeNodeModules: return true
        default: return false
        }
    }
}

struct CategoryResult: Identifiable, Sendable {
    let definition: CategoryDefinition
    var items: [ScanItem]
    var id: String { definition.id }
    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    var count: Int { items.count }
    var topItems: [ScanItem] { items.sorted { $0.size > $1.size } }
}

/// Something a cleanup left in place, and why.
struct SkippedItem: Identifiable, Sendable {
    let id = UUID()
    let name: String
    let reason: String
}

struct CleanOutcome: Sendable {
    /// Bytes gone for good. Items moved to the Trash still use the disk, so they count separately.
    var freed: Int64 = 0
    var trashed: Int64 = 0
    var skipped: [SkippedItem] = []
}

struct CleanReport: Sendable {
    let freed: Int64
    let trashed: Int64
    let skipped: [SkippedItem]
    let freeBefore: Int64
    let freeAfter: Int64

    init(outcome: CleanOutcome, freeBefore: Int64, freeAfter: Int64) {
        freed = outcome.freed
        trashed = outcome.trashed
        skipped = outcome.skipped
        self.freeBefore = freeBefore
        self.freeAfter = freeAfter
    }

    private var finishedUnmeasured: Bool { skipped.isEmpty && freeAfter > freeBefore }
    var didWork: Bool { freed > 0 || trashed > 0 || finishedUnmeasured }

    var headline: String {
        switch (freed > 0, trashed > 0) {
        case (true, true): "Freed \(Format.bytes(freed)), moved \(Format.bytes(trashed)) to the Trash"
        case (false, true): "Moved \(Format.bytes(trashed)) to the Trash"
        case (true, false): "Freed \(Format.bytes(freed))"
        // Tools like Docker free space that can't be measured per item.
        case (false, false): finishedUnmeasured ? "Cleanup finished" : "Nothing was freed"
        }
    }
}
