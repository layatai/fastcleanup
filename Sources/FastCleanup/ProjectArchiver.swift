import CryptoKit
import Foundation

struct ProjectArchiver: Sendable {
    private let tarURL: URL
    private let zstdURL: URL?
    private var fileManager: FileManager { .default }

    init(
        tarURL: URL = URL(fileURLWithPath: "/usr/bin/tar"),
        zstdURL: URL? = CommandRunner.resolve("zstd")
    ) {
        self.tarURL = tarURL
        self.zstdURL = zstdURL
    }

    var isAvailable: Bool { zstdURL != nil }

    func prepareSession(
        destinationRoot: URL,
        projects: [ProjectArchiveCandidate],
        now: Date = Date()
    ) throws -> ProjectArchiveSession {
        guard let zstdURL, fileManager.isExecutableFile(atPath: zstdURL.path) else {
            throw ProjectArchiveError.zstdUnavailable
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: destinationRoot.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              fileManager.isWritableFile(atPath: destinationRoot.path) else {
            throw ProjectArchiveError.destinationUnavailable(destinationRoot)
        }

        let destinationPath = destinationRoot.standardizedFileURL.path
        for project in projects {
            let sourcePath = project.url.standardizedFileURL.path
            if destinationPath == sourcePath || destinationPath.hasPrefix(sourcePath + "/") {
                throw ProjectArchiveError.unsafeDestination(destinationRoot)
            }
        }

        let required = projects.reduce(Int64(0)) { $0 + $1.size }
        if let available = availableCapacity(at: destinationRoot),
           available < required {
            throw ProjectArchiveError.destinationTooSmall(
                required: required,
                available: available
            )
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let parent = destinationRoot.appending(
            path: "project-archives",
            directoryHint: .isDirectory
        )
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)

        var directory = parent.appending(
            path: formatter.string(from: now),
            directoryHint: .isDirectory
        )
        if fileManager.fileExists(atPath: directory.path) {
            directory = parent.appending(
                path: "\(formatter.string(from: now))-\(UUID().uuidString.prefix(8))",
                directoryHint: .isDirectory
            )
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
        return ProjectArchiveSession(directory: directory, startedAt: now)
    }

    func archive(
        _ candidate: ProjectArchiveCandidate,
        in session: ProjectArchiveSession
    ) throws -> ProjectArchiveRecord {
        guard let zstdURL else { throw ProjectArchiveError.zstdUnavailable }
        let source = candidate.url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              !isSymbolicLink(source) else {
            throw ProjectArchiveError.invalidSource(source)
        }

        let sessionPath = session.directory.standardizedFileURL.path
        if sessionPath == source.path || sessionPath.hasPrefix(source.path + "/") {
            throw ProjectArchiveError.unsafeDestination(session.directory)
        }

        let finalURL = session.directory.appending(path: "\(candidate.name).tar.zst")
        let partialURL = session.directory.appending(path: "\(candidate.name).tar.zst.partial")
        guard !fileManager.fileExists(atPath: finalURL.path),
              !fileManager.fileExists(atPath: partialURL.path) else {
            throw ProjectArchiveError.outputExists(finalURL)
        }

        let fingerprint = try sourceFingerprint(of: source)
        let sourceEntries = entryCount(at: source)
        var succeeded = false
        defer {
            if !succeeded {
                try? fileManager.removeItem(at: partialURL)
                try? fileManager.removeItem(at: finalURL)
            }
        }

        try createArchive(
            source: source,
            partialURL: partialURL,
            zstdURL: zstdURL
        )
        try verifyZstd(partialURL, zstdURL: zstdURL)
        let archiveEntries = try archiveEntryCount(partialURL, zstdURL: zstdURL)
        guard archiveEntries == sourceEntries else {
            throw ProjectArchiveError.entryCountMismatch(
                project: candidate.name,
                source: sourceEntries,
                archive: archiveEntries
            )
        }

        guard try sourceFingerprint(of: source) == fingerprint else {
            throw ProjectArchiveError.sourceChanged(candidate.name)
        }

        try fileManager.moveItem(at: partialURL, to: finalURL)
        let hash = try sha256(of: finalURL)
        let archiveSize = Int64(
            (try? finalURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        )
        removeAppleDoubleSidecar(for: finalURL)
        succeeded = true
        return ProjectArchiveRecord(
            candidate: candidate,
            archiveURL: finalURL,
            archiveSize: archiveSize,
            entryCount: sourceEntries,
            sha256: hash,
            sourceFingerprint: fingerprint,
            sourceDisposition: .preserved
        )
    }

    func removeVerifiedSource(
        for record: ProjectArchiveRecord,
        useTrash: Bool
    ) throws -> ProjectArchiveRecord {
        guard let zstdURL else { throw ProjectArchiveError.zstdUnavailable }
        try verifyZstd(record.archiveURL, zstdURL: zstdURL)
        guard try sha256(of: record.archiveURL) == record.sha256 else {
            throw ProjectArchiveError.checksumMismatch(record.candidate.name)
        }
        let archiveEntries = try archiveEntryCount(record.archiveURL, zstdURL: zstdURL)
        guard archiveEntries == record.entryCount else {
            throw ProjectArchiveError.entryCountMismatch(
                project: record.candidate.name,
                source: record.entryCount,
                archive: archiveEntries
            )
        }

        // Last, right before removal: a long batch leaves time to edit a project already archived.
        guard try sourceFingerprint(of: record.candidate.url) == record.sourceFingerprint else {
            throw ProjectArchiveError.sourceChanged(record.candidate.name)
        }

        if useTrash {
            try fileManager.trashItem(at: record.candidate.url, resultingItemURL: nil)
        } else {
            try fileManager.removeItem(at: record.candidate.url)
        }
        guard !fileManager.fileExists(atPath: record.candidate.url.path) else {
            throw ProjectArchiveError.sourceRemovalFailed(record.candidate.url)
        }

        var updated = record
        updated.sourceDisposition = useTrash ? .movedToTrash : .deleted
        return updated
    }

    func writeReports(
        session: ProjectArchiveSession,
        records: [ProjectArchiveRecord],
        failures: [ProjectArchiveFailure],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        completedAt: Date = Date()
    ) throws -> ProjectArchiveReportURLs {
        let checksumURL = session.directory.appending(path: "SHA256SUMS")
        let sessionReportURL = session.directory.appending(path: "archive-report.md")
        let checksumText = records
            .map { "\($0.sha256)  \($0.archiveURL.lastPathComponent)" }
            .joined(separator: "\n") + (records.isEmpty ? "" : "\n")
        try checksumText.write(to: checksumURL, atomically: true, encoding: .utf8)

        let reportText = report(
            session: session,
            records: records,
            failures: failures,
            completedAt: completedAt
        )
        try reportText.write(to: sessionReportURL, atomically: true, encoding: .utf8)

        let homeReportURL = homeDirectory.appending(
            path: "FastCleanup-archive-report-\(session.directory.lastPathComponent).md"
        )
        try reportText.write(to: homeReportURL, atomically: true, encoding: .utf8)

        removeAppleDoubleSidecar(for: checksumURL)
        removeAppleDoubleSidecar(for: sessionReportURL)
        removeAppleDoubleSidecar(for: homeReportURL)
        return ProjectArchiveReportURLs(
            checksumManifest: checksumURL,
            sessionReport: sessionReportURL,
            homeReport: homeReportURL
        )
    }

    private func createArchive(source: URL, partialURL: URL, zstdURL: URL) throws {
        let tar = Process()
        tar.executableURL = tarURL
        tar.arguments = [
            "-C", source.deletingLastPathComponent().path,
            "-cf", "-", source.lastPathComponent,
        ]
        let zstd = Process()
        zstd.executableURL = zstdURL
        zstd.arguments = ["-T0", "-3", "--no-progress", "-o", partialURL.path]
        let stream = Pipe()
        tar.standardOutput = stream
        tar.standardError = FileHandle.nullDevice
        zstd.standardInput = stream
        zstd.standardOutput = FileHandle.nullDevice
        zstd.standardError = FileHandle.nullDevice

        do {
            try zstd.run()
            try tar.run()
            try? stream.fileHandleForReading.close()
            try? stream.fileHandleForWriting.close()
            tar.waitUntilExit()
            zstd.waitUntilExit()
        } catch {
            if tar.isRunning { tar.terminate() }
            if zstd.isRunning { zstd.terminate() }
            throw ProjectArchiveError.commandFailed("tar | zstd")
        }
        guard tar.terminationStatus == 0, zstd.terminationStatus == 0 else {
            throw ProjectArchiveError.commandFailed("tar | zstd")
        }
    }

    private func verifyZstd(_ archive: URL, zstdURL: URL) throws {
        try run(zstdURL, ["-t", archive.path], display: "zstd -t")
    }

    private func archiveEntryCount(_ archive: URL, zstdURL: URL) throws -> Int {
        let decompress = Process()
        decompress.executableURL = zstdURL
        decompress.arguments = ["-dc", archive.path]
        decompress.standardError = FileHandle.nullDevice

        let tar = Process()
        tar.executableURL = tarURL
        tar.arguments = ["-tf", "-"]
        tar.standardError = FileHandle.nullDevice

        let wc = Process()
        wc.executableURL = URL(fileURLWithPath: "/usr/bin/wc")
        wc.arguments = ["-l"]
        wc.standardError = FileHandle.nullDevice

        let archiveStream = Pipe()
        let listingStream = Pipe()
        let countStream = Pipe()
        decompress.standardOutput = archiveStream
        tar.standardInput = archiveStream
        tar.standardOutput = listingStream
        wc.standardInput = listingStream
        wc.standardOutput = countStream

        do {
            try wc.run()
            try tar.run()
            try decompress.run()
            try? archiveStream.fileHandleForReading.close()
            try? archiveStream.fileHandleForWriting.close()
            try? listingStream.fileHandleForReading.close()
            try? listingStream.fileHandleForWriting.close()
            try? countStream.fileHandleForWriting.close()
            let data = countStream.fileHandleForReading.readDataToEndOfFile()
            decompress.waitUntilExit()
            tar.waitUntilExit()
            wc.waitUntilExit()
            guard decompress.terminationStatus == 0,
                  tar.terminationStatus == 0,
                  wc.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8),
                  let count = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw ProjectArchiveError.commandFailed("zstd -dc | tar -tf | wc -l")
            }
            return count
        } catch let error as ProjectArchiveError {
            throw error
        } catch {
            if decompress.isRunning { decompress.terminate() }
            if tar.isRunning { tar.terminate() }
            if wc.isRunning { wc.terminate() }
            throw ProjectArchiveError.commandFailed("zstd -dc | tar -tf | wc -l")
        }
    }

    private func run(_ executable: URL, _ arguments: [String], display: String) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw ProjectArchiveError.commandFailed(display)
        }
        guard process.terminationStatus == 0 else {
            throw ProjectArchiveError.commandFailed(display)
        }
    }

    private func entryCount(at root: URL) -> Int {
        guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: nil)
        else { return 1 }
        var count = 1
        while enumerator.nextObject() != nil { count += 1 }
        return count
    }

    /// Hashes the path, type, size and change times of everything in the project. The status
    /// change time can't be set back, so it also catches edits that restore the modified date.
    private func sourceFingerprint(of root: URL) throws -> String {
        guard let enumerator = fileManager.enumerator(atPath: root.path) else {
            throw ProjectArchiveError.invalidSource(root)
        }
        var lines: [String] = []
        for path in [""] + enumerator.compactMap({ $0 as? String }) {
            var info = stat()
            guard lstat(path.isEmpty ? root.path : root.path + "/" + path, &info) == 0 else {
                throw ProjectArchiveError.sourceChanged(root.lastPathComponent)
            }
            let (modified, changed) = (info.st_mtimespec, info.st_ctimespec)
            lines.append("\(path)\0\(info.st_mode) \(info.st_ino) \(info.st_size) "
                + "\(modified.tv_sec).\(modified.tv_nsec) \(changed.tv_sec).\(changed.tv_nsec)")
        }
        var hash = SHA256()
        for line in lines.sorted() { hash.update(data: Data((line + "\0").utf8)) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private func availableCapacity(at url: URL) -> Int64? {
        let values = try? url.resourceValues(
            forKeys: [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey,
            ]
        )
        if let important = values?.volumeAvailableCapacityForImportantUsage,
           important > 0 {
            return Int64(important)
        }
        if let available = values?.volumeAvailableCapacity,
           available > 0 {
            return Int64(available)
        }
        let attributes = try? fileManager.attributesOfFileSystem(forPath: url.path)
        let filesystemFree = (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
        return filesystemFree.flatMap { $0 > 0 ? $0 : nil }
    }

    private func removeAppleDoubleSidecar(for url: URL) {
        let sidecar = url.deletingLastPathComponent()
            .appending(path: "._\(url.lastPathComponent)")
        try? fileManager.removeItem(at: sidecar)
    }

    private func report(
        session: ProjectArchiveSession,
        records: [ProjectArchiveRecord],
        failures: [ProjectArchiveFailure],
        completedAt: Date
    ) -> String {
        let date = ISO8601DateFormatter()
        let sourceBytes = records.reduce(Int64(0)) { $0 + $1.candidate.size }
        let archiveBytes = records.reduce(Int64(0)) { $0 + $1.archiveSize }
        var lines = [
            "# FastCleanup Project Archive Report",
            "",
            "- Started: \(date.string(from: session.startedAt))",
            "- Completed: \(date.string(from: completedAt))",
            "- Archive directory: `\(session.directory.path)`",
            "- Verified archives: \(records.count)",
            "- Failures: \(failures.count)",
            "- Source size: \(Format.bytes(sourceBytes))",
            "- Archive size: \(Format.bytes(archiveBytes))",
            "",
            "## Verified archives",
            "",
            "| Project | Source | Archive | Entries | SHA-256 | Source |",
            "|---|---:|---:|---:|---|---|",
        ]
        lines += records.map {
            "| \($0.candidate.name) | \(Format.bytes($0.candidate.size)) | "
                + "\(Format.bytes($0.archiveSize)) | \($0.entryCount) | `\($0.sha256)` | "
                + "\($0.sourceDisposition.rawValue) |"
        }
        if !failures.isEmpty {
            lines += ["", "## Failures", ""]
            lines += failures.map { "- **\($0.projectName)**: \($0.message)" }
        }
        lines += [
            "",
            "## Verification",
            "",
            "Every listed archive passed `zstd -t`, a full tar entry-count comparison, "
                + "and SHA-256 calculation. Source removal, when requested, ran only after "
                + "all selected projects were archived successfully and the initial report "
                + "and checksum manifest were written, and only for projects that hadn't changed "
                + "since they were archived.",
            "",
        ]
        return lines.joined(separator: "\n")
    }
}
