import Foundation
import XCTest
@testable import FastCleanup

final class DiskScannerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "FastCleanupTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testChildrenExcludingKeepsCategoriesDisjoint() throws {
        let included = root.appending(path: "included", directoryHint: .isDirectory)
        let excluded = root.appending(path: "swiftpm", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: included, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: excluded, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1_024).write(to: included.appending(path: "included.bin"))
        try Data(repeating: 1, count: 2_048).write(to: excluded.appending(path: "excluded.bin"))

        let definition = CategoryDefinition(
            id: "test",
            title: "Test",
            subtitle: "",
            systemImage: "folder",
            tintHex: "000000",
            safety: .safe,
            roots: [root],
            strategy: .childrenExcluding(["swiftpm"])
        )

        let items = DiskScanner().collect(definition)

        XCTAssertEqual(items.map(\.name), ["included"])
        XCTAssertGreaterThanOrEqual(items[0].size, 1_024)
    }

    func testChildrenExcludingPrefixesKeepsCodexTempFilesDisjoint() throws {
        _ = try createFile(named: ".com.openai.codex.stale", ageInDays: 2)
        let included = try createFile(named: "other-temp.bin", ageInDays: 2)

        let definition = CategoryDefinition(
            id: "test",
            title: "Test",
            subtitle: "",
            systemImage: "folder",
            tintHex: "000000",
            safety: .safe,
            roots: [root],
            strategy: .childrenExcludingPrefixes([".com.openai.codex."])
        )

        let items = DiskScanner().collect(definition)

        XCTAssertEqual(items.map(\.name), [included.lastPathComponent])
    }

    func testOnlyOldDesktopScreenshotsAreListed() throws {
        let oldScreenshot = try createFile(named: "Screenshot 2026-01-02 at 09.41.00.png", ageInDays: 15)
        let oldScreenShot = try createFile(named: "Screen Shot 2020-01-02 at 9.41.00 AM.jpg", ageInDays: 15)
        _ = try createFile(named: "Screenshot 2026-01-03 at 09.41.00.png", ageInDays: 1)
        for name in ["ScreenshotView.swift", "Screenshot instructions.docx", "Screenshot of contract.png",
                     "Screenshot 2026-01-02 at 09.41.00.txt", "My Screenshot 2026-01-02 at 09.41.00.png"] {
            _ = try createFile(named: name, ageInDays: 15)
        }
        _ = try createFile(named: "notes.png", ageInDays: 15)
        let nested = root.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        _ = try createFile(named: "Screenshot 2026-01-04 at 09.41.00.png", ageInDays: 15, in: nested)

        let definition = CategoryDefinition(
            id: "old-screenshots", title: "Old Screenshots", subtitle: "", systemImage: "camera",
            tintHex: "000000", safety: .safe, roots: [root],
            strategy: .oldScreenshots(olderThanDays: 14)
        )

        let items = DiskScanner().collect(definition)

        XCTAssertEqual(
            Set(items.map(\.name)),
            Set([oldScreenshot.lastPathComponent, oldScreenShot.lastPathComponent])
        )
    }

    func testInstalledToolsInHiddenHomeFoldersAreNotListed() throws {
        let kept = ["projects/app/node_modules", "projects/app/.next", "projects/.hidden/app/dist"]
        let tools = [".nvm/versions/node/v22/lib/node_modules", ".vscode/extensions/x/dist", ".turbo"]
        for path in kept + tools {
            let folder = root.appending(path: path, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = try createFile(named: "content.bin", ageInDays: 1, in: folder)
        }
        let listed = CategoryCatalog.all(home: root)
            .filter { ["node-modules", "build-artifacts"].contains($0.id) }
            .flatMap(DiskScanner().collect)
            .map(\.path)
        XCTAssertEqual(listed.count, kept.count)
        for path in kept { XCTAssertTrue(listed.contains { $0.hasSuffix("/" + path) }, path) }
    }

    private func createFile(named name: String, ageInDays: Int, in directory: URL? = nil) throws -> URL {
        let file = (directory ?? root).appending(path: name)
        try Data(repeating: 1, count: 1_024).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-Double(ageInDays) * 86_400)],
            ofItemAtPath: file.path
        )
        return file
    }
}
