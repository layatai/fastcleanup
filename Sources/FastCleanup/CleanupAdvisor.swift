import CoreML
import Darwin
import Foundation

/// What the model needs to know about a cache besides its age. The bundled model is
/// trained only on the pairs returned by `CleanupAdvisor.cacheType`.
struct CacheType: Hashable, Sendable {
    enum Cost: String, Sendable { case low, medium, high, none, rebuild, redownload }
    let cost: Cost
    /// Days this kind of cache counts as in use; 0 for costs without a window.
    var warmDays = 0
}

/// The bundled Core ML decision tree: days idle + cache type → cleanup priority.
/// It only ranks what the catalog already found; it never selects or cleans anything.
final class CleanupModel: @unchecked Sendable {
    /// Nil when the model is missing or incompatible. Ratings then disappear and
    /// cleanup works as it does without them.
    static let bundled = Bundle.main.url(forResource: "CleanupPriority", withExtension: "mlmodel")
        .flatMap(CleanupModel.init)

    private let model: MLModel
    // MLModel isn't documented as thread-safe, and categories are rated concurrently.
    private let lock = NSLock()

    init?(source: URL) {
        // Compiled at launch (milliseconds) so building the app doesn't need full Xcode.
        guard let compiled = try? MLModel.compileModel(at: source) else { return nil }
        defer { try? FileManager.default.removeItem(at: compiled) }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        guard let model = try? MLModel(contentsOf: compiled, configuration: configuration) else { return nil }
        let description = model.modelDescription
        let metadata = description.metadata[.creatorDefinedKey] as? [String: String]
        guard metadata?["disk-cleaner.schema"] == "2",
              Set(description.inputDescriptionsByName.keys) == ["daysIdle", "regenerationCost", "warmDays"],
              description.predictedFeatureName == "priority" else { return nil }
        self.model = model
    }

    func rating(daysIdle: Int, type: CacheType) -> Rating? {
        guard let input = try? MLDictionaryFeatureProvider(dictionary: [
            "daysIdle": Double(daysIdle),
            "regenerationCost": type.cost.rawValue,
            "warmDays": Double(type.warmDays),
        ]) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return (try? model.prediction(from: input))?
            .featureValue(for: "priority")
            .flatMap { Rating(rawValue: $0.stringValue) }
    }
}

/// Adds a rating, last-use date and in-use flag to scanned items. Create one per scan:
/// it holds a snapshot of open files and remembers each project's last activity.
final class CleanupAdvisor: @unchecked Sendable {
    private let model: CleanupModel?
    private let openPaths: OpenPathSnapshot?
    private let home: URL
    private let now: Date
    private let lock = NSLock()
    private var projectDates: [String: Date?] = [:]
    private var gitFolders: [String: Bool] = [:]

    init(model: CleanupModel? = .bundled,
         openPaths: OpenPathSnapshot? = .current(),
         home: URL = FileManager.default.homeDirectoryForCurrentUser,
         now: Date = Date()) {
        self.model = model
        self.openPaths = openPaths
        self.home = home
        self.now = now
    }

    func advise(_ result: CategoryResult) -> CategoryResult {
        var result = result
        let unproven = unprovenBuildFolders(in: result)
        for index in result.items.indices {
            let item = result.items[index]
            guard let type = Self.cacheType(for: item.url, category: result.id),
                  !unproven.contains(item.path) else { continue }
            result.items[index].advice = advice(for: item, type: type, category: result.id)
        }
        return result
    }

    private func advice(for item: ScanItem, type: CacheType, category: String) -> ItemAdvice? {
        let project = Self.projectCategories.contains(category) ? projectRoot(of: item.url) : nil
        // Junk is rated the same at any age, so its project's dates aren't worth reading.
        let projectDate = type.cost == .none ? nil : project.flatMap(lastActivity)
        let lastUsed = [item.lastUsed ?? item.modified, projectDate].compactMap { $0 }.max()
        let inUse = openPaths.map { open in
            open.contains(item.url) || (project.map(open.contains) ?? false)
        } ?? false
        guard let lastUsed else {
            return inUse ? ItemAdvice(rating: nil, inUse: true, lastUsed: nil, project: project,
                                      reason: Self.inUseReason) : nil
        }
        let days = Int(max(0, now.timeIntervalSince(lastUsed)) / 86_400)
        // Hidden home folders (.nvm, .vscode) hold installed tools, not projects: no advice to clean those.
        let isTool = Self.projectCategories.contains(category)
            && item.url.standardizedFileURL.path.hasPrefix(home.standardizedFileURL.path + "/.")
        let rating = isTool ? nil : model?.rating(daysIdle: days, type: type)
        guard rating != nil || inUse else { return nil }
        return ItemAdvice(
            rating: rating, inUse: inUse, lastUsed: lastUsed, project: project,
            reason: inUse ? Self.inUseReason : Self.reason(days: days, type: type, isProject: project != nil)
        )
    }

    // MARK: Explanations

    private static let inUseReason = "A running program has files open here or is working in this project."

    private static func reason(days: Int, type: CacheType, isProject: Bool) -> String {
        let used = "\(isProject ? "Project or folder" : "Cache") last used "
            + (days == 0 ? "today." : "\(days) day\(days == 1 ? "" : "s") ago.")
        switch type.cost {
        case .none: return used + " Nothing needs it, so its age doesn't matter."
        case .low: return used + " Cheap to download again: clean first after 30 days."
        case .medium: return used + " Costs a rebuild: worth reviewing after 30 days."
        case .high: return used + " Slow to get back: worth reviewing after 90 days."
        case .rebuild, .redownload:
            return used + " Usually unused after \(type.warmDays) days without activity."
        }
    }

