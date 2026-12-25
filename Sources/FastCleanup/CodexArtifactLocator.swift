import Foundation

/// Locates only Codex artifacts that can be safely previewed and regenerated.
///
/// Persistent Codex state (`~/.codex` sessions/configuration, runtime/plugin caches,
/// output bundles, and workspace source) is deliberately outside this boundary.
struct CodexArtifactLocator: Sendable {
    typealias GitIgnoreCheck = @Sendable (_ candidate: URL, _ workspace: URL) -> Bool
    typealias OpenPathCheck = @Sendable (_ candidates: [URL]) -> Set<String>

    private static let workspaceArtifactNames = ["build", ".build", "work"]
    private static let temporaryFilePrefix = ".com.openai.codex."

    private let now: @Sendable () -> Date
    private let isGitIgnored: GitIgnoreCheck
    private let openPaths: OpenPathCheck

    init(
        now: (@Sendable () -> Date)? = nil,
        isGitIgnored: GitIgnoreCheck? = nil,
        openPaths: OpenPathCheck? = nil
    ) {
        self.now = now ?? { Date() }
        self.isGitIgnored = isGitIgnored ?? { candidate, workspace in
            CodexArtifactLocator.gitConfirmsIgnored(candidate: candidate, workspace: workspace)
        }
        self.openPaths = openPaths ?? { OpenFileInspector.openPaths(in: $0) }
    }

    func collect(
        workspacesRoot: URL,
        temporaryRoot: URL,
        olderThanDays days: Int
    ) -> [URL] {
        let cutoff = now().addingTimeInterval(-Double(days) * 86_400)
        let candidates = staleTemporaryFiles(in: temporaryRoot, before: cutoff)
            + staleIgnoredWorkspaceArtifacts(in: workspacesRoot, before: cutoff)
        let open = openPaths(candidates)
        return candidates.filter { candidate in
            let path = candidate.standardizedFileURL.path
            return !open.contains { $0 == path || $0.hasPrefix(path + "/") }
        }
    }

    private func staleTemporaryFiles(in root: URL, before cutoff: Date) -> [URL] {
        directoryChildren(of: root, includingHidden: true).filter { url in
            guard url.lastPathComponent.hasPrefix(Self.temporaryFilePrefix),
                  let values = try? url.resourceValues(
                    forKeys: [.isRegularFileKey, .contentModificationDateKey]
                  ) else { return false }
            return values.isRegularFile == true
                && (values.contentModificationDate ?? .distantFuture) < cutoff
        }
    }

    private func staleIgnoredWorkspaceArtifacts(in root: URL, before cutoff: Date) -> [URL] {
        directoryChildren(of: root).flatMap { dateDirectory in
            directoryChildren(of: dateDirectory).flatMap { workspace in
                Self.workspaceArtifactNames.compactMap { name in
                    let candidate = workspace.appending(path: name, directoryHint: .isDirectory)
                    guard FileManager.default.fileExists(atPath: candidate.path),
                          modificationDate(of: candidate) < cutoff,
                          isGitIgnored(candidate, workspace) else { return nil }
                    return candidate
                }
            }
        }
    }

    private func directoryChildren(of root: URL, includingHidden: Bool = false) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: includingHidden ? [] : [.skipsHiddenFiles]
        )) ?? []
    }

    private func modificationDate(of url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            ?? .distantFuture
    }

    private static func gitConfirmsIgnored(candidate: URL, workspace: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = workspace
        process.arguments = ["check-ignore", "--quiet", "--", candidate.lastPathComponent]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}
