import SwiftUI

struct ProjectArchiveView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        ProjectArchiveContent(
            state: appState.archiveState,
            useTrash: appState.useTrash,
            mainAppBusy: appState.isScanning || appState.isCleaning
        )
    }
}

private struct ProjectArchiveContent: View {
    @ObservedObject var state: ProjectArchiveState
    let useTrash: Bool
    let mainAppBusy: Bool
    @State private var isConfirmingArchive = false

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            projectList
            Divider()
            footer
        }
        .navigationTitle("Archive Projects")
        .navigationSubtitle("Checked .tar.zst archives, one per project")
        .toolbar {
            Button { state.scan() } label: {
                Label(state.isScanning ? "Scanning…" : "Scan Again", systemImage: "arrow.clockwise")
            }
            .help("Scan for inactive projects")
            .disabled(state.isScanning || state.isArchiving || mainAppBusy)
        }
        .frame(minWidth: 680, minHeight: 500)
        .onAppear {
            if state.candidates.isEmpty && !state.isScanning { state.scan() }
        }
        .alert("Archive \(projectCount)?", isPresented: $isConfirmingArchive) {
            Button("Cancel", role: .cancel) {}
            Button(deletesSources ? "Archive and Delete Projects" : "Archive", role: deletesSources ? .destructive : nil) {
                state.archiveSelected(useTrash: useTrash)
            }
        } message: {
            Text(confirmationMessage)
        }
    }

    private var projectCount: String {
        "\(state.selected.count) project\(state.selected.count == 1 ? "" : "s")"
    }
    private var deletesSources: Bool { state.removeAfterVerification && !useTrash }

    private var controls: some View {
        VStack(spacing: 12) {
            Stepper("Inactive for at least \(state.olderThanDays) days",
                    value: $state.olderThanDays, in: 30...730, step: 30)
                .monospacedDigit()
                .disabled(state.isScanning || state.isArchiving)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Text("Save to")
                Text(state.destinationURL.map(Format.displayPath) ?? "No folder chosen")
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Choose Folder…") { state.chooseDestination() }
                    .disabled(state.isArchiving)
            }
            if let toolMessage = state.archiveToolMessage {
                Label { Text(toolMessage).textSelection(.enabled) } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
    }

    private var projectList: some View {
        Group {
            if state.isScanning && state.candidates.isEmpty {
                ProgressView("Looking for inactive projects…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if state.candidates.isEmpty {
                ContentUnavailableView(
                    "No Inactive Projects",
                    systemImage: "archivebox",
                    description: Text("Lower the number of days, then scan again.")
                )
            } else {
                List(state.candidates) { project in
                    HStack(spacing: 10) {
                        Toggle("Archive \(project.name)", isOn: Binding(
                            get: { state.selected.contains(project.id) },
                            set: { _ in state.toggle(project.id) }
                        ))
                        .toggleStyle(.checkbox).labelsHidden()
                        HStack(spacing: 10) {
                            Image(systemName: project.isGitRepository
                                  ? "arrow.triangle.branch" : "folder")
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(project.name)
                                Text("Modified \(Format.relativeDate(project.modified))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Format.bytes(project.size)).monospacedDigit()
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { state.toggle(project.id) }
                    }
                    .disabled(state.isArchiving)
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Select All") { state.selectAll() }
                    .disabled(state.candidates.isEmpty || state.isArchiving)
                Button("Deselect All") { state.clearSelection() }
                    .disabled(state.selected.isEmpty || state.isArchiving)
                Spacer()
                Text("\(projectCount) selected, \(Format.bytes(state.selectedSize))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Toggle(isOn: $state.removeAfterVerification) {
                Text(useTrash ? "Move projects to the Trash after archiving"
                              : "Delete projects permanently after archiving")
                Label {
                    Text(removalHelp)
                } icon: {
                    if deletesSources {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                }
            }
            .disabled(state.isArchiving)
            HStack {
                if state.isArchiving {
                    ProgressView(value: state.progress.fraction).frame(width: 140)
                        .accessibilityLabel("Archiving")
                }
                if let message = state.statusMessage {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .help(message)
                }
                Spacer()
                if state.lastReportURL != nil {
                    Button("Show Report") { state.revealReport() }
                }
                if state.lastArchiveDirectory != nil {
                    Button("Show Archives") { state.revealArchiveDirectory() }
                }
                Button(state.isArchiving ? "Archiving…"
                       : state.selected.isEmpty ? "Archive…" : "Archive \(projectCount)…") {
                    isConfirmingArchive = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(!state.canArchive || mainAppBusy)
            }
        }
        .padding(16)
    }

    private var confirmationMessage: String {
        let intro = "Each project gets its own archive, which is checked before anything else happens."
        guard state.removeAfterVerification else { return intro + " Your projects stay where they are." }
        return intro + (useTrash
            ? " If every archive passes, the projects move to the Trash."
            : " If every archive passes, the projects are deleted permanently. This cannot be undone.")
    }

    private var removalHelp: String {
        guard state.removeAfterVerification else { return "When this is off, your projects stay where they are." }
        return useTrash
            ? "Only if every archive passes its check. Empty the Trash to get the space back."
            : "Only if every archive passes its check. Deleted projects can't be recovered, because Move to Trash is off in Settings."
    }
}
