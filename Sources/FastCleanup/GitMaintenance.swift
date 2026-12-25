import Foundation

/// Runs `git gc` to repack a repository's history. This reclaims space inside
/// `.git` (loose objects, stale packs, reflog) without losing any commits.
enum GitMaintenance {
    /// Runs a read-only Git query. It takes no locks and never starts a repository's
    /// fsmonitor hook. Nil when Git can't be launched.
    static func query(_ arguments: [String], in repo: URL, input: String? = nil) -> CommandRunner.Output? {
        let options = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-C", repo.path]
        return try? CommandRunner.capture(URL(fileURLWithPath: "/usr/bin/git"), options + arguments, input: input)
    }

    /// The subset of `paths` that Git ignores. Empty when `repo` isn't a repository.
    static func ignored(_ paths: [String], in repo: URL) -> Set<String> {
        guard let output = query(["check-ignore", "-z", "--stdin"], in: repo,
                                 input: paths.map { $0 + "\0" }.joined()), output.ok else { return [] }
        return Set(output.stdout.split(separator: "\0").map(String.init))
    }

    /// A checkout's Git directory, following the `gitdir:` file that worktrees and submodules use.
    static func gitDirectory(of checkout: URL) -> URL? {
        let dotGit = checkout.appending(path: ".git")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue { return dotGit }
        guard let text = try? String(contentsOf: dotGit, encoding: .utf8), text.hasPrefix("gitdir: ") else { return nil }
        let path = text.dropFirst("gitdir: ".count).trimmingCharacters(in: .newlines)
        return URL(fileURLWithPath: path, relativeTo: checkout).standardizedFileURL
    }

    static func gc(at repo: URL) {
        let git = URL(fileURLWithPath: "/usr/bin/git")
        guard FileManager.default.isExecutableFile(atPath: git.path) else { return }
        let p = Process()
        p.executableURL = git
        p.arguments = ["-C", repo.path, "gc", "--prune=now", "--quiet"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            // git unavailable or repo locked — skip silently
        }
    }
}
