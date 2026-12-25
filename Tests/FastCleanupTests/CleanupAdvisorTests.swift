import Foundation
import XCTest
@testable import FastCleanup

final class CleanupAdvisorTests: XCTestCase {
    private var home: URL!
    private let now = Date()
    private static let modelURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Resources/CleanupPriority.mlmodel")

    override func setUpWithError() throws {
        // Resolved, because lsof and Git report /private/var rather than /var.
        let temporary = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temporary) }
        home = URL(fileURLWithPath: String(cString: temporary), isDirectory: true)
            .appending(path: "CleanupAdvisorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    /// The policy the model was trained on, for every kind of cache the app rates.
    func testBundledModelMatchesPolicyForEveryTypeTheAppUses() throws {
        let model = try XCTUnwrap(CleanupModel(source: Self.modelURL))
        let types = Set(try CategoryCatalog.all(home: populatedHome()).flatMap { definition in
            Self.samples.filter { $0.category == definition.id }
                .compactMap { CleanupAdvisor.cacheType(for: home.appending(path: $0.path), category: $0.category) }
        } + Self.samples.compactMap {
            CleanupAdvisor.cacheType(for: home.appending(path: $0.path), category: $0.category)
        }).union(CleanupAdvisor.packageStores.values)
        XCTAssertGreaterThanOrEqual(types.count, 9)
        // Any other pair is outside the training data, so its rating would be meaningless.
        let trained: [CacheType.Cost: Set<Int>] = [
            .low: [0], .medium: [0], .high: [0], .none: [0], .rebuild: [7, 14, 30], .redownload: [7, 14, 30, 60],
        ]
        XCTAssertTrue(types.allSatisfy { trained[$0.cost]?.contains($0.warmDays) == true })
        for type in types {
            for days in 0...365 {
                let expected: Rating = switch type.cost {
                case .low: days >= 30 ? .first : days >= 7 ? .review : .keep
                case .medium: days >= 30 ? .review : .keep
                case .high: days >= 90 ? .review : .keep
                case .none: .first
                case .rebuild, .redownload: days >= type.warmDays ? .first : days >= 3 ? .review : .keep
                }
                XCTAssertEqual(model.rating(daysIdle: days, type: type), expected, "\(type) at \(days) days")
            }
        }
    }

    func testEveryPackageStoreRootIsRatedOrDeliberatelyNot() throws {
        let roots = try XCTUnwrap(CategoryCatalog.all(home: populatedHome()).first { $0.id == "pkg-stores" }).roots
        let unrated = roots.filter { CleanupAdvisor.cacheType(for: $0, category: "pkg-stores") == nil }
        XCTAssertEqual(Set(unrated.map(\.lastPathComponent)), ["node", "chrome-devtools-mcp"])
    }

    func testPersonalAndUnknownItemsStayUnrated() {
        for (category, path) in [
            ("xcode-support", "Library/Developer/Xcode/Archives/2026-01-01"),
            ("xcode-support", "Library/Developer/CoreSimulator/Devices/ABC"),
            ("old-downloads", "Downloads/a.zip"), ("ai-models", ".ollama/models"),
            ("app-data-caches", "Library/Application Support/X/Cache"), ("trash", ".Trash/x"),
        ] {
            XCTAssertNil(CleanupAdvisor.cacheType(for: home.appending(path: path), category: category), path)
        }
    }

    func testMissingModelOnlyHidesRatings() throws {
        XCTAssertNil(CleanupModel(source: home.appending(path: "missing.mlmodel")))
        let item = try folder("projects/app/node_modules", ageInDays: 100)
        let before = result("node-modules", [item])
        let after = CleanupAdvisor(model: nil, openPaths: nil, home: home, now: now).advise(before)
        XCTAssertNil(after.items[0].advice)
        let withSnapshot = CleanupAdvisor(model: nil, openPaths: OpenPathSnapshot(open: []), home: home, now: now)
        XCTAssertNil(withSnapshot.advise(before).items[0].advice)
        XCTAssertEqual(after.items.map(\.url), before.items.map(\.url))
        XCTAssertEqual(after.definition.defaultSelected, before.definition.defaultSelected)
    }

    func testMeasureUsesNewestContentAndIgnoresFinderMetadata() throws {
        let item = try folder("cache", ageInDays: 40)
        try file("cache/new.bin", ageInDays: 5)
        try file("cache/.DS_Store", ageInDays: 0)
        try age("cache", days: 40)
        let newest = try XCTUnwrap(DiskScanner().measure(item).newest)
        XCTAssertEqual(now.timeIntervalSince(newest) / 86_400, 5, accuracy: 0.1)
    }

    func testRecentProjectWorkKeepsOldDependenciesOutOfCleanFirst() throws {
        let item = try folder("projects/app/node_modules", ageInDays: 100)
        try file("projects/app/package.json", ageInDays: 100)
        try age("projects/app", days: 100)
        XCTAssertEqual(try advice("node-modules", item)?.rating, .first)

        try file("projects/app/.git/index", ageInDays: 1)
        let active = try XCTUnwrap(advice("node-modules", item))
        XCTAssertEqual(active.rating, .keep)
        XCTAssertEqual(active.project?.lastPathComponent, "app")
    }

    func testInstalledToolsAreNeverRated() throws {
        let item = try folder(".nvm/versions/node/v22/lib/node_modules", ageInDays: 400)
        XCTAssertNil(try advice("node-modules", item))
        let used = try XCTUnwrap(advice("node-modules", item, open: [item.path + "/npm/x"]))
        XCTAssertTrue(used.inUse)
        XCTAssertNil(used.rating)
    }

    func testOpenFilesInItemOrProjectMarkItInUse() throws {
        let item = try folder("projects/app/node_modules", ageInDays: 100)
        try file("projects/app/package.json", ageInDays: 100)
        let app = home.appending(path: "projects/app").path
        XCTAssertEqual(try advice("node-modules", item, open: [item.path + "/x.node"])?.inUse, true)
        XCTAssertEqual(try advice("node-modules", item, open: [app])?.inUse, true)
        XCTAssertEqual(try advice("node-modules", item, open: [app + "-other/file"])?.inUse, false)
    }

    func testSnapshotSeesAnotherProcessWorkingInAFolder() throws {
        let directory = try folder("projects/live", ageInDays: 0)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        process.currentDirectoryURL = directory
        try process.run()
        defer { process.terminate() }
        let snapshot = try XCTUnwrap(OpenPathSnapshot.current())
        XCTAssertTrue(snapshot.contains(directory))
        XCTAssertFalse(snapshot.contains(home.appending(path: "projects/idle")))
    }

    func testDistIsRatedOnlyWhenGitIgnoresIt() throws {
        for name in ["ignored", "committed"] {
            let project = home.appending(path: "projects/\(name)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            _ = try CommandRunner.capture(URL(fileURLWithPath: "/usr/bin/git"), ["init", "-q", project.path])
        }
        try Data("dist/\n".utf8).write(to: home.appending(path: "projects/ignored/.gitignore"))
        let ignored = try folder("projects/ignored/dist", ageInDays: 100)
        let committed = try folder("projects/committed/dist", ageInDays: 100)
        let plain = try folder("projects/plain/dist", ageInDays: 100)
        let rated = try advisor().advise(result("build-artifacts", [ignored, committed, plain]))
        XCTAssertEqual(rated.items.map { $0.advice != nil }, [true, false, false])
    }

    // MARK: Helpers

    private static let samples: [(category: String, path: String)] = [
        ("xcode-derived", "Library/Developer/Xcode/DerivedData/App"),
        ("xcode-support", "Library/Developer/Xcode/iOS DeviceSupport/18"),
        ("xcode-support", "Library/Developer/Xcode/watchOS DeviceSupport/11"),
        ("node-modules", "p/node_modules"), ("python-envs", "p/.venv"), ("terraform-workdirs", "p/.terraform"),
        ("brew-cleanup", "Library/Caches/Homebrew"), ("build-artifacts", "p/target"), ("build-artifacts", "p/.next"),
        ("build-artifacts", "p/.tox"), ("build-artifacts", "p/__pycache__"), ("pkg-stores", ".npm/_cacache"),
        ("pkg-stores", ".gradle/caches"), ("pkg-stores", ".cache/uv"), ("pkg-stores", ".cache/opencode"),
    ]

    private func populatedHome() throws -> URL {
        try FileManager.default.createDirectory(at: home.appending(path: ".npm/_cacache"), withIntermediateDirectories: true)
        return home
    }

    private func advisor(open: [String]? = nil) throws -> CleanupAdvisor {
        CleanupAdvisor(model: try XCTUnwrap(CleanupModel(source: Self.modelURL)),
                       openPaths: open.map(OpenPathSnapshot.init(open:)), home: home, now: now)
    }

    private func advice(_ category: String, _ url: URL, open: [String]? = nil) throws -> ItemAdvice? {
        try advisor(open: open).advise(result(category, [url])).items[0].advice
    }

    private func result(_ category: String, _ urls: [URL]) -> CategoryResult {
        CategoryResult(
            definition: CategoryDefinition(id: category, title: "", subtitle: "", systemImage: "folder",
                                           tintHex: "000000", safety: .safe, roots: [home], strategy: .paths),
            items: urls.compactMap(DiskScanner().pathItem)
        )
    }

    private func folder(_ path: String, ageInDays days: Int) throws -> URL {
        try file(path + "/content.bin", ageInDays: days)
        try age(path, days: days)
        return home.appending(path: path, directoryHint: .isDirectory)
    }

    private func file(_ path: String, ageInDays days: Int) throws {
        let url = home.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1_024).write(to: url)
        try age(path, days: days)
    }

    private func age(_ path: String, days: Int) throws {
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-Double(days) * 86_400)],
                                              ofItemAtPath: home.appending(path: path).path)
    }
}