    // MARK: Cache types

    /// Categories whose items belong to a project, so working on it keeps them in use.
    private static let projectCategories: Set<String> =
        ["node-modules", "build-artifacts", "python-envs", "terraform-workdirs"]

    /// Cost and in-use window per item. low/medium/high are disk-cleaner's original families;
    /// the rest are from poo's rules (MIT, see THIRD_PARTY_NOTICES.md), named in the comments.
    /// Anything not listed stays unrated.
    static func cacheType(for url: URL, category: String) -> CacheType? {
        switch category {
        case "xcode-derived": return CacheType(cost: .medium)
        case "xcode-support":
            switch url.deletingLastPathComponent().lastPathComponent {
            case "iOS DeviceSupport": return CacheType(cost: .high)
            case "watchOS DeviceSupport", "tvOS DeviceSupport":
                return CacheType(cost: .redownload, warmDays: 60)       // xcode.device-support
            default: return nil                                         // archives, simulator devices
            }
        case "node-modules": return CacheType(cost: .redownload, warmDays: 30)       // node.modules
        case "python-envs": return CacheType(cost: .redownload, warmDays: 30)        // python.venv
        case "terraform-workdirs": return CacheType(cost: .redownload, warmDays: 7)  // terraform.dir
        case "brew-cleanup": return CacheType(cost: .low)
        case "build-artifacts":
            switch url.lastPathComponent {
            case "target": return CacheType(cost: .rebuild, warmDays: 14)            // rust.target
            case "dist", ".next", ".turbo", ".parcel-cache", ".svelte-kit":          // node.*
                return CacheType(cost: .rebuild, warmDays: 7)
            case ".tox": return CacheType(cost: .redownload, warmDays: 7)            // python.tox
            case "coverage", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache":
                return CacheType(cost: .none)               // node.coverage, python.pycache, tool-caches
            default: return nil
            }
        case "pkg-stores":
            return packageStores.first { url.path.hasSuffix("/" + $0.key) }?.value
        default: return nil
        }
    }

    static let packageStores: [String: CacheType] = {
        let month = CacheType(cost: .redownload, warmDays: 30)
        return [
            ".npm/_cacache": CacheType(cost: .low), "Library/Caches/pip": CacheType(cost: .low),
            ".gradle/caches": CacheType(cost: .medium),
            "Library/pnpm/store": month, ".pnpm-store": month,                  // pnpm.store
            "Library/Caches/pnpm": month,                                       // pnpm.metadata-cache
            ".cargo/registry": month, ".m2/repository": month,                  // rust.cargo-registry, maven.repo
            "Library/Caches/Yarn": month, "Library/Caches/CocoaPods": month,    // yarn.cache, cocoapods.cache
            "Library/Caches/org.swift.swiftpm": month,                          // swift.swiftpm-cache
            "Library/Caches/node-gyp": month, "Library/Caches/helm": month,     // node.gyp, helm.cache
            ".cache/puppeteer": month, ".cache/uv": month, ".cache/prisma": month,
            ".cache/opencode": CacheType(cost: .redownload, warmDays: 14),      // opencode.cache
        ]
    }()

    /// `dist` and `coverage` are also ordinary folder names. Like poo, only call them build
    /// output when Git ignores them; otherwise they may be committed work and stay unrated.
    private func unprovenBuildFolders(in result: CategoryResult) -> Set<String> {
        guard result.id == "build-artifacts" else { return [] }
        let generic = result.items.filter { ["dist", "coverage"].contains($0.name) }
        var unproven = Set(generic.map(\.path))
        for (project, items) in Dictionary(grouping: generic, by: { projectRoot(of: $0.url) }) {
            guard let project, GitMaintenance.gitDirectory(of: project) != nil else { continue }
            unproven.subtract(GitMaintenance.ignored(items.map(\.path), in: project))
        }
        return unproven
    }

    // MARK: Project activity

    /// Nearest ancestor holding `.git`, else the containing folder. Never home or above.
    func projectRoot(of url: URL) -> URL? {
        let homePath = home.standardizedFileURL.path
        let parent = url.standardizedFileURL.deletingLastPathComponent()
        guard parent.path.hasPrefix(homePath + "/") else { return nil }
        var candidate = parent
        while candidate.path.hasPrefix(homePath + "/") {
            if hasGit(candidate.path) { return candidate }
            candidate.deleteLastPathComponent()
        }
        return parent
    }

    /// Thousands of items share the same ancestors, so each folder is checked once.
    private func hasGit(_ path: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let known = gitFolders[path] { return known }
        let found = access(path + "/.git", F_OK) == 0
        gitFolders[path] = found
        return found
    }

    /// Newest of Git's own records and the project's top-level files.
    // ponytail: an edit deep in the tree is missed until Git notices it; walk tracked files if that misleads.
    private func lastActivity(of project: URL) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        if let known = projectDates[project.path] { return known }
        let fm = FileManager.default
        var files = ((try? fm.contentsOfDirectory(
            at: project, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent != ".DS_Store" }
        if let git = GitMaintenance.gitDirectory(of: project) {
            files += ["HEAD", "index", "logs/HEAD"].map { git.appending(path: $0) }
        }
        let newest = files.compactMap { file -> Date? in
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            return values?.isRegularFile == true ? values?.contentModificationDate : nil
        }.max()
        projectDates[project.path] = .some(newest)
        return newest
    }
}
