import Foundation
import Darwin

enum CategoryCatalog {
    static func all(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        temporaryRoot: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
        sharedTemporaryRoot: URL = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
    ) -> [CategoryDefinition] {
        func h(_ p: String) -> URL { home.appending(path: p, directoryHint: .isDirectory) }

        let xcodeRoots = [
            h("Library/Developer/Xcode/iOS DeviceSupport"),
            h("Library/Developer/Xcode/watchOS DeviceSupport"),
            h("Library/Developer/Xcode/tvOS DeviceSupport"),
            h("Library/Developer/Xcode/Archives"),
            h("Library/Developer/CoreSimulator/Caches"),
            h("Library/Developer/CoreSimulator/Devices"),
        ]
        let pkgRoots = [
            h("Library/pnpm/store"), h(".npm/_cacache"), h(".pnpm-store"),
            h(".gradle/caches"), h(".cargo/registry"), h(".m2/repository"),
            h("Library/Caches/Yarn"), h("Library/Caches/org.swift.swiftpm"),
            h("Library/Caches/pnpm"), h("Library/Caches/CocoaPods"),
            h("Library/Caches/node-gyp"), h("Library/Caches/pip"),
            h("Library/Caches/helm"), h(".cache/puppeteer"),
            h(".cache/opencode"), h(".cache/uv"), h(".cache/node"),
            h(".cache/prisma"), h(".cache/chrome-devtools-mcp"),
        ]
        let validatedCacheNames = [
            "io.rancherdesktop.app.ShipIt", "rancher-desktop-updater",
            "com.postmanlabs.mac.ShipIt", "antigravity-updater",
            "@zcodedesktop-updater", "electron", "com.apple.python",
            "Sparkle_generate_appcast", "next-swc",
            "copilot-desktop-gh-2.94.0", "typescript",
        ]
        let validatedCacheRoots = validatedCacheNames.map {
            h("Library/Caches/\($0)")
        }
        let packageCacheNames = [
            "Yarn", "org.swift.swiftpm", "pnpm", "CocoaPods",
            "node-gyp", "pip", "helm",
        ]
        let appCacheExclusions = packageCacheNames + validatedCacheNames + ["Homebrew"]
        let appSupport = h("Library/Application Support")
        let containers = h("Library/Containers")
        let codexWorkspaces = h("Documents/Codex")
        // VS Code-family editors keep a stale `state.vscdb.backup` snapshot next to the
        // live `state.vscdb` in globalStorage — frequently multiple GB, safe to delete
        // (the editor recreates it). The live `state.vscdb` itself is left untouched.
        let editorStateRoots = ["Cursor", "Code", "Code - Insiders", "VSCodium", "Trae", "Windsurf"]
            .map { appSupport.appending(path: "\($0)/User/globalStorage", directoryHint: .isDirectory) }
        let electronCacheNames = ["Cache", "Caches", "Code Cache", "GPUCache", "CachedData",
            "Service Worker", "Crashpad", "CachedExtensionVSIXs", "DawnCache",
            "DawnGraphiteCache", "ShaderCache", "GrShaderCache", "Cache_Data",
            "Component Crx Cache", "blob_storage"]
        let aiModelRoots = [
            appSupport.appending(path: "nomic.ai/GPT4All", directoryHint: .isDirectory),
            h(".ollama/models"),
            appSupport.appending(path: "lm-studio/models", directoryHint: .isDirectory),
            h(".cache/lm-studio"),
            h(".cache/huggingface"),
        ]
        let messagingRoots = [
            appSupport.appending(path: "ZaloData", directoryHint: .isDirectory),
            appSupport.appending(path: "Telegram Desktop", directoryHint: .isDirectory),
            appSupport.appending(path: "Slack/Cache", directoryHint: .isDirectory),
            appSupport.appending(path: "Slack/Service Worker", directoryHint: .isDirectory),
        ]
        let vmRoots = [
            appSupport.appending(path: "Claude/vm_bundles", directoryHint: .isDirectory),
            appSupport.appending(path: "rancher-desktop/lima", directoryHint: .isDirectory),
            containers.appending(path: "com.docker.docker/Data/vms", directoryHint: .isDirectory),
            containers.appending(path: "com.docker.docker/Data/log", directoryHint: .isDirectory),
        ]

        var defs: [CategoryDefinition] = [
            .init(id: "app-caches", title: "Application Caches",
                  subtitle: "~/Library/Caches — quit active apps first", systemImage: "shippingbox.fill",
                  tintHex: "3B82F6", safety: .caution, roots: [h("Library/Caches")],
                  strategy: .childrenExcluding(appCacheExclusions)),
            .init(id: "validated-caches", title: "Validated Regenerable Caches",
                  subtitle: "Updater and tool caches proven safe in a real cleanup",
                  systemImage: "checkmark.shield.fill", tintHex: "0D9488", safety: .safe,
                  roots: validatedCacheRoots, strategy: .paths),
            .init(id: "xcode-derived", title: "Xcode DerivedData",
                  subtitle: "Build intermediates & indexes", systemImage: "hammer.fill",
                  tintHex: "8B5CF6", safety: .safe,
                  roots: [h("Library/Developer/Xcode/DerivedData")], strategy: .children),
            .init(id: "xcode-support", title: "Xcode Device Support",
                  subtitle: "Device support, archives, simulator devices — resets simulator state", systemImage: "iphone",
                  tintHex: "A855F7", safety: .caution, roots: xcodeRoots, strategy: .children),
            .init(id: "node-modules", title: "node_modules",
                  subtitle: "Reinstall with your package manager", systemImage: "cube.box.fill",
                  tintHex: "22C55E", safety: .safe, roots: [home],
                  strategy: .projectDirectories(["node_modules"])),
            .init(id: "build-artifacts", title: "Build Artifacts",
                  subtitle: "dist, .next, target, .turbo, __pycache__, .pytest_cache",
                  systemImage: "wrench.and.screwdriver.fill",
                  tintHex: "10B981", safety: .safe, roots: [home],
                  strategy: .projectDirectories([
                    "target", ".next", "dist", ".turbo", ".parcel-cache", ".svelte-kit", "coverage",
                    "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox",
                  ])),
            .init(id: "python-envs", title: "Python Environments",
                  subtitle: "Virtualenvs (.venv, venv) — recreate with your tool",
                  systemImage: "cube.transparent", tintHex: "EAB308", safety: .caution,
                  roots: [home], strategy: .namedDirectories([".venv", "venv"])),
            .init(id: "saved-app-state", title: "Saved Application State",
                  subtitle: "~/Library/Saved Application State — window/restore state",
                  systemImage: "macwindow.on.rectangle", tintHex: "0891B2", safety: .safe,
                  roots: [h("Library/Saved Application State")], strategy: .children),
            .init(id: "pkg-stores", title: "Package Manager Stores",
                  subtitle: "Cache/store data only — pnpm tools, Codex and Claude runtimes stay protected",
                  systemImage: "archivebox.fill",
                  tintHex: "14B8A6", safety: .safe, roots: pkgRoots,
                  strategy: .paths),
            .init(id: "terraform-workdirs", title: "Terraform Work Directories",
                  subtitle: "Generated .terraform providers — review active workspaces first",
                  systemImage: "shippingbox.and.arrow.backward.fill",
                  tintHex: "7C3AED", safety: .caution,
                  roots: [h("projects"), h("Documents"), h("Desktop")],
                  strategy: .namedDirectories([".terraform"])),
            .init(id: "editor-state-backups", title: "Editor State Backups",
                  subtitle: "Stale *.vscdb.backup in Cursor / VS Code — live DB untouched",
                  systemImage: "externaldrive.badge.xmark", tintHex: "6366F1", safety: .safe,
                  roots: editorStateRoots, strategy: .namedFiles(suffixes: [".vscdb.backup"])),
            .init(id: "app-data-caches", title: "App Data Caches",
                  subtitle: "Cursor, Claude, VS Code, Electron — cache only; review first",
                  systemImage: "app.badge.fill", tintHex: "0EA5E9", safety: .caution,
                  roots: [appSupport, containers],
                  strategy: .cacheDirectories(electronCacheNames)),
            .init(id: "ai-models", title: "Local AI Models",
                  subtitle: "GPT4All, Ollama, LM Studio — clear if unused",
                  systemImage: "brain.head.profile", tintHex: "D946EF", safety: .caution,
                  roots: aiModelRoots, strategy: .paths),
            .init(id: "messaging-caches", title: "Messaging Caches",
                  subtitle: "Zalo, Telegram, Slack media — review first",
                  systemImage: "message.fill", tintHex: "06B6D4", safety: .caution,
                  roots: messagingRoots, strategy: .children),
            .init(id: "container-vms", title: "Container VM Disks",
                  subtitle: "Claude, Docker / Rancher VMs — quit app first; re-download/reset required",
                  systemImage: "shippingbox.circle.fill", tintHex: "F43F5E", safety: .caution,
                  roots: vmRoots, strategy: .paths),
            .init(id: "git-repos", title: "Git Repositories",
                  subtitle: "git gc repacks history — keeps every commit",
                  systemImage: "arrow.triangle.branch", tintHex: "64748B", safety: .safe,
                  roots: [h("projects")], strategy: .gitRepositories(minBytes: 200 * 1024 * 1024),
                  action: .gitCompact),
            .init(id: "git-worktrees", title: "Unused Git Worktrees",
                  subtitle: "Merged, clean and idle for a day — branches are kept",
                  systemImage: "arrow.triangle.merge", tintHex: "8B5CF6", safety: .caution,
                  roots: [h("projects")], strategy: .gitWorktrees(home: home), action: .removeWorktree),
            .init(id: "trash", title: "Trash", subtitle: "~/.Trash", systemImage: "trash.fill",
                  tintHex: "EF4444", safety: .safe, roots: [h(".Trash")], strategy: .children),
            .init(id: "logs", title: "Stale Logs",
                  subtitle: "~/Library/Logs files older than 7 days",
                  systemImage: "doc.text.fill", tintHex: "F59E0B", safety: .safe,
                  roots: [h("Library/Logs")], strategy: .oldFiles(olderThanDays: 7)),
            .init(id: "codex-artifacts", title: "Codex Temporary Artifacts",
                  subtitle: "Stale Codex temp files and Git-ignored workspace builds",
                  systemImage: "sparkles.rectangle.stack.fill", tintHex: "10A37F", safety: .safe,
                  roots: [codexWorkspaces, temporaryRoot],
                  strategy: .codexArtifacts(
                    workspacesRoot: codexWorkspaces,
                    temporaryRoot: temporaryRoot,
                    olderThanDays: 1
                  )),
            .init(id: "system-temp-artifacts", title: "Stale System Temporary Files",
                  subtitle: "Your inactive /private/tmp entries older than 24 hours",
                  systemImage: "clock.badge.checkmark.fill", tintHex: "64748B", safety: .safe,
                  roots: [sharedTemporaryRoot],
                  strategy: .systemTemporaryArtifacts(
                    root: sharedTemporaryRoot,
                    ownerID: getuid(),
                    olderThanHours: 24
                  )),
            .init(id: "tmp-files", title: "Temporary Files",
                  subtitle: "$TMPDIR — session temp files, recreated automatically",
                  systemImage: "hourglass", tintHex: "94A3B8", safety: .safe,
                  roots: [temporaryRoot],
                  strategy: .childrenExcludingPrefixes([".com.openai.codex."])),
            .init(id: "old-screenshots", title: "Old Screenshots",
                  subtitle: "Desktop screenshots older than 14 days", systemImage: "camera.viewfinder",
                  tintHex: "0EA5E9", safety: .safe, roots: [h("Desktop")],
                  strategy: .oldNamedFiles(containing: ["Screenshot", "Screen Shot"], olderThanDays: 14)),
            .init(id: "old-downloads", title: "Old Downloads",
                  subtitle: "Not modified in 90+ days", systemImage: "arrow.down.circle.fill",
                  tintHex: "F97316", safety: .caution, roots: [h("Downloads")],
                  strategy: .oldFiles(olderThanDays: 90)),
            .init(id: "large-files", title: "Large Files",
                  subtitle: "Files over 500 MB", systemImage: "doc.fill",
                  tintHex: "EC4899", safety: .caution,
                  roots: [h("Desktop"), h("Documents"), h("Movies")],
                  strategy: .largeFiles(minBytes: 500 * 1024 * 1024)),
        ]

        // ---- Command-based cleanups (new capability) ----------------------------
        // Each is gated on the tool being installed and is opt-in (commands are never
        // auto-selected). They reclaim space by running an external tool rather than
        // trashing files; some have no cheap size estimate (sizingRoots empty).
        func command(_ id: String, _ title: String, _ subtitle: String,
                     image: String, tint: String, safety: Safety,
                     exe: String, args: [String], sizingRoots: [URL] = []) -> CategoryDefinition {
            .init(id: id, title: title, subtitle: subtitle, systemImage: image,
                  tintHex: tint, safety: safety, roots: sizingRoots,
                  strategy: .command(sizingRoots: sizingRoots),
                  action: .command(ShellCommand(executable: exe, arguments: args)))
        }

        if CommandRunner.hasBinary("brew") {
            defs.append(command("brew-cleanup", "Homebrew cleanup",
                                "brew cleanup -s — stale downloads & old versions",
                                image: "mug.fill", tint: "F59E0B", safety: .safe,
                                exe: "brew", args: ["cleanup", "-s"],
                                sizingRoots: [h("Library/Caches/Homebrew")]))
            defs.append(command("brew-autoremove", "Homebrew autoremove",
                                "brew autoremove — unused dependency formulae",
                                image: "mug", tint: "F59E0B", safety: .caution,
                                exe: "brew", args: ["autoremove"]))
        }
        if CommandRunner.hasBinary("docker") {
            let docker: [(String, String, String, [String])] = [
                ("docker-system-prune", "Docker system prune",
                 "docker system prune -f — unused data & build cache", ["system", "prune", "-f"]),
                ("docker-builder-prune", "Docker builder prune",
                 "docker builder prune -f — build cache", ["builder", "prune", "-f"]),
                ("docker-image-prune", "Docker image prune",
                 "docker image prune -f — dangling images", ["image", "prune", "-f"]),
                ("docker-container-prune", "Docker container prune",
                 "docker container prune -f — stopped containers", ["container", "prune", "-f"]),
                ("docker-volume-prune", "Docker volume prune (DESTRUCTIVE)",
                 "docker volume prune -f — may delete database data", ["volume", "prune", "-f"]),
            ]
            for (id, title, subtitle, args) in docker {
                defs.append(command(id, title, subtitle, image: "shippingbox.fill",
                                    tint: "2496ED", safety: .caution, exe: "docker", args: args))
            }
        }
        if CommandRunner.hasBinary("pnpm") {
            defs.append(command("pnpm-store-prune", "pnpm store prune",
                                "pnpm store prune — remove unreferenced packages",
                                image: "archivebox.fill", tint: "F69220", safety: .safe,
                                exe: "pnpm", args: ["store", "prune"],
                                sizingRoots: [h("Library/pnpm/store"), h(".pnpm-store")]))
        }

        // ---- Non-destructive node_modules optimization (APFS clone dedupe) -------
        if CommandRunner.hasBinary("fclones") && CommandRunner.isAPFS(home) {
            defs.append(.init(
                id: "node-modules-dedupe", title: "Optimize node_modules (dedupe)",
                subtitle: "Share identical files via APFS clones — projects keep working",
                systemImage: "square.on.square.dashed", tintHex: "16A34A", safety: .safe,
                roots: [home], strategy: .command(sizingRoots: []),
                action: .dedupeNodeModules))
        }

        let fm = FileManager.default
        return defs.filter { d in
            switch d.action {
            // Command/dedupe categories are gated by hasBinary above and may have no
            // existing backing path — keep them regardless of the roots check.
            case .command, .dedupeNodeModules: return true
            default: return d.roots.contains { fm.fileExists(atPath: $0.path) }
            }
        }
    }
}
