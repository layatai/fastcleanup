import Foundation
import UniformTypeIdentifiers

struct DiskScanner: Sendable {
    private let codexArtifactLocator: CodexArtifactLocator
    private let systemTemporaryArtifactLocator: SystemTemporaryArtifactLocator

    init(
        codexArtifactLocator: CodexArtifactLocator = CodexArtifactLocator(),
        systemTemporaryArtifactLocator: SystemTemporaryArtifactLocator = SystemTemporaryArtifactLocator()
    ) {
        self.codexArtifactLocator = codexArtifactLocator
        self.systemTemporaryArtifactLocator = systemTemporaryArtifactLocator
    }

    private static let sizeKeys: Set<URLResourceKey> =
        [.isRegularFileKey, .isDirectoryKey, .totalFileAllocatedSizeKey,
         .fileAllocatedSizeKey, .fileSizeKey, .contentModificationDateKey]

    func collect(_ def: CategoryDefinition) -> [ScanItem] {
        switch def.strategy {
        case .children:                 return def.roots.flatMap { childrenItems(of: $0) }
        case .childrenExcluding(let n): return def.roots.flatMap { childrenItems(of: $0, excluding: Set(n)) }
        case .childrenExcludingPrefixes(let p):
            return def.roots.flatMap { childrenItems(of: $0, excludingPrefixes: p) }
        case .namedDirectories(let n):  return namedDirectories(Set(n), under: def.roots)
        case .projectDirectories(let n): return namedDirectories(Set(n), under: def.roots, skipHiddenAtRoot: true)
        case .cacheDirectories(let n):  return namedDirectories(Set(n), under: def.roots, skip: [], maxDepth: 6)
        case .namedFiles(let s):        return namedFiles(suffixes: s, under: def.roots)
        case .largeFiles(let m):        return largeFiles(minBytes: m, under: def.roots)
        case .oldFiles(let d):          return oldFiles(olderThanDays: d, under: def.roots)
        case .oldScreenshots(let d):    return oldScreenshots(olderThanDays: d, in: def.roots)
        case .codexArtifacts(let workspacesRoot, let temporaryRoot, let days):
            return codexArtifactLocator.collect(
                workspacesRoot: workspacesRoot,
                temporaryRoot: temporaryRoot,
                olderThanDays: days
            ).compactMap(pathItem).sorted { $0.size > $1.size }
        case .systemTemporaryArtifacts(let root, let ownerID, let hours):
            return systemTemporaryArtifactLocator.collect(
                root: root,
                ownedBy: ownerID,
                olderThanHours: hours
            ).compactMap(pathItem).sorted { $0.size > $1.size }
        case .paths:                    return def.roots.compactMap { pathItem($0) }.sorted { $0.size > $1.size }
        case .gitRepositories(let m):   return gitRepositories(minBytes: m, under: def.roots)
        case .gitWorktrees(let home):   return GitWorktreeLocator(home: home).collect(roots: def.roots)
        case .command(let s):           return commandItem(sizingRoots: s, def: def)
        }
    }

    /// A command-based category yields one representative item. Its size is the sum of
    /// the existing backing dirs (may be 0 when there's no cheap estimate). The item is
    /// always returned so the actionable category surfaces even at 0 bytes.
    func commandItem(sizingRoots: [URL], def: CategoryDefinition) -> [ScanItem] {
        let fm = FileManager.default
        var total: Int64 = 0
        var anchor: URL?
        var newest: Date?
        for root in sizingRoots where fm.fileExists(atPath: root.path) {
            let measured = measure(root)
            total += measured.size
            newest = [newest, measured.newest].compactMap { $0 }.max()
            if anchor == nil { anchor = root }
        }
        let url = anchor ?? def.roots.first ?? fm.homeDirectoryForCurrentUser
        return [ScanItem(url: url, size: total, modified: nil, lastUsed: newest)]
    }

