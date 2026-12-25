import Foundation

/// Every folder and file this user's processes have open (or are working in), taken once per
/// scan. Holds all ancestors, so asking about a folder is one lookup.
struct OpenPathSnapshot: Sendable {
    private var paths = Set<String>()

    init(open: some Sequence<String>) {
        for path in open {
            var path = Self.withoutPrivate(path[...])
            // Stop at the first known ancestor: the rest were added with it.
            while path.count > 1, paths.insert(String(path)).inserted, let slash = path.lastIndex(of: "/") {
                path = path[..<slash]
            }
        }
    }

    func contains(_ url: URL) -> Bool {
        paths.contains(String(Self.withoutPrivate(url.standardizedFileURL.path[...])))
    }

    /// lsof reports /private/var and /private/tmp; Foundation shortens them to /var and /tmp.
    private static func withoutPrivate(_ path: Substring) -> Substring {
        path.hasPrefix("/private/") ? path.dropFirst("/private".count) : path
    }

    /// Nil when lsof fails: callers must treat that as "unknown", not "nothing is open".
    static func current() -> OpenPathSnapshot? {
        OpenFileInspector.allOpenPaths().map(OpenPathSnapshot.init(open:))
    }
}

/// Resolves open files without mutating them. Direct files are checked in batches;
/// directory candidates are checked recursively so active build intermediates protect
/// their containing artifact directory.
enum OpenFileInspector {
    private static let batchSize = 100

    static func openPaths(in candidates: [URL]) -> Set<String> {
        var files: [URL] = []
        var directories: [URL] = []
        for candidate in candidates {
            let isDirectory = (try? candidate.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory
            if isDirectory == true { directories.append(candidate) }
            else { files.append(candidate) }
        }

        var paths = Set<String>()
        for start in stride(from: 0, to: files.count, by: batchSize) {
            let end = min(start + batchSize, files.count)
            guard let open = run(arguments: ["-Fn", "--"] + files[start..<end].map(\.path)) else {
                return Set(candidates.map { $0.standardizedFileURL.path })
            }
            paths.formUnion(open)
        }
        for directory in directories {
            guard let open = run(arguments: ["-Fn", "+D", directory.path]) else {
                return Set(candidates.map { $0.standardizedFileURL.path })
            }
            paths.formUnion(open)
        }
        return paths
    }

    /// Files and working directories of all of this user's processes except this app,
    /// which opens folders itself while scanning.
    static func allOpenPaths() -> [String]? {
        guard let text = output(arguments: ["-nP", "-w", "-a", "-u", "\(getuid())", "-p", "^\(getpid())", "-Fn"])
        else { return nil }
        let paths = text.split(separator: "\n").filter { $0.hasPrefix("n/") }.map { String($0.dropFirst()) }
        return paths.isEmpty ? nil : paths
    }

    private static func run(arguments: [String]) -> Set<String>? {
        output(arguments: arguments).map { text in
            Set(text.split(separator: "\n").compactMap { line in
                guard line.first == "n" else { return nil }
                return URL(fileURLWithPath: String(line.dropFirst())).standardizedFileURL.path
            })
        }
    }

    private static func output(arguments: [String]) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
