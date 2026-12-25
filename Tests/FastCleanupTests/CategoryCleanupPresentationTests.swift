import Foundation
import XCTest
@testable import FastCleanup

final class CategoryCleanupPresentationTests: XCTestCase {
    func testTrashCategoryConfirmationReflectsRecoverableMode() {
        let result = makeResult(action: .trash, itemCount: 2)

        XCTAssertEqual(result.separateCleanupButtonTitle(useTrash: true), "Clean Category")
        XCTAssertTrue(result.separateCleanupConfirmationMessage(useTrash: true).contains("2 items"))
        XCTAssertTrue(result.separateCleanupConfirmationMessage(useTrash: true).contains("Trash"))
    }

    func testTrashCategoryConfirmationWarnsForPermanentDelete() {
        let result = makeResult(action: .trash, itemCount: 1)

        XCTAssertEqual(result.separateCleanupButtonTitle(useTrash: false), "Delete Category")
        XCTAssertTrue(
            result.separateCleanupConfirmationMessage(useTrash: false).contains("cannot be undone")
        )
    }

    func testCommandCategoryConfirmationNamesCommand() {
        let command = ShellCommand(executable: "brew", arguments: ["cleanup", "-s"])
        let result = makeResult(action: .command(command), itemCount: 0)

        XCTAssertEqual(result.separateCleanupButtonTitle(useTrash: true), "Run Category")
        XCTAssertTrue(
            result.separateCleanupConfirmationMessage(useTrash: true).contains(command.display)
        )
    }

    func testHoverActionStaysVisibleWhileConfirmationIsOpen() {
        XCTAssertTrue(
            CategoryActionIconPresentation.showsAction(
                actionOnHover: true,
                isHovered: false,
                isConfirming: true
            )
        )
    }

    func testPopoverHoverActionUsesExternalConfirmationWhenProvided() {
        XCTAssertTrue(
            CategoryActionIconPresentation.usesExternalConfirmation(hasExternalHandler: true)
        )
        XCTAssertFalse(
            CategoryActionIconPresentation.usesExternalConfirmation(hasExternalHandler: false)
        )
    }

    private func makeResult(action: CleanupAction, itemCount: Int) -> CategoryResult {
        let definition = CategoryDefinition(
            id: "test",
            title: "Test Category",
            subtitle: "",
            systemImage: "trash",
            tintHex: "000000",
            safety: .safe,
            roots: [],
            strategy: .paths,
            action: action
        )
        let items = (0..<itemCount).map { index in
            ScanItem(
                url: URL(fileURLWithPath: "/tmp/item-\(index)"),
                size: 1_024,
                modified: nil
            )
        }
        return CategoryResult(definition: definition, items: items)
    }
}

final class CleanReportTests: XCTestCase {
    func testTrashedItemsAreNotReportedAsFreed() {
        func headline(_ freed: Int64, _ trashed: Int64) -> String {
            CleanReport(outcome: CleanOutcome(freed: freed, trashed: trashed), freeBefore: 0, freeAfter: 0).headline
        }
        XCTAssertTrue(headline(0, 1_000_000).hasPrefix("Moved"))
        XCTAssertTrue(headline(1_000_000, 0).hasPrefix("Freed"))
        XCTAssertEqual(headline(0, 0), "Nothing was freed")
    }

    func testUnmeasuredSpaceIsNotReportedAsNothing() {
        let skipped = [SkippedItem(name: "docker", reason: "not running")]
        func report(_ skipped: [SkippedItem]) -> CleanReport {
            CleanReport(outcome: CleanOutcome(freed: 0, trashed: 0, skipped: skipped), freeBefore: 1, freeAfter: 2)
        }
        XCTAssertEqual(report([]).headline, "Cleanup finished")
        XCTAssertTrue(report([]).didWork)
        XCTAssertEqual(report(skipped).headline, "Nothing was freed")
    }

    func testDiskBarGoalMark() {
        XCTAssertEqual(DiskBar.goalPosition(goal: 25, total: 100), 0.75)
        XCTAssertNil(DiskBar.goalPosition(goal: 100, total: 100))
        XCTAssertNil(DiskBar.goalPosition(goal: 25, total: 0))
    }

    func testCleaningDeletesItemsButLeavesTheTrashAloneInTrashMode() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "CleanReportTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func target(_ id: String) throws -> CategoryResult {
            let file = folder.appending(path: id)
            try Data(repeating: 1, count: 10_000).write(to: file)
            return CategoryResult(
                definition: CategoryDefinition(id: id, title: id, subtitle: "", systemImage: "trash", tintHex: "000000",
                                               safety: .safe, roots: [folder], strategy: .children),
                items: [try XCTUnwrap(DiskScanner().pathItem(file))])
        }
        let deleted = AppState.perform([try target("cache")], useTrash: false, scanner: DiskScanner())
        XCTAssertGreaterThan(deleted.freed, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "cache").path))

        let kept = AppState.perform([try target("trash")], useTrash: true, scanner: DiskScanner())
        XCTAssertEqual(kept.trashed, 0)
        XCTAssertEqual(kept.skipped.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "trash").path))
    }
}

final class RatingFilterTests: XCTestCase {
    func testEachFilterShowsOnlyItsOwnItems() {
        func item(_ rating: Rating?, inUse: Bool = false) -> ScanItem {
            var item = ScanItem(url: URL(fileURLWithPath: "/x"), size: 1, modified: nil)
            item.advice = ItemAdvice(rating: rating, inUse: inUse, lastUsed: nil, project: nil, reason: "")
            return item
        }
        // Clean first, Review, Keep, in use (though rated Clean first), merged worktree, unrated.
        let items = [item(.first), item(.review), item(.keep), item(.first, inUse: true), item(nil),
                     ScanItem(url: URL(fileURLWithPath: "/x"), size: 1, modified: nil)]
        func shown(_ filter: DetailWindowView.ItemFilter) -> [Int] { items.indices.filter { filter.matches(items[$0]) } }
        XCTAssertEqual(shown(.all), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(shown(.first), [0])
        XCTAssertEqual(shown(.review), [1])
        XCTAssertEqual(shown(.keep), [2])
        XCTAssertEqual(shown(.inUse), [3])
    }

    @MainActor func testBackAndForwardSkipRemovedPages() {
        let model = WindowModel()
        for page in ["a", "b", "a"] { model.page = page }
        model.goBack()
        XCTAssertEqual(model.page, "b")
        XCTAssertEqual(model.forwardStack, ["a"])
        model.keepPages(["a"])                                  // a cleanup removed "b", the open page
        XCTAssertEqual(model.page, WindowModel.overviewID)
        XCTAssertEqual(model.backStack, [WindowModel.overviewID, "a"])
        model.goBack()
        XCTAssertEqual(model.page, "a")
        model.page = "c"                                        // a new page ends Forward
        XCTAssertTrue(model.forwardStack.isEmpty)
    }
}
