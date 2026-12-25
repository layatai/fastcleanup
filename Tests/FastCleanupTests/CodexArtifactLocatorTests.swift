import Foundation
import XCTest
@testable import FastCleanup

final class CodexArtifactLocatorTests: XCTestCase {
    private var root: URL!
    private var workspacesRoot: URL!
    private var temporaryRoot: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "CodexArtifactLocatorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        workspacesRoot = root.appending(path: "Documents/Codex", directoryHint: .isDirectory)
        temporaryRoot = root.appending(path: "tmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspacesRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testCollectsOnlyStaleCodexTempFilesAndIgnoredWorkspaceArtifacts() throws {
        let session = workspacesRoot
            .appending(path: "2027-01-15", directoryHint: .isDirectory)
            .appending(path: "new-chat", directoryHint: .isDirectory)
        let ignoredBuild = try createDirectory(named: "build", under: session, ageInDays: 2)
        let ignoredWork = try createDirectory(named: "work", under: session, ageInDays: 2)
        _ = try createDirectory(named: "outputs", under: session, ageInDays: 2)

        let otherSession = workspacesRoot
            .appending(path: "2027-01-15", directoryHint: .isDirectory)
            .appending(path: "important-work", directoryHint: .isDirectory)
        _ = try createDirectory(named: ".build", under: otherSession, ageInDays: 2)

        let staleTemp = try createFile(named: ".com.openai.codex.stale", ageInDays: 2)
        _ = try createFile(named: ".com.openai.codex.active", ageInDays: 0)
        _ = try createFile(named: "unrelated.tmp", ageInDays: 2)

        let ignored = Set([ignoredBuild.standardizedFileURL.path, ignoredWork.standardizedFileURL.path])
        let fixedNow = now
        let locator = CodexArtifactLocator(
            now: { fixedNow },
            isGitIgnored: { candidate, _ in ignored.contains(candidate.standardizedFileURL.path) },
            openPaths: { _ in [] }
        )

        let urls = locator.collect(
            workspacesRoot: workspacesRoot,
            temporaryRoot: temporaryRoot,
            olderThanDays: 1
        )

        XCTAssertEqual(
            Set(urls.map(\.standardizedFileURL.path)),
            Set([
                ignoredBuild.standardizedFileURL.path,
                ignoredWork.standardizedFileURL.path,
                staleTemp.standardizedFileURL.path,
            ])
        )
    }

    func testReturnsNoWorkspaceArtifactsWhenGitDoesNotConfirmTheyAreIgnored() throws {
        let session = workspacesRoot
            .appending(path: "2027-01-15", directoryHint: .isDirectory)
            .appending(path: "dirty-work", directoryHint: .isDirectory)
        _ = try createDirectory(named: "work", under: session, ageInDays: 2)

        let fixedNow = now
        let locator = CodexArtifactLocator(
            now: { fixedNow },
            isGitIgnored: { _, _ in false },
            openPaths: { _ in [] }
        )

        XCTAssertTrue(locator.collect(
            workspacesRoot: workspacesRoot,
            temporaryRoot: temporaryRoot,
            olderThanDays: 1
        ).isEmpty)
    }

    func testExcludesCandidatesWithOpenHandles() throws {
        let staleTemp = try createFile(named: ".com.openai.codex.open", ageInDays: 2)
        let fixedNow = now
        let openPath = staleTemp.standardizedFileURL.path
        let locator = CodexArtifactLocator(
            now: { fixedNow },
            isGitIgnored: { _, _ in false },
            openPaths: { _ in [openPath] }
        )

        XCTAssertTrue(locator.collect(
            workspacesRoot: workspacesRoot,
            temporaryRoot: temporaryRoot,
            olderThanDays: 1
        ).isEmpty)
    }

    private func createDirectory(named name: String, under parent: URL, ageInDays: Int) throws -> URL {
        let directory = parent.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1_024).write(to: directory.appending(path: "artifact.bin"))
        try setModificationDate(of: directory, ageInDays: ageInDays)
        return directory
    }

    private func createFile(named name: String, ageInDays: Int) throws -> URL {
        let file = temporaryRoot.appending(path: name)
        try Data(repeating: 1, count: 1_024).write(to: file)
        try setModificationDate(of: file, ageInDays: ageInDays)
        return file
    }

    private func setModificationDate(of url: URL, ageInDays: Int) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-Double(ageInDays) * 86_400)],
            ofItemAtPath: url.path
        )
    }
}
