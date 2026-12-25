import Foundation
import XCTest
@testable import FastCleanup

final class ProjectArchiverTests: XCTestCase {
    private var root: URL!
    private var projectsRoot: URL!
    private var destinationRoot: URL!
    private var reportsRoot: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "ProjectArchiverTests-\(UUID().uuidString)",
                       directoryHint: .isDirectory)
        projectsRoot = root.appending(path: "projects", directoryHint: .isDirectory)
        destinationRoot = root.appending(path: "destination", directoryHint: .isDirectory)
        reportsRoot = root.appending(path: "reports", directoryHint: .isDirectory)
        for directory in [projectsRoot!, destinationRoot!, reportsRoot!] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testCreatesVerifiedArchiveReportsAndRemovesSourceOnlyAfterVerification() throws {
        guard let zstdURL = CommandRunner.resolve("zstd") else {
            throw XCTSkip("zstd is not installed")
        }
        let project = try createProject(named: "sample-project")
        let candidate = candidate(for: project)
        let archiver = ProjectArchiver(zstdURL: zstdURL)
        let session = try archiver.prepareSession(
            destinationRoot: destinationRoot,
            projects: [candidate],
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )

        let record = try archiver.archive(candidate, in: session)

        XCTAssertTrue(FileManager.default.fileExists(atPath: project.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.archiveURL.path))
        XCTAssertGreaterThan(record.archiveSize, 0)
        XCTAssertGreaterThan(record.entryCount, 1)
        XCTAssertEqual(record.sha256.count, 64)
        XCTAssertEqual(record.sourceDisposition, .preserved)

        let initialReports = try archiver.writeReports(
            session: session,
            records: [record],
            failures: [],
            homeDirectory: reportsRoot
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: initialReports.checksumManifest.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: initialReports.sessionReport.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: initialReports.homeReport.path))

        let removedRecord = try archiver.removeVerifiedSource(for: record, useTrash: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.path))
        XCTAssertEqual(removedRecord.sourceDisposition, .deleted)

        let finalReports = try archiver.writeReports(
            session: session,
            records: [removedRecord],
            failures: [],
            homeDirectory: reportsRoot
        )
        let report = try String(contentsOf: finalReports.sessionReport, encoding: .utf8)
        let checksums = try String(contentsOf: finalReports.checksumManifest, encoding: .utf8)
        XCTAssertTrue(report.contains("sample-project"))
        XCTAssertTrue(report.contains("deleted"))
        XCTAssertTrue(report.contains(record.sha256))
        XCTAssertTrue(checksums.contains("\(record.sha256)  sample-project.tar.zst"))
    }

    func testProjectChangedAfterArchivingIsKept() throws {
        guard let zstdURL = CommandRunner.resolve("zstd") else { throw XCTSkip("zstd is not installed") }
        let archiver = ProjectArchiver(zstdURL: zstdURL)
        let fm = FileManager.default
        // Same size and modified date, a new file, and a deleted file.
        let edits: [String: (URL) throws -> Void] = [
            "edited": { project in
                let file = project.appending(path: "README.md")
                let date = try XCTUnwrap(fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
                try Data("HELLO".utf8).write(to: file)
                try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
            },
            "added": { try Data("new".utf8).write(to: $0.appending(path: "nested/new.txt")) },
            "removed": { try fm.removeItem(at: $0.appending(path: "nested/data.bin")) },
        ]
        for (name, edit) in edits {
            let project = try createProject(named: name)
            let candidate = candidate(for: project)
            let session = try archiver.prepareSession(destinationRoot: destinationRoot, projects: [candidate])
            let record = try archiver.archive(candidate, in: session)
            try edit(project)
            XCTAssertThrowsError(try archiver.removeVerifiedSource(for: record, useTrash: false), name) {
                guard case ProjectArchiveError.sourceChanged = $0 else { return XCTFail("\(name): \($0)") }
            }
            XCTAssertTrue(fm.fileExists(atPath: project.path), name)
        }
    }

    func testFailedArchiveNeverRemovesSourceOrLeavesPartialOutput() throws {
        let project = try createProject(named: "must-survive")
        let candidate = candidate(for: project)
        let archiver = ProjectArchiver(
            zstdURL: URL(fileURLWithPath: "/usr/bin/false")
        )
        let session = try archiver.prepareSession(
            destinationRoot: destinationRoot,
            projects: [candidate]
        )

        XCTAssertThrowsError(try archiver.archive(candidate, in: session))
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: session.directory.appending(path: "must-survive.tar.zst").path
            )
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: session.directory.appending(path: "must-survive.tar.zst.partial").path
            )
        )
    }

    func testDATAMACArchiveSmokeWhenEnabled() throws {
        guard ProcessInfo.processInfo.environment["FASTCLEANUP_DATAMAC_SMOKE"] == "1" else {
            throw XCTSkip("Set FASTCLEANUP_DATAMAC_SMOKE=1 to test the external volume")
        }
        let datamac = URL(fileURLWithPath: "/Volumes/DATAMAC", isDirectory: true)
        guard FileManager.default.fileExists(atPath: datamac.path) else {
            throw XCTSkip("DATAMAC is not mounted")
        }
        guard let zstdURL = CommandRunner.resolve("zstd") else {
            throw XCTSkip("zstd is not installed")
        }

        let project = try createProject(named: "datamac-smoke-\(UUID().uuidString)")
        let candidate = candidate(for: project)
        let archiver = ProjectArchiver(zstdURL: zstdURL)
        let session = try archiver.prepareSession(
            destinationRoot: datamac,
            projects: [candidate]
        )
        defer {
            try? FileManager.default.removeItem(at: session.directory)
            let sidecar = session.directory.deletingLastPathComponent()
                .appending(path: "._\(session.directory.lastPathComponent)")
            try? FileManager.default.removeItem(at: sidecar)
        }

        let record = try archiver.archive(candidate, in: session)
        let reports = try archiver.writeReports(
            session: session,
            records: [record],
            failures: [],
            homeDirectory: reportsRoot
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: record.archiveURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: reports.checksumManifest.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: reports.sessionReport.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.path))
    }

    private func createProject(named name: String) throws -> URL {
        let project = projectsRoot.appending(path: name, directoryHint: .isDirectory)
        let nested = project.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: project.appending(path: "README.md"))
        try Data(repeating: 9, count: 4_096).write(to: nested.appending(path: "data.bin"))
        try FileManager.default.createDirectory(
            at: project.appending(path: ".git", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        return project
    }

    private func candidate(for project: URL) -> ProjectArchiveCandidate {
        ProjectArchiveCandidate(
            url: project,
            size: DiskScanner().size(of: project),
            modified: Date(timeIntervalSince1970: 1_700_000_000),
            isGitRepository: true
        )
    }
}
