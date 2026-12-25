import Foundation

struct ProjectArchiveScanner: Sendable {
    private let diskScanner: DiskScanner

    init(diskScanner: DiskScanner = DiskScanner()) {
        self.diskScanner = diskScanner
    }

    func scan(projectsRoot: URL, olderThanDays: Int, now: Date = Date()) -> [ProjectArchiveCandidate] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey,
        ]
        let cutoff = now.addingTimeInterval(-Double(olderThanDays) * 86_400)
        guard let children = try? fm.contentsOfDirectory(
            at: projectsRoot,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return children.compactMap { url in
            guard !Task.isCancelled else { return nil }
            let values = try? url.resourceValues(forKeys: keys)
            guard values?.isDirectory == true,
                  values?.isSymbolicLink != true,
                  let folderDate = values?.contentModificationDate,
                  folderDate < cutoff else { return nil }
            // The folder's own date misses edits to existing files and changes in subfolders.
            let (size, newest) = diskScanner.measure(url)
            let modified = newest ?? folderDate
            guard size > 0, modified < cutoff else { return nil }
            let gitPath = url.appending(path: ".git").path
            return ProjectArchiveCandidate(
                url: url,
                size: size,
                modified: modified,
                isGitRepository: fm.fileExists(atPath: gitPath)
            )
        }
        .sorted {
            if $0.modified == $1.modified { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return $0.modified < $1.modified
        }
    }
}
