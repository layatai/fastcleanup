import Foundation
import XCTest
@testable import FastCleanup

final class SystemTemporaryArtifactLocatorTests: XCTestCase {
    private var root: URL!
    private let currentOwnerID: UInt32 = 501
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "SystemTemporaryArtifactLocatorTests-\(UUID().uuidString)",
                       directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testCollectsOnlyTopLevelEntriesOwnedByUserAndOlderThan24Hours() throws {
        let staleFile = try createFile(named: "stale.log", ageInHours: 25)
        let staleDirectory = try createDirectory(named: "stale-build", ageInHours: 48)
        let recentFile = try createFile(named: "recent.log", ageInHours: 2)
        let otherOwnerFile = try createFile(named: "system.log", ageInHours: 48)
        let nestedFile = staleDirectory.appending(path: "nested.log")

        let fixedNow = now
        let owners: [String: UInt32] = [
            staleFile.standardizedFileURL.path: currentOwnerID,
            staleDirectory.standardizedFileURL.path: currentOwnerID,
            recentFile.standardizedFileURL.path: currentOwnerID,
            otherOwnerFile.standardizedFileURL.path: 0,
            nestedFile.standardizedFileURL.path: currentOwnerID,
        ]
        let locator = SystemTemporaryArtifactLocator(
            now: { fixedNow },
            ownerID: { owners[$0.standardizedFileURL.path] },
            openPaths: { _ in [] }
        )

        let urls = locator.collect(
            root: root,
            ownedBy: currentOwnerID,
            olderThanHours: 24
        )

        XCTAssertEqual(
            Set(urls.map(\.standardizedFileURL.path)),
            Set([staleFile.standardizedFileURL.path, staleDirectory.standardizedFileURL.path])
        )
    }

    func testExcludesEntriesContainingOpenFiles() throws {
        let staleDirectory = try createDirectory(named: "active-build", ageInHours: 48)
        let openFile = staleDirectory.appending(path: "nested.log")
        let fixedNow = now
        let fixedOwnerID = currentOwnerID
        let locator = SystemTemporaryArtifactLocator(
            now: { fixedNow },
            ownerID: { _ in fixedOwnerID },
            openPaths: { _ in [openFile.standardizedFileURL.path] }
        )

        XCTAssertTrue(locator.collect(
            root: root,
            ownedBy: currentOwnerID,
            olderThanHours: 24
        ).isEmpty)
    }

    private func createFile(named name: String, ageInHours: Int) throws -> URL {
        let file = root.appending(path: name)
        try Data(repeating: 1, count: 1_024).write(to: file)
        try setModificationDate(of: file, ageInHours: ageInHours)
        return file
    }

    private func createDirectory(named name: String, ageInHours: Int) throws -> URL {
        let directory = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1_024).write(to: directory.appending(path: "nested.log"))
        try setModificationDate(of: directory, ageInHours: ageInHours)
        return directory
    }

    private func setModificationDate(of url: URL, ageInHours: Int) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-Double(ageInHours) * 3_600)],
            ofItemAtPath: url.path
        )
    }
}
