import Foundation

/// Locates stale top-level entries in a shared temporary directory without crossing
/// user boundaries or selecting files that are still open.
struct SystemTemporaryArtifactLocator: Sendable {
    typealias OwnerLookup = @Sendable (_ url: URL) -> UInt32?
    typealias OpenPathCheck = @Sendable (_ candidates: [URL]) -> Set<String>

    private let now: @Sendable () -> Date
    private let ownerID: OwnerLookup
    private let openPaths: OpenPathCheck

    init(
        now: (@Sendable () -> Date)? = nil,
        ownerID: OwnerLookup? = nil,
        openPaths: OpenPathCheck? = nil
    ) {
        self.now = now ?? { Date() }
        self.ownerID = ownerID ?? { url in
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            return (attributes?[.ownerAccountID] as? NSNumber)?.uint32Value
        }
        self.openPaths = openPaths ?? { OpenFileInspector.openPaths(in: $0) }
    }

    func collect(root: URL, ownedBy expectedOwnerID: UInt32, olderThanHours hours: Int) -> [URL] {
        let cutoff = now().addingTimeInterval(-Double(hours) * 3_600)
        let candidates = directoryChildren(of: root).filter { candidate in
            guard ownerID(candidate) == expectedOwnerID,
                  let modified = modificationDate(of: candidate) else { return false }
            return modified < cutoff
        }

        let open = openPaths(candidates)
        return candidates.filter { candidate in
            let candidatePath = candidate.standardizedFileURL.path
            return !open.contains {
                $0 == candidatePath || $0.hasPrefix(candidatePath + "/")
            }
        }
    }

    private func directoryChildren(of root: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        )) ?? []
    }

    private func modificationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
