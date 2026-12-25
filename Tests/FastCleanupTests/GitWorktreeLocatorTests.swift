import Foundation
import XCTest
@testable import FastCleanup

final class GitWorktreeLocatorTests: XCTestCase {
    private var home: URL!
    private var repository: URL { home.appending(path: "projects/app", directoryHint: .isDirectory) }
    private var worktree: URL { home.appending(path: "worktrees/feature", directoryHint: .isDirectory) }

    override func setUpWithError() throws {
        let temporary = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temporary) }
        home = URL(fileURLWithPath: String(cString: temporary), isDirectory: true)
            .appending(path: "GitWorktreeLocatorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"])
        try write("tracked.txt", "one", in: repository)
        try write(".gitignore", ".env\nnode_modules/\n", in: repository)
        try git(["add", "."])
        try git(["commit", "-qm", "first"])
        try git(["worktree", "add", "-q", "-b", "feature", worktree.path])
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    func testMergedCleanIdleWorktreeIsListedButMainCheckoutIsNot() throws {
        try write("node_modules/big.bin", String(repeating: "x", count: 500_000), in: worktree)
        let items = collect()
        XCTAssertEqual(items.map(\.url.standardizedFileURL.path), [worktree.standardizedFileURL.path])
        XCTAssertLessThan(try XCTUnwrap(items.first).size, 400_000, "node_modules is counted by its own category")
    }

    func testWorktreeInHiddenHomeFolderCountsItsOwnDependencies() throws {
        let hidden = home.appending(path: ".codex/worktrees/task", directoryHint: .isDirectory)
        try git(["worktree", "add", "-q", "-b", "task", hidden.path])
        try write("node_modules/big.bin", String(repeating: "x", count: 500_000), in: hidden)
        let item = try XCTUnwrap(collect().first { $0.name == "task" })
        XCTAssertGreaterThan(item.size, 400_000)
    }

    func testRecentlyUsedWorktreeIsKept() { XCTAssertTrue(collect(hoursLater: 1).isEmpty) }

    func testModifiedFileIsKept() throws {
        try write("tracked.txt", "two", in: worktree)
        XCTAssertTrue(collect().isEmpty)
    }

    func testUntrackedFileIsKept() throws {
        try write("notes.txt", "mine", in: worktree)
        XCTAssertTrue(collect().isEmpty)
    }

    func testHiddenEditIsKept() throws {
        try git(["update-index", "--assume-unchanged", "tracked.txt"], in: worktree)
        try write("tracked.txt", "two", in: worktree)
        XCTAssertTrue(collect().isEmpty)
    }

    func testUnmergedCommitIsKept() throws {
        try write("new.txt", "x", in: worktree)
        try git(["add", "."], in: worktree)
        try git(["commit", "-qm", "second"], in: worktree)
        XCTAssertTrue(collect().isEmpty)
        try git(["merge", "-q", "feature"])
        XCTAssertEqual(collect().count, 1)
    }

    func testLockedWorktreeIsKept() throws {
        try git(["worktree", "lock", worktree.path])
        XCTAssertTrue(collect().isEmpty)
    }

    func testOperationInProgressIsKept() throws {
        let data = try XCTUnwrap(GitMaintenance.gitDirectory(of: worktree))
        try FileManager.default.createDirectory(at: data.appending(path: "rebase-merge"), withIntermediateDirectories: true)
        XCTAssertTrue(collect().isEmpty)
    }

    func testSubmodulesAreKept() throws {
        try write(".gitmodules", "", in: repository)
        try git(["add", "."])
        try git(["commit", "-qm", "modules"])
        try git(["merge", "-q", "main"], in: worktree)
        XCTAssertTrue(collect().isEmpty)
    }

    func testUnknownDefaultBranchIsKept() throws {
        try git(["branch", "-m", "main", "trunk"])
        XCTAssertTrue(collect().isEmpty)
    }

    func testWorktreeInUseOrUncheckableIsKept() throws {
        XCTAssertTrue(collect(open: [worktree.path + "/tracked.txt"]).isEmpty)
        var locator = locator()
        locator.openPaths = { nil }
        XCTAssertTrue(locator.collect(roots: [home.appending(path: "projects")]).isEmpty)
        XCTAssertThrowsError(try locator.remove(worktree))
        XCTAssertTrue(exists(worktree))
    }

    func testWorktreeOutsideHomeIsKept() {
        var locator = locator()
        locator.home = home.appending(path: "projects")
        XCTAssertTrue(locator.collect(roots: [home.appending(path: "projects")]).isEmpty)
    }

    func testWorktreeThatBecomesDirtyAfterTheScanIsNotRemoved() throws {
        XCTAssertEqual(collect().count, 1)
        try write("notes.txt", "mine", in: worktree)
        XCTAssertThrowsError(try locator().remove(worktree))
        XCTAssertTrue(exists(worktree.appending(path: "notes.txt")))
    }

    func testMainCheckoutCannotBeRemoved() {
        XCTAssertThrowsError(try locator().remove(repository))
        XCTAssertTrue(exists(repository))
    }

    /// Uses the real Trash, then deletes its own uniquely named folder from it.
    func testRemovalKeepsBranchAndOtherWorktreeRecords() throws {
        let unique = home.appending(path: "worktrees/fastcleanup-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        let unplugged = home.appending(path: "worktrees/unplugged", directoryHint: .isDirectory)
        try git(["worktree", "add", "-q", "-b", "done", unique.path])
        try git(["worktree", "add", "-q", "-b", "away", unplugged.path])
        try FileManager.default.moveItem(at: unplugged, to: home.appending(path: "elsewhere"))
        try write(".env", "SECRET=1", in: unique)

        try locator().remove(unique)
        let trashed = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash/\(unique.lastPathComponent)")
        defer { try? FileManager.default.removeItem(at: trashed) }

        XCTAssertFalse(exists(unique))
        XCTAssertTrue(exists(trashed.appending(path: ".env")))
        let list = try git(["worktree", "list", "--porcelain"])
        XCTAssertFalse(list.contains(unique.lastPathComponent))
        XCTAssertTrue(list.contains("unplugged"))
        XCTAssertTrue(list.contains("worktrees/feature"))
        XCTAssertTrue(try git(["branch", "--list", "done"]).contains("done"))
    }

    func testCategoryIsOptIn() throws {
        let category = try XCTUnwrap(CategoryCatalog.all(home: home).first { $0.id == "git-worktrees" })
        XCTAssertFalse(category.defaultSelected)
        XCTAssertEqual(category.safety, .caution)
    }

    // MARK: Helpers

    private func locator(hoursLater: Double = 48, open: [String] = []) -> GitWorktreeLocator {
        let now = Date().addingTimeInterval(hoursLater * 3_600)
        return GitWorktreeLocator(home: home, openPaths: { OpenPathSnapshot(open: open) }, now: { now })
    }

    private func collect(hoursLater: Double = 48, open: [String] = []) -> [ScanItem] {
        locator(hoursLater: hoursLater, open: open).collect(roots: [home.appending(path: "projects")])
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func write(_ path: String, _ text: String, in folder: URL) throws {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @discardableResult
    private func git(_ arguments: [String], in folder: URL? = nil) throws -> String {
        let identity = ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"]
        let output = try CommandRunner.capture(URL(fileURLWithPath: "/usr/bin/git"),
                                               ["-C", (folder ?? repository).path] + identity + arguments)
        XCTAssertTrue(output.ok, "git \(arguments.joined(separator: " ")): \(output.stderr)")
        return output.stdout
    }
}
