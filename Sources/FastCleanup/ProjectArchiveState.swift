import AppKit
import Foundation

@MainActor
final class ProjectArchiveState: ObservableObject {
    struct Progress {
        var total = 0
        var completed = 0
        var current: String?
        var fraction: Double { total > 0 ? Double(completed) / Double(total) : 0 }
    }

    @Published var candidates: [ProjectArchiveCandidate] = []
    @Published var selected = Set<ProjectArchiveCandidate.ID>()
    @Published var olderThanDays: Int =
        UserDefaults.standard.object(forKey: "archiveOlderThanDays") as? Int ?? 180 {
        didSet { UserDefaults.standard.set(olderThanDays, forKey: "archiveOlderThanDays") }
    }
    @Published var destinationURL: URL?
    @Published var removeAfterVerification = false
    @Published var isScanning = false
    @Published var isArchiving = false
    @Published var progress = Progress()
    @Published var statusMessage: String?
    @Published var lastReportURL: URL?
    @Published var lastArchiveDirectory: URL?

    private let scanner: ProjectArchiveScanner
    private let archiver: ProjectArchiver
    private let projectsRoot: URL
    private var scanTask: Task<Void, Never>?

    init(
        projectsRoot: URL = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "projects", directoryHint: .isDirectory),
        scanner: ProjectArchiveScanner = ProjectArchiveScanner(),
        archiver: ProjectArchiver = ProjectArchiver()
    ) {
        self.projectsRoot = projectsRoot
        self.scanner = scanner
        self.archiver = archiver
        let datamac = URL(fileURLWithPath: "/Volumes/DATAMAC", isDirectory: true)
        if FileManager.default.fileExists(atPath: datamac.path) {
            destinationURL = datamac
        }
    }

    var selectedCandidates: [ProjectArchiveCandidate] {
        candidates.filter { selected.contains($0.id) }
    }

    var selectedSize: Int64 {
        selectedCandidates.reduce(Int64(0)) { $0 + $1.size }
    }

    var canArchive: Bool {
        !isScanning && !isArchiving && !selected.isEmpty
            && destinationURL != nil && archiver.isAvailable
    }

    var archiveToolMessage: String? {
        archiver.isAvailable ? nil : "zstd is required. Install it with: brew install zstd"
    }

    func scan() {
        guard !isScanning, !isArchiving else { return }
        scanTask?.cancel()
        isScanning = true
        statusMessage = nil
        candidates = []
        selected = []
        let scanner = self.scanner
        let projectsRoot = self.projectsRoot
        let olderThanDays = self.olderThanDays
        scanTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                scanner.scan(projectsRoot: projectsRoot, olderThanDays: olderThanDays)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.candidates = found
            self.isScanning = false
            self.statusMessage = found.isEmpty
                ? "No projects inactive for \(olderThanDays)+ days"
                : "Found \(found.count) inactive project\(found.count == 1 ? "" : "s")"
        }
    }

    func chooseDestination() {
        guard !isArchiving else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose Archive Destination"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = destinationURL
        if panel.runModal() == .OK {
            destinationURL = panel.url
        }
    }

    func toggle(_ id: ProjectArchiveCandidate.ID) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    func selectAll() {
        selected = Set(candidates.map(\.id))
    }

    func clearSelection() {
        selected = []
    }

    func archiveSelected(useTrash: Bool) {
        guard canArchive,
              let destinationURL else { return }
        let projects = selectedCandidates
        let shouldRemoveSources = removeAfterVerification
        let archiver = self.archiver
        isArchiving = true
        progress = Progress(total: projects.count, completed: 0, current: nil)
        statusMessage = "Preparing archive session…"
        lastReportURL = nil
        lastArchiveDirectory = nil

        Task { [weak self] in
            guard let self else { return }
            do {
                let session = try await Task.detached(priority: .userInitiated) {
                    try archiver.prepareSession(
                        destinationRoot: destinationURL,
                        projects: projects
                    )
                }.value
                self.lastArchiveDirectory = session.directory

                var records: [ProjectArchiveRecord] = []
                var failures: [ProjectArchiveFailure] = []
                for project in projects {
                    self.progress.current = project.name
                    self.statusMessage = "Archiving \(project.name)…"
                    do {
                        let record = try await Task.detached(priority: .userInitiated) {
                            try archiver.archive(project, in: session)
                        }.value
                        records.append(record)
                    } catch {
                        failures.append(ProjectArchiveFailure(
                            projectName: project.name,
                            message: error.localizedDescription
                        ))
                    }
                    self.progress.completed += 1
                }

                var reportURLs = try await Task.detached(priority: .utility) {
                    try archiver.writeReports(
                        session: session,
                        records: records,
                        failures: failures
                    )
                }.value

                if shouldRemoveSources && failures.isEmpty && records.count == projects.count {
                    self.statusMessage = useTrash
                        ? "Moving verified sources to Trash…"
                        : "Removing verified sources…"
                    for index in records.indices {
                        let record = records[index]
                        do {
                            records[index] = try await Task.detached(priority: .userInitiated) {
                                try archiver.removeVerifiedSource(
                                    for: record,
                                    useTrash: useTrash
                                )
                            }.value
                        } catch {
                            failures.append(ProjectArchiveFailure(
                                projectName: record.candidate.name,
                                message: error.localizedDescription
                            ))
                        }
                    }
                    reportURLs = try await Task.detached(priority: .utility) {
                        try archiver.writeReports(
                            session: session,
                            records: records,
                            failures: failures
                        )
                    }.value
                }

                self.lastReportURL = reportURLs.homeReport
                self.isArchiving = false
                self.progress.current = nil
                self.statusMessage = failures.isEmpty
                    ? "Archived and verified \(records.count) project\(records.count == 1 ? "" : "s")"
                    : "Archived \(records.count) project\(records.count == 1 ? "" : "s") · \(failures.count) failed"
                if shouldRemoveSources && failures.isEmpty {
                    self.scan()
                }
            } catch {
                self.isArchiving = false
                self.progress.current = nil
                self.statusMessage = error.localizedDescription
            }
        }
    }

    func revealReport() {
        if let lastReportURL { NSWorkspace.shared.activateFileViewerSelecting([lastReportURL]) }
    }

    func revealArchiveDirectory() {
        if let lastArchiveDirectory {
            NSWorkspace.shared.activateFileViewerSelecting([lastArchiveDirectory])
        }
    }
}
