import Foundation
import XCTest
@testable import FastCleanup

final class ProjectArchiveScannerTests: XCTestCase {
    private var root: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "ProjectArchiveScannerTests-\(UUID().uuidString)",
                       directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testFindsOnlyInactiveTopLevelProjectDirectories() throws {
        let oldProject = try createProject(named: "old-project", ageInDays: 181, isGit: true)
        _ = try createProject(named: "recent-project", ageInDays: 10, isGit: false)
        let container = try createProject(named: "container", ageInDays: 181, isGit: false)
        let nestedOld = container.appending(path: "nested-old", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nestedOld, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-181 * 86_400)],
            ofItemAtPath: nestedOld.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-181 * 86_400)],
            ofItemAtPath: container.path
        )
        // Edited today, though its own folder's date is old.
        let edited = try createProject(named: "edited-project", ageInDays: 181, isGit: false)
        try FileManager.default.setAttributes(
            [.modificationDate: now], ofItemAtPath: edited.appending(path: "data.bin").path)
        let symlink = root.appending(path: "linked-project")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: oldProject)

        let candidates = ProjectArchiveScanner().scan(
            projectsRoot: root,
            olderThanDays: 180,
            now: now
        )

        XCTAssertEqual(Set(candidates.map(\.name)), ["container", "old-project"])
        XCTAssertTrue(candidates.first(where: { $0.name == "old-project" })?.isGitRepository == true)
        XCTAssertFalse(candidates.contains { $0.url == nestedOld })
        XCTAssertFalse(candidates.contains { $0.url == symlink })
        XCTAssertTrue(candidates.allSatisfy { $0.size > 0 })
    }

    private func createProject(named name: String, ageInDays: Int, isGit: Bool) throws -> URL {
        let project = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 2_048).write(to: project.appending(path: "data.bin"))
        if isGit {
            try FileManager.default.createDirectory(
                at: project.appending(path: ".git", directoryHint: .isDirectory),
                withIntermediateDirectories: true
            )
        }
        let paths = ["data.bin"] + (isGit ? [".git"] : [])
        for path in paths.map({ project.appending(path: $0).path }) + [project.path] {
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(-Double(ageInDays) * 86_400)],
                ofItemAtPath: path
            )
        }
        return project
    }
}
