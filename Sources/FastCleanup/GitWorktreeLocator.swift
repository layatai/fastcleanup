import Foundation

/// Finds linked Git worktrees whose work is finished, and removes them one at a time.
/// Every check must pass, both when listing and again right before removal; an error or
/// an unclear answer counts as a failed check.
struct GitWorktreeLocator: Sendable {
    var home = FileManager.default.homeDirectoryForCurrentUser
    var idleHours = 24
    var openPaths: @Sendable () -> OpenPathSnapshot? = { .current() }
    var now: @Sendable () -> Date = { Date() }

    struct Kept: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    private struct Entry {
        let url: URL
        var isLocked = false
        var isPrunable = false
    }

    private struct Verified {
        let repository: URL
        let base: String
        let lastUsed: Date
    }

    /// Folders that other categories already list and count.
    private static let countedElsewhere: Set<String> = [
        "node_modules", ".venv", "venv", ".terraform", "target", ".next", "dist", ".turbo", ".parcel-cache",
        ".svelte-kit", "coverage", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox",
    ]

    func collect(roots: [URL]) -> [ScanItem] {
        guard let open = openPaths() else { return [] }
        let scanner = DiskScanner()
        return roots.flatMap(repositories).flatMap { repository -> [ScanItem] in
            guard let entries = try? worktrees(of: repository) else { return [] }
            return entries.dropFirst().compactMap { entry in
                guard !Task.isCancelled, let verified = try? verify(entry.url, open: open) else { return nil }
                // Other categories don't list dependencies or builds inside hidden home folders.
                let isHidden = entry.url.standardizedFileURL.path.hasPrefix(home.standardizedFileURL.path + "/.")
                let size = scanner.measure(entry.url, skipping: isHidden ? [".venv", "venv"] : Self.countedElsewhere).size
                return ScanItem(
                    url: entry.url, size: size, modified: verified.lastUsed, lastUsed: verified.lastUsed,
                    advice: ItemAdvice(
                        rating: nil, inUse: false, lastUsed: verified.lastUsed, project: verified.repository,
                        reason: "Its commits are in \(verified.base), and it has no uncommitted or untracked files."
                    )
                )
            }
        }
        .sorted { $0.size > $1.size }
    }

    /// Moves the folder to the Trash, then clears only its own Git record. Always the Trash:
    /// files Git ignores, such as .env, go with it. The branch stays.
    func remove(_ url: URL) throws {
        guard let open = openPaths() else { throw Kept(reason: "Couldn't check which programs are using it.") }
        let verified = try verify(url, open: open)
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        // Not `git worktree prune`: that would also drop worktrees on drives that aren't connected.
        guard let output = GitMaintenance.query(["worktree", "remove", "--", url.path], in: verified.repository),
              output.ok else {
            throw Kept(reason: "Moved to the Trash, but Git still lists it. Run git worktree prune in \(verified.repository.path).")
        }
    }

    // MARK: Checks

