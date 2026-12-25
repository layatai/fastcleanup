import Foundation
import XCTest
@testable import FastCleanup

final class CategoryRefreshTests: XCTestCase {
    func testMergeReplacesOnlyRefreshedCategories() {
        let existing = [
            makeResult(id: "cleaned", size: 4_096),
            makeResult(id: "untouched", size: 2_048)
        ]
        let refreshed = [makeResult(id: "cleaned", size: 1_024)]

        let merged = CategoryRefresh.merge(existing: existing, refreshed: refreshed)

        XCTAssertEqual(merged.map(\.id), ["untouched", "cleaned"])
        XCTAssertEqual(merged.first(where: { $0.id == "cleaned" })?.totalSize, 1_024)
    }

    func testMergeRemovesEmptyFileCategory() {
        let existing = [
            makeResult(id: "cleaned", size: 4_096),
            makeResult(id: "untouched", size: 2_048)
        ]

        let merged = CategoryRefresh.merge(
            existing: existing,
            refreshed: [makeResult(id: "cleaned", size: 0)]
        )

        XCTAssertEqual(merged.map(\.id), ["untouched"])
    }

    func testMergeKeepsEmptyCommandCategoryVisible() {
        let command = ShellCommand(executable: "brew", arguments: ["cleanup"])
        let refreshed = makeResult(id: "command", size: 0, action: .command(command))

        let merged = CategoryRefresh.merge(existing: [], refreshed: [refreshed])

        XCTAssertEqual(merged.map(\.id), ["command"])
    }

    private func makeResult(
        id: String,
        size: Int64,
        action: CleanupAction = .trash
    ) -> CategoryResult {
        let definition = CategoryDefinition(
            id: id,
            title: id,
            subtitle: "",
            systemImage: "trash",
            tintHex: "000000",
            safety: .safe,
            roots: [],
            strategy: .paths,
            action: action
        )
        let items = size == 0
            ? []
            : [ScanItem(url: URL(fileURLWithPath: "/tmp/\(id)"), size: size, modified: nil)]
        return CategoryResult(definition: definition, items: items)
    }
}
