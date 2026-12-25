import Combine
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    struct ScanProgress {
        var total = 0
        var completed = 0
        var current: String?
        var fraction: Double { total > 0 ? Double(completed) / Double(total) : 0 }
    }

    @Published var results: [CategoryResult] = []
    @Published var isScanning = false
    @Published var isCleaning = false
    @Published private(set) var isArchiving = false
    @Published var progress = ScanProgress()
    @Published var disk = DiskSpace.current()
    @Published var selected: Set<String> = []
    @Published var lastScan: Date?
    @Published var useTrash = true
    /// What the last cleanup did, shown until dismissed.
    @Published var lastClean: CleanReport?
    @Published var freeSpaceGoalGiB: Int = UserDefaults.standard.object(forKey: "freeSpaceGoalGiB") as? Int ?? 50 {
        didSet { UserDefaults.standard.set(freeSpaceGoalGiB, forKey: "freeSpaceGoalGiB") }
    }
    /// True when `fclones` is absent on an APFS volume but Homebrew can install it.
    @Published var canSuggestFclones = false
    @Published var isInstallingTool = false
    /// Transient confirmation/error text; auto-clears a few seconds after it's set.
    @Published var statusMessage: String? {
        didSet {
            statusClearTask?.cancel()
            guard statusMessage != nil else { return }
            statusClearTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                withAnimation { self?.statusMessage = nil }
            }
        }
    }

    let archiveState = ProjectArchiveState()
    private let scanner = DiskScanner()
    private var scanTask: Task<Void, Never>?
    private var statusClearTask: Task<Void, Never>?
    private var archiveCancellable: AnyCancellable?

    init() {
        archiveCancellable = archiveState.$isArchiving.sink { [weak self] value in
            self?.isArchiving = value
        }
    }

    /// Categories with measured bytes — drives the reclaimable total.
    var nonEmptyResults: [CategoryResult] { results.filter { $0.totalSize > 0 } }
    /// Rows to list. Command/dedupe categories stay listed at 0 bytes: they have no
    /// cheap size estimate, so hiding them would hide the only way to run them.
    var visibleResults: [CategoryResult] {
        results.filter { $0.totalSize > 0 || $0.definition.isCommandBased }
    }
    var reclaimable: Int64 { nonEmptyResults.reduce(0) { $0 + $1.totalSize } }
    var selectedSize: Int64 { results.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.totalSize } }
    var selectedCount: Int { results.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.count } }
    var freeSpaceGoal: Int64 { Int64(freeSpaceGoalGiB) * 1024 * 1024 * 1024 }
    var freeSpaceGap: Int64 { max(0, freeSpaceGoal - disk.free) }
    var canCleanSelection: Bool { !selected.isEmpty && !isCleaning && !isScanning && !isArchiving }

    func cleanSummary(for sel: [CategoryResult]) -> String {
        let hasWorktrees = sel.contains { $0.definition.action == .removeWorktree }
        let hasGit = sel.contains { $0.definition.action == .gitCompact }
        let hasTrash = sel.contains { $0.definition.action == .trash }
        let hasCommand = sel.contains { if case .command = $0.definition.action { return true }; return false }
        let hasDedupe = sel.contains { $0.definition.action == .dedupeNodeModules }
        var parts: [String] = []
        if hasTrash {
            parts.append(useTrash ? "Files move to the Trash and can be recovered."
                                  : "Files are permanently deleted. This cannot be undone.")
        }
        if hasWorktrees { parts.append("Worktrees are checked again and moved to the Trash; their branches are kept.") }
        if hasGit { parts.append("Git repositories are compacted with git gc — every commit is preserved.") }
        if hasCommand { parts.append("Selected tools will be run (e.g. brew/docker/pnpm cleanup).") }
        if hasDedupe { parts.append("node_modules are deduplicated with APFS clones — non-destructive, projects keep working.") }
        return parts.joined(separator: " ")
    }

    var isBusy: Bool { isScanning || isCleaning || isArchiving }

    func toggle(_ id: String) {
        guard !isScanning else { return }   // the finished scan sets the selection
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }
    func refreshDisk() { disk = DiskSpace.current() }

    func scan() {
        guard !isScanning, !isCleaning, !isArchiving else { return }
        isScanning = true
        statusMessage = nil
        lastClean = nil
        progress = ScanProgress(total: 0, completed: 0, current: nil)
        results = []
        disk = DiskSpace.current()
        let scanner = self.scanner

        scanTask = Task { [weak self] in
            // Build the catalog off the main thread — tool detection may spawn a login shell.
            // Clear the resolver cache first: a tool installed/started after the app's first
            // scan (e.g. Docker Desktop) must not stay hidden behind a stale "not found".
            let (defs, advisor) = await Task.detached(priority: .userInitiated) {
                CommandRunner.clearCache()
                return (CategoryCatalog.all(), CleanupAdvisor())
            }.value
            guard let self, !Task.isCancelled else { return }
            self.progress = ScanProgress(total: defs.count, completed: 0, current: nil)
            var collected: [CategoryResult] = []
            await withTaskGroup(of: CategoryResult.self) { group in
                for def in defs {
                    group.addTask {
                        advisor.advise(CategoryResult(definition: def, items: scanner.collect(def)))
                    }
                }
                for await r in group {
                    if Task.isCancelled { break }   // a stopped scan must not write over the next one
                    collected.append(r)
                    self.progress.completed += 1
                    self.progress.current = r.definition.title
                    self.results = collected
                        .filter { $0.totalSize > 0 || $0.definition.isCommandBased }
                        .sorted { $0.totalSize > $1.totalSize }
                }
            }
            guard !Task.isCancelled else { return }
            self.selected = Set(collected.filter { $0.definition.defaultSelected && $0.totalSize > 0 }.map(\.id))
            self.isScanning = false
            self.lastScan = Date()
            self.progress.current = nil
            self.refreshDisk()
            self.refreshToolSuggestions()
        }
    }

    /// Recompute whether to suggest installing `fclones` (for node_modules dedupe).
    /// Runs off-main since the tool probe can spawn a login shell.
    func refreshToolSuggestions() {
        Task { [weak self] in
            let can = await Task.detached(priority: .utility) { () -> Bool in
                !CommandRunner.hasBinary("fclones")
                    && CommandRunner.isAPFS(FileManager.default.homeDirectoryForCurrentUser)
                    && CommandRunner.hasBinary("brew")
            }.value
            self?.canSuggestFclones = can
        }
    }

    /// One-click install of `fclones` via Homebrew, then rescan to reveal the dedupe action.
    func installFclones() {
        guard !isInstallingTool else { return }
        isInstallingTool = true
        statusMessage = "Installing fclones…"
        Task { [weak self] in
            let res = await Task.detached(priority: .userInitiated) {
                CommandRunner.run(ShellCommand(executable: "brew", arguments: ["install", "fclones"]))
            }.value
            guard let self else { return }
            CommandRunner.clearCache()   // forget the cached "not installed" result
            self.isInstallingTool = false
            self.statusMessage = res.ok ? "Installed fclones" : "fclones install failed — see Homebrew output"
            self.canSuggestFclones = false
            if res.ok { self.scan() }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        isScanning = false
        progress.current = nil
    }

    /// Clean the categories confirmed in `CleanReviewView`.
    func clean(_ ids: Set<String>) {
        guard !isScanning else { return }
        runClean(visibleResults.filter { ids.contains($0.id) })   // exactly what the review lists
    }

    func cleanCategory(_ id: String) { clean([id]) }

    private func runClean(_ targets: [CategoryResult]) {
        guard !isCleaning, !isArchiving, !targets.isEmpty else { return }
        let useTrash = self.useTrash
        let scanner = self.scanner
        let targetIDs = Set(targets.map(\.id))
        isCleaning = true
        lastClean = nil
        let freeBefore = DiskSpace.current().free
        statusMessage = targets.count == 1
            ? "Cleaning \(targets[0].definition.title)…"
            : "Cleaning \(targets.count) categories…"

        Task { [weak self] in
            let (outcome, refreshed) = await Task.detached(priority: .userInitiated) {
                let outcome = Self.perform(targets, useTrash: useTrash, scanner: scanner)
                let advisor = CleanupAdvisor()
                let refreshed = targets.map {
                    advisor.advise(CategoryResult(definition: $0.definition, items: scanner.collect($0.definition)))
                }
                return (outcome, refreshed)
            }.value
            guard let self else { return }
            self.results = CategoryRefresh.merge(existing: self.results, refreshed: refreshed)
            self.dropItems(inside: Set(targets.filter { $0.definition.action == .removeWorktree }
                .flatMap(\.items).map(\.url).filter { !FileManager.default.fileExists(atPath: $0.path) }))
            self.selected.subtract(targetIDs)
            self.isCleaning = false
            self.statusMessage = nil
            self.refreshDisk()
            self.lastClean = CleanReport(outcome: outcome, freeBefore: freeBefore, freeAfter: self.disk.free)
        }
    }

    /// Move a single item to the Trash from its context menu.
    func trashItem(_ item: ScanItem, inCategory id: String) { trashItems([item], inCategory: id) }

    /// Move several items (a Table selection) to the Trash, updating state in place.
    func trashItems(_ items: [ScanItem], inCategory id: String) {
        guard !isCleaning, !isArchiving, !items.isEmpty else { return }
        let urls = items.map(\.url)
        // Worktrees must pass their checks however they're removed.
        let isWorktree = results.first { $0.id == id }?.definition.action == .removeWorktree
        Task { [weak self] in
            let (trashed, failure) = await Task.detached(priority: .userInitiated) { () -> (Set<URL>, String?) in
                var ok = Set<URL>()
                var failure: String?
                for url in urls {
                    do {
                        if isWorktree { try GitWorktreeLocator().remove(url) }
                        else { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                        ok.insert(url)
                    } catch {
                        // Locked or no longer safe: it stays in the list.
                        failure = "Kept \(url.lastPathComponent): \(error.localizedDescription)"
                    }
                }
                return (ok, failure)
            }.value
            guard let self else { return }
            if let idx = self.results.firstIndex(where: { $0.id == id }) {
                self.results[idx].items.removeAll { trashed.contains($0.url) }
            }
            self.results.removeAll { $0.totalSize == 0 && !$0.definition.isCommandBased }
            if isWorktree { self.dropItems(inside: trashed) }
            self.statusMessage = failure ?? "Trashed \(trashed.count) item\(trashed.count == 1 ? "" : "s")"
            self.refreshDisk()
        }
    }

    /// Builds and dependencies inside a removed worktree are gone with it.
    private func dropItems(inside folders: Set<URL>) {
        let prefixes = folders.map { $0.standardizedFileURL.path + "/" }
        guard !prefixes.isEmpty else { return }
        for index in results.indices {
            results[index].items.removeAll { item in prefixes.contains { item.path.hasPrefix($0) } }
        }
        results.removeAll { $0.totalSize == 0 && !$0.definition.isCommandBased }
    }

    nonisolated static func perform(_ targets: [CategoryResult],
                                            useTrash: Bool, scanner: DiskScanner) -> CleanOutcome {
        var out = CleanOutcome()
        let fm = FileManager.default
        // Worktrees first: cleaning a build inside one would make it look recently used.
        let ordered = targets.filter { $0.definition.action == .removeWorktree }
            + targets.filter { $0.definition.action != .removeWorktree }
        for cat in ordered {
            switch cat.definition.action {
            case .trash where cat.id == "trash" && useTrash:
                out.skipped.append(SkippedItem(
                    name: cat.definition.title,
                    reason: "Already in the Trash. Empty it in Finder, or turn off Move to Trash in Settings."))
            case .trash:
                for item in cat.items {
                    do {
                        if useTrash { try fm.trashItem(at: item.url, resultingItemURL: nil) }
                        else        { try fm.removeItem(at: item.url) }
                        if useTrash { out.trashed += item.size } else { out.freed += item.size }
                    } catch {
                        // Vanished paths are gone already; anything still on disk is locked/in use.
                        if fm.fileExists(atPath: item.url.path) { 
                            out.skipped.append(SkippedItem(name: Format.displayPath(item.url), reason: error.localizedDescription))
                        }
                    }
                }
            case .removeWorktree:
                for item in cat.items {
                    do {
                        try GitWorktreeLocator().remove(item.url)
                        out.trashed += item.size
                    } catch {
                        out.skipped.append(SkippedItem(name: Format.displayPath(item.url), reason: error.localizedDescription))
                    }
                }
            case .gitCompact:
                for item in cat.items {
                    let gitDir = item.url.appending(path: ".git", directoryHint: .isDirectory)
                    let before = scanner.size(of: gitDir)
                    GitMaintenance.gc(at: item.url)
                    out.freed += max(0, before - scanner.size(of: gitDir))
                }
            case .command(let cmd):
                let roots = sizingRoots(of: cat.definition)
                let before = roots.reduce(Int64(0)) { $0 + scanner.size(of: $1) }
                let result = CommandRunner.run(cmd)
                if result.ok {
                    let after = roots.reduce(Int64(0)) { $0 + scanner.size(of: $1) }
                    out.freed += max(0, before - after)
                } else {
                    out.skipped.append(SkippedItem(name: cmd.display, reason: Self.failure(result)))
                }
            case .dedupeNodeModules:
                // Non-destructive; reclaimed space surfaces via the post-clean rescan.
                let result = CommandRunner.dedupeNodeModules(under: cat.definition.roots, scanner: scanner)
                if !result.ok {
                    out.skipped.append(SkippedItem(name: cat.definition.title, reason: Self.failure(result)))
                }
            }
        }
        return out
    }

    /// The last line a failed tool printed, which is usually the reason.
    nonisolated private static func failure(_ output: CommandRunner.Output) -> String {
        output.stderr.split(separator: "\n").last.map(String.init) ?? "Exited with code \(output.code)"
    }

    /// The backing cache dirs a command category sizes itself from.
    nonisolated private static func sizingRoots(of def: CategoryDefinition) -> [URL] {
        if case .command(let roots) = def.strategy { return roots }
        return []
    }
}
