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
            header
            Divider()
            controls
            Divider()
            projectList
            Divider()
            footer
        }
        .navigationTitle("Archive Projects")
        .frame(minWidth: 680, minHeight: 500)
        .onAppear {
            if state.candidates.isEmpty && !state.isScanning { state.scan() }
        }
        .alert("Archive selected projects?", isPresented: $isConfirmingArchive) {
            Button("Cancel", role: .cancel) {}
            Button("Create Archives") {
                state.archiveSelected(useTrash: useTrash)
            }
        } message: {
            Text(confirmationMessage)
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "archivebox.fill")
                .font(.system(size: 30))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text("Verified Project Archives")
                    .font(.title2.bold())
                Text("One .tar.zst per project · checksums and report included")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if state.isScanning || state.isArchiving {
                ProgressView(value: state.progress.fraction)
                    .frame(width: 150)
            }
        }
        .padding(18)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack {
                Stepper(
                    "Inactive for \(state.olderThanDays)+ days",
                    value: $state.olderThanDays,
                    in: 30...730,
                    step: 30
                )
                .disabled(state.isScanning || state.isArchiving)
                Spacer()
                Button {
                    state.scan()
                } label: {
                    Label(state.isScanning ? "Scanning…" : "Scan", systemImage: "arrow.clockwise")
                }
                .disabled(state.isScanning || state.isArchiving || mainAppBusy)
            }
            HStack {
                Image(systemName: "externaldrive")
                    .foregroundStyle(.secondary)
                Text(state.destinationURL.map(Format.displayPath) ?? "No destination selected")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Choose…") { state.chooseDestination() }
                    .disabled(state.isArchiving)
            }
            if let toolMessage = state.archiveToolMessage {
                Label(toolMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
    }

    private var projectList: some View {
        Group {
            if state.isScanning && state.candidates.isEmpty {
                ProgressView("Scanning top-level projects…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if state.candidates.isEmpty {
                ContentUnavailableView(
                    "No Inactive Projects",
                    systemImage: "archivebox",
                    description: Text("Adjust the inactivity threshold and scan again.")
                )
            } else {
                List(state.candidates) { project in
                    Toggle(isOn: Binding(
                        get: { state.selected.contains(project.id) },
                        set: { _ in state.toggle(project.id) }
                    )) {
                        HStack(spacing: 10) {
                            Image(systemName: project.isGitRepository
                                  ? "arrow.triangle.branch" : "folder")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(project.name).fontWeight(.medium)
                                Text("Modified \(Format.relativeDate(project.modified))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Format.bytes(project.size))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            HStack {
                Button("Select All") { state.selectAll() }
                    .disabled(state.candidates.isEmpty || state.isArchiving)
                Button("Clear") { state.clearSelection() }
                    .disabled(state.selected.isEmpty || state.isArchiving)
                Spacer()
                Text("\(state.selected.count) selected · \(Format.bytes(state.selectedSize))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Toggle("Remove verified source projects after archiving",
                   isOn: $state.removeAfterVerification)
                .disabled(state.isArchiving)
            Text(removalHelp)
                .font(.caption)
                .foregroundStyle(state.removeAfterVerification && !useTrash ? .red : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                if let message = state.statusMessage {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                if state.lastReportURL != nil {
                    Button("Show Report") { state.revealReport() }
                }
                if state.lastArchiveDirectory != nil {
                    Button("Show Archives") { state.revealArchiveDirectory() }
                }
                Button {
                    isConfirmingArchive = true
                } label: {
                    Label(state.isArchiving ? "Archiving…" : "Archive Selected",
                          systemImage: "archivebox.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!state.canArchive || mainAppBusy)
            }
        }
        .padding(16)
    }

    private var confirmationMessage: String {
        var message = "FastCleanup will create \(state.selected.count) individual .tar.zst "
            + "archive\(state.selected.count == 1 ? "" : "s"), verify every archive, "
            + "and write SHA256SUMS plus detailed reports."
        if state.removeAfterVerification {
            message += useTrash
                ? " Only after all archives pass, source projects will move to Trash."
                : " Only after all archives pass, source projects will be permanently deleted."
        } else {
            message += " Source projects will remain unchanged."
        }
        return message
    }

    private var removalHelp: String {
        guard state.removeAfterVerification else {
            return "Off by default. Archives are created and verified without changing source projects."
        }
        return useTrash
            ? "Verified sources move to Trash and remain recoverable; empty Trash later to reclaim space."
            : "Permanent-delete mode is enabled in FastCleanup settings. Verified sources cannot be recovered."
    }
}
