import Foundation
import XCTest
@testable import FastCleanup

final class CategoryCatalogSafetyTests: XCTestCase {
    private var root: URL!
    private var temporaryRoot: URL!
    private var sharedTemporaryRoot: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "CategoryCatalogSafetyTests-\(UUID().uuidString)",
                       directoryHint: .isDirectory)
        temporaryRoot = root.appending(path: "tmp", directoryHint: .isDirectory)
        sharedTemporaryRoot = root.appending(path: "private-tmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: sharedTemporaryRoot,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testPackageStoresTargetOnlyCacheDataAndProtectRuntimeDirectories() throws {
        let pnpmStore = try createDirectory("Library/pnpm/store")
        let pnpmTools = try createDirectory("Library/pnpm/.tools")
        let npmCache = try createDirectory(".npm/_cacache")
        let codexRuntimes = try createDirectory(".cache/codex-runtimes")
        let claudeCache = try createDirectory(".cache/claude")
        let puppeteerCache = try createDirectory(".cache/puppeteer")

        let category = try category("pkg-stores")
        let rootPaths = Set(category.roots.map(\.standardizedFileURL.path))

        XCTAssertTrue(rootPaths.contains(pnpmStore.standardizedFileURL.path))
        XCTAssertTrue(rootPaths.contains(npmCache.standardizedFileURL.path))
        XCTAssertTrue(rootPaths.contains(puppeteerCache.standardizedFileURL.path))
        XCTAssertFalse(rootPaths.contains(pnpmTools.standardizedFileURL.path))
        XCTAssertFalse(rootPaths.contains(codexRuntimes.standardizedFileURL.path))
        XCTAssertFalse(rootPaths.contains(claudeCache.standardizedFileURL.path))
        XCTAssertFalse(rootPaths.contains(root.appending(path: ".cache").standardizedFileURL.path))
        XCTAssertTrue(category.defaultSelected)

        let scannedPaths = Set(DiskScanner().collect(category).map(\.url.standardizedFileURL.path))
        XCTAssertFalse(scannedPaths.contains(pnpmTools.standardizedFileURL.path))
        XCTAssertFalse(scannedPaths.contains(codexRuntimes.standardizedFileURL.path))
        XCTAssertFalse(scannedPaths.contains(claudeCache.standardizedFileURL.path))
    }

    func testApplicationCachesDoNotDoubleCountValidatedOrPackageCaches() throws {
        let generalCache = try createDirectory("Library/Caches/BraveSoftware")
        let packageCache = try createDirectory("Library/Caches/Yarn")
        let validatedCache = try createDirectory("Library/Caches/rancher-desktop-updater")

        let applicationCaches = try category("app-caches")
        let applicationPaths = Set(
            DiskScanner().collect(applicationCaches).map(\.url.standardizedFileURL.path)
        )

        XCTAssertTrue(applicationPaths.contains(generalCache.standardizedFileURL.path))
        XCTAssertFalse(applicationPaths.contains(packageCache.standardizedFileURL.path))
        XCTAssertFalse(applicationPaths.contains(validatedCache.standardizedFileURL.path))
        XCTAssertFalse(applicationCaches.defaultSelected)

        let validatedPaths = Set(
            DiskScanner().collect(try category("validated-caches"))
                .map(\.url.standardizedFileURL.path)
        )
        XCTAssertEqual(validatedPaths, [validatedCache.standardizedFileURL.path])
    }

    func testStaleLogsKeepRecentFiles() throws {
        let oldLog = try createFile("Library/Logs/old.log", ageInDays: 8)
        _ = try createFile("Library/Logs/recent.log", ageInDays: 1)

        let items = DiskScanner().collect(try category("logs"))

        XCTAssertEqual(items.map(\.url.standardizedFileURL.path), [oldLog.standardizedFileURL.path])
    }

    func testTerraformWorkDirectoriesAreReviewFirstAndSkipGitInternals() throws {
        let generated = try createDirectory("projects/app/.terraform")
        _ = try createDirectory("projects/app/.git/.terraform")

        let category = try category("terraform-workdirs")
        let items = DiskScanner().collect(category)

        XCTAssertFalse(category.defaultSelected)
        XCTAssertEqual(
            items.map(\.url.standardizedFileURL.path),
            [generated.standardizedFileURL.path]
        )
    }

    private func category(_ id: String) throws -> CategoryDefinition {
        try XCTUnwrap(
            CategoryCatalog.all(
                home: root,
                temporaryRoot: temporaryRoot,
                sharedTemporaryRoot: sharedTemporaryRoot
            ).first { $0.id == id }
        )
    }

    @discardableResult
    private func createDirectory(_ relativePath: String) throws -> URL {
        let directory = root.appending(path: relativePath, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1_024)
            .write(to: directory.appending(path: "cache.bin"))
        return directory
    }

    private func createFile(_ relativePath: String, ageInDays: Int) throws -> URL {
        let file = root.appending(path: relativePath)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(repeating: 1, count: 1_024).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-Double(ageInDays) * 86_400)],
            ofItemAtPath: file.path
        )
        return file
    }
}