    private func verify(_ url: URL, open: OpenPathSnapshot) throws -> Verified {
        let fm = FileManager.default
        let entries = try worktrees(of: url)
        guard let main = entries.first, let entry = entries.dropFirst().first(where: { same($0.url, url) }) else {
            throw Kept(reason: "It isn't a linked worktree.")
        }
        if entry.isLocked { throw Kept(reason: "The worktree is locked.") }
        if entry.isPrunable { throw Kept(reason: "Git's record of it is out of date.") }
        guard url.standardizedFileURL.path.hasPrefix(home.standardizedFileURL.path + "/"),
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false else {
            throw Kept(reason: "It's outside your home folder or a symbolic link.")
        }
        if entries.contains(where: { $0.url.standardizedFileURL.path.hasPrefix(url.standardizedFileURL.path + "/") }) {
            throw Kept(reason: "Another worktree is inside it.")
        }
        guard let git = GitMaintenance.gitDirectory(of: url), fm.fileExists(atPath: git.path) else {
            throw Kept(reason: "Its Git data is missing.")
        }
        let operations = ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG",
                          "rebase-merge", "rebase-apply", "sequencer"]
        if operations.contains(where: { fm.fileExists(atPath: git.appending(path: $0).path) }) {
            throw Kept(reason: "A merge, rebase or similar is in progress.")
        }
        if fm.fileExists(atPath: url.appending(path: ".gitmodules").path)
            || fm.fileExists(atPath: git.appending(path: "modules").path) {
            throw Kept(reason: "It has submodules.")
        }
        // Files marked assume-unchanged (lowercase) or skip-worktree (S) can hide edits from status.
        let tracked = try ask(["ls-files", "-v", "-z"], in: url, or: "Couldn't list its files.")
        if tracked.split(separator: "\0").contains(where: { $0.first == "S" || $0.first?.isLowercase == true }) {
            throw Kept(reason: "Some files are hidden from Git's change check.")
        }
        let changes = try ask(["status", "--porcelain", "-z", "--untracked-files=all"], in: url,
                              or: "Couldn't check for changes.")
        guard changes.isEmpty else { throw Kept(reason: "It has uncommitted or untracked files.") }
        let base = try defaultBranch(in: url)
        _ = try ask(["merge-base", "--is-ancestor", "HEAD", base.ref], in: url,
                    or: "Its commits aren't in \(base.name) yet.")
        if open.contains(url) { throw Kept(reason: "A running program is using it.") }

        let records = ["HEAD", "index", "logs/HEAD"].compactMap {
            (try? fm.attributesOfItem(atPath: git.appending(path: $0).path))?[.modificationDate] as? Date
        }
        guard let lastUsed = ([DiskScanner().measure(url).newest] + records).compactMap({ $0 }).max(),
              now().timeIntervalSince(lastUsed) >= Double(idleHours) * 3_600 else {
            throw Kept(reason: "It was used in the last \(idleHours) hours.")
        }
        return Verified(repository: main.url, base: base.name, lastUsed: lastUsed)
    }

    private func defaultBranch(in url: URL) throws -> (ref: String, name: String) {
        if let output = GitMaintenance.query(["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"], in: url), output.ok {
            let ref = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return (ref, String(ref.dropFirst("refs/remotes/".count)))
        }
        for name in ["main", "master"] {
            let ref = "refs/heads/\(name)"
            if GitMaintenance.query(["show-ref", "--verify", "--quiet", ref], in: url)?.ok == true { return (ref, name) }
        }
        throw Kept(reason: "The repository's default branch is unknown.")
    }

    private func ask(_ arguments: [String], in url: URL, or reason: String) throws -> String {
        guard let output = GitMaintenance.query(arguments, in: url), output.ok else { throw Kept(reason: reason) }
        return output.stdout
    }

    private func same(_ a: URL, _ b: URL) -> Bool { a.standardizedFileURL.path == b.standardizedFileURL.path }

    // MARK: Discovery

    /// The main checkout first, then linked worktrees, in Git's order.
    private func worktrees(of repository: URL) throws -> [Entry] {
        let text = try ask(["worktree", "list", "--porcelain", "-z"], in: repository, or: "Couldn't list worktrees.")
        var entries: [Entry] = []
        for line in text.split(separator: "\0") {
            if line.hasPrefix("worktree ") {
                entries.append(Entry(url: URL(fileURLWithPath: String(line.dropFirst("worktree ".count)), isDirectory: true)))
            } else if !entries.isEmpty {
                if line.hasPrefix("locked") { entries[entries.count - 1].isLocked = true }
                if line.hasPrefix("prunable") { entries[entries.count - 1].isPrunable = true }
            }
        }
        return entries
    }

    /// Repositories up to four levels down that have linked worktrees at all.
    private func repositories(under root: URL) -> [URL] {
        let fm = FileManager.default
        guard let walk = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = []
        for case let url as URL in walk {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: url.appending(path: ".git").path, isDirectory: &isDirectory) {
                walk.skipDescendants()
                if isDirectory.boolValue, fm.fileExists(atPath: url.appending(path: ".git/worktrees").path) {
                    found.append(url)
                }
            } else if walk.level >= 4 || Self.countedElsewhere.contains(url.lastPathComponent) {
                walk.skipDescendants()
            }
        }
        return found
    }
}
