import Foundation

struct ProjectArchiveCandidate: Identifiable, Hashable, Sendable {
    let url: URL
    let size: Int64
    let modified: Date
    let isGitRepository: Bool

    var id: String { url.standardizedFileURL.path }
    var name: String { url.lastPathComponent }
}

enum ArchiveSourceDisposition: String, Sendable {
    case preserved
    case movedToTrash
    case deleted
}

struct ProjectArchiveRecord: Sendable {
    let candidate: ProjectArchiveCandidate
    let archiveURL: URL
    let archiveSize: Int64
    let entryCount: Int
    let sha256: String
    /// State of every file in the project when it was archived.
    let sourceFingerprint: String
    var sourceDisposition: ArchiveSourceDisposition
}

struct ProjectArchiveFailure: Sendable {
    let projectName: String
    let message: String
}

struct ProjectArchiveSession: Sendable {
    let directory: URL
    let startedAt: Date
}

struct ProjectArchiveReportURLs: Sendable {
    let checksumManifest: URL
    let sessionReport: URL
    let homeReport: URL
}

enum ProjectArchiveError: LocalizedError {
    case zstdUnavailable
    case invalidSource(URL)
    case unsafeDestination(URL)
    case destinationUnavailable(URL)
    case destinationTooSmall(required: Int64, available: Int64)
    case outputExists(URL)
    case commandFailed(String)
    case entryCountMismatch(project: String, source: Int, archive: Int)
    case checksumMismatch(String)
    case sourceChanged(String)
    case sourceRemovalFailed(URL)

    var errorDescription: String? {
        switch self {
        case .zstdUnavailable:
            return "zstd is not installed. Install it with Homebrew before archiving."
        case .invalidSource(let url):
            return "Invalid project source: \(url.path)"
        case .unsafeDestination(let url):
            return "Archive destination cannot be inside a selected project: \(url.path)"
        case .destinationUnavailable(let url):
            return "Archive destination is unavailable or not writable: \(url.path)"
        case .destinationTooSmall(let required, let available):
            return "Destination needs \(Format.bytes(required)); only \(Format.bytes(available)) is available."
        case .outputExists(let url):
            return "Archive output already exists: \(url.path)"
        case .commandFailed(let command):
            return "Archive command failed: \(command)"
        case .entryCountMismatch(let project, let source, let archive):
            return "\(project) verification failed: source has \(source) entries; archive has \(archive)."
        case .checksumMismatch(let project):
            return "\(project) checksum changed after archive verification."
        case .sourceChanged(let project):
            return "\(project) changed after archiving started, so the project was kept. Archive it again."
        case .sourceRemovalFailed(let url):
            return "Verified archive exists, but the source could not be removed: \(url.path)"
        }
    }
}