    func pathItem(_ url: URL) -> ScanItem? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let (s, newest) = measure(url)
        guard s > 0 else { return nil }
        let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return ScanItem(url: url, size: s, modified: mod, lastUsed: newest)
    }

    func gitRepositories(minBytes: Int64, under roots: [URL],
                         skip: Set<String> = ["Library", "Applications", ".Trash", "node_modules"]) -> [ScanItem] {
        let fm = FileManager.default
        var items: [ScanItem] = []
        for root in roots {
            guard let en = fm.enumerator(at: root,
                includingPropertiesForKeys: [.isDirectoryKey], options: []) else { continue }
            for case let url as URL in en {
                if Task.isCancelled { break }
                let name = url.lastPathComponent
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                guard isDir else { continue }
                if name == ".git" {
                    let s = size(of: url)
                    if s >= minBytes {
                        // Item URL is the repo root (parent of .git); size is the .git footprint.
                        items.append(ScanItem(url: url.deletingLastPathComponent(), size: s, modified: nil))
                    }
                    en.skipDescendants()
                } else if skip.contains(name) {
                    en.skipDescendants()
                }
            }
        }
        return items.sorted { $0.size > $1.size }
    }

    func fileSize(_ url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: Self.sizeKeys)
        return Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? v?.fileSize ?? 0)
    }

    func size(of url: URL) -> Int64 { measure(url).size }

    /// Allocated size plus the newest change to anything inside. Folder dates count too:
    /// package managers unpack files with old dates, so only the folders show the install.
    /// `skipping` leaves out folders with these names.
    func measure(_ url: URL, skipping names: Set<String> = []) -> (size: Int64, newest: Date?) {
        let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey])
        if rv?.isRegularFile == true { return (fileSize(url), rv?.contentModificationDate) }
        guard rv?.isDirectory == true else { return (0, nil) }
        var newest = rv?.contentModificationDate
        guard let en = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: Array(Self.sizeKeys), options: []) else { return (0, newest) }
        var total: Int64 = 0
        for case let child as URL in en {
            if Task.isCancelled { break }
            let v = try? child.resourceValues(forKeys: Self.sizeKeys)
            if !names.isEmpty, v?.isDirectory == true, names.contains(child.lastPathComponent) {
                en.skipDescendants()
                continue
            }
            // Finder writes .DS_Store when a folder is only looked at.
            if let date = v?.contentModificationDate, date > newest ?? .distantPast,
               child.lastPathComponent != ".DS_Store" { newest = date }
            if v?.isRegularFile == true {
                total += Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? v?.fileSize ?? 0)
            }
        }
        return (total, newest)
    }

    func childrenItems(
        of root: URL,
        excluding names: Set<String> = [],
        excludingPrefixes prefixes: [String] = []
    ) -> [ScanItem] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey],
            options: []) else { return [] }
        var items: [ScanItem] = []
        for child in entries {
            if Task.isCancelled { break }
            guard !names.contains(child.lastPathComponent) else { continue }
            guard !prefixes.contains(where: child.lastPathComponent.hasPrefix) else { continue }
            let (s, newest) = measure(child)
            guard s > 0 else { continue }
            let mod = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            items.append(ScanItem(url: child, size: s, modified: mod, lastUsed: newest))
        }
        return items
    }

    func namedDirectories(_ names: Set<String>, under roots: [URL],
        skip: Set<String> = ["Library", "Applications", ".Trash", "Music",
                             "Movies", "Pictures", ".cache", ".npm", ".pnpm-store", ".git"],
        maxDepth: Int? = nil, skipHiddenAtRoot: Bool = false) -> [ScanItem] {
        let fm = FileManager.default
        var items: [ScanItem] = []
        for root in roots {
            let rootDepth = root.pathComponents.count
            guard let en = fm.enumerator(at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: []) else { continue }
            for case let url as URL in en {
                if Task.isCancelled { break }
                let name = url.lastPathComponent
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                guard isDir else { continue }
                if skipHiddenAtRoot, en.level == 1, name.hasPrefix(".") {
                    en.skipDescendants()
                } else if names.contains(name) {
                    let (s, newest) = measure(url)
                    if s > 0 {
                        let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                        items.append(ScanItem(url: url, size: s, modified: mod, lastUsed: newest))
                    }
                    en.skipDescendants()
                } else if skip.contains(name) {
                    en.skipDescendants()
                } else if let maxDepth, url.pathComponents.count - rootDepth >= maxDepth {
                    en.skipDescendants()
                }
            }
        }
        return items.sorted { $0.size > $1.size }
    }

    /// Regular files whose name ends with any of `suffixes` (e.g. stale `*.vscdb.backup`
    /// snapshots editors leave in globalStorage). Matches by name, not size/date.
    func namedFiles(suffixes: [String], under roots: [URL]) -> [ScanItem] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey,
                                         .fileSizeKey, .contentModificationDateKey]
        var items: [ScanItem] = []
        for root in roots {
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                         options: []) else { continue }
            for case let url as URL in en {
                if Task.isCancelled { break }
                guard suffixes.contains(where: { url.lastPathComponent.hasSuffix($0) }) else { continue }
                let v = try? url.resourceValues(forKeys: keys)
                guard v?.isRegularFile == true else { continue }
                let s = Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
                guard s > 0 else { continue }
                items.append(ScanItem(url: url, size: s, modified: v?.contentModificationDate))
            }
        }
        return items.sorted { $0.size > $1.size }
    }

    func largeFiles(minBytes: Int64, under roots: [URL]) -> [ScanItem] {
        scanFiles(under: roots) { size, _ in size >= minBytes }
    }

    func oldFiles(olderThanDays days: Int, under roots: [URL]) -> [ScanItem] {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        return scanFiles(under: roots) { size, mod in size > 0 && (mod ?? .distantFuture) < cutoff }
    }

    /// Matches only direct child files. This keeps a Desktop screenshot cleanup from
    /// reaching into project folders or nested user content. Only images still named the way
    /// macOS names screenshots count: a renamed one was probably kept on purpose.
    func oldScreenshots(olderThanDays days: Int, in roots: [URL]) -> [ScanItem] {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey,
                                         .fileSizeKey, .contentModificationDateKey]
        var items: [ScanItem] = []
        for root in roots {
            guard let children = try? fm.contentsOfDirectory(
                at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children {
                if Task.isCancelled { break }
                guard child.lastPathComponent.range(of: #"^(Screenshot|Screen Shot) \d{4}-\d{2}-\d{2} "#,
                                                    options: .regularExpression) != nil,
                      UTType(filenameExtension: child.pathExtension)?.conforms(to: .image) == true
                else { continue }
                let values = try? child.resourceValues(forKeys: keys)
                guard values?.isRegularFile == true,
                      let modified = values?.contentModificationDate,
                      modified < cutoff else { continue }
                let size = Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
                guard size > 0 else { continue }
                items.append(ScanItem(url: child, size: size, modified: modified))
            }
        }
        return items.sorted { $0.size > $1.size }
    }

    private func scanFiles(under roots: [URL],
                           _ match: (Int64, Date?) -> Bool) -> [ScanItem] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey,
                                         .fileSizeKey, .contentModificationDateKey]
        var items: [ScanItem] = []
        for root in roots {
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                         options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in en {
                if Task.isCancelled { break }
                let v = try? url.resourceValues(forKeys: keys)
                guard v?.isRegularFile == true else { continue }
                let s = Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
                if match(s, v?.contentModificationDate) {
                    items.append(ScanItem(url: url, size: s, modified: v?.contentModificationDate))
                }
            }
        }
        return items.sorted { $0.size > $1.size }
    }
}
