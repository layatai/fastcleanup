import SwiftUI

/// What a cleanup will do, shown before every one: in the menu-bar panel as an overlay,
/// in the results window as a sheet.
struct CleanReviewView: View {
    @EnvironmentObject private var state: AppState
    let categoryIDs: Set<String>
    let onClose: () -> Void

    private var targets: [CategoryResult] { state.visibleResults.filter { categoryIDs.contains($0.id) } }
    private var total: Int64 { targets.reduce(0) { $0 + $1.totalSize } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(targets) { target in
                        row(target)
                        if target.id != targets.last?.id { Divider() }
                    }
                }
                .padding(.horizontal, 10)
            }
            .frame(height: min(CGFloat(targets.count) * 45, 230))
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.4)))
            Text(explanation).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onClose).keyboardShortcut(.cancelAction)
                Button(actionTitle, role: .destructive) {
                    state.clean(categoryIDs)
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .tint(isPermanent ? .red : .accentColor)
                .disabled(targets.isEmpty || state.isCleaning || state.isScanning)
            }
        }
        .padding(16)
    }

    private func row(_ target: CategoryResult) -> some View {
        HStack(spacing: 10) {
            Image(systemName: target.definition.systemImage)
                .foregroundStyle(target.definition.tint).frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(target.definition.title).lineLimit(1)
                HStack(spacing: 4) {
                    Text(target.definition.action.commandDisplay.map { "Runs \($0)" } ?? target.countText)
                    if target.inUseCount > 0 {
                        // Orange text is 2.3:1 on light backgrounds, so only the symbol is orange.
                        Label { Text("\(target.inUseCount) in use") } icon: {
                            Image(systemName: "bolt.fill").foregroundStyle(.orange)
                        }
                        .foregroundStyle(.primary)
                    }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(target.sizeText).monospacedDigit()
        }
        .frame(height: 44)
        .accessibilityElement(children: .combine)
    }

    private var single: CategoryResult? { targets.count == 1 ? targets[0] : nil }
    private var isPermanent: Bool { !state.useTrash && targets.contains { $0.definition.action == .trash } }

    private var title: String {
        if let single { return "\(single.separateCleanupButtonTitle(useTrash: state.useTrash)): \(single.definition.title)?" }
        return "Clean \(Format.bytes(total)) from \(targets.count) categories?"
    }

    private var actionTitle: String {
        if let single, ![.trash, .removeWorktree].contains(single.definition.action) { return "Run" }
        return isPermanent ? "Delete Permanently" : "Clean"
    }

    private var explanation: String {
        var text = single?.separateCleanupConfirmationMessage(useTrash: state.useTrash) ?? state.cleanSummary(for: targets)
        if targets.contains(where: { $0.definition.action == .removeWorktree
            || ($0.definition.action == .trash && state.useTrash) }) {
            text += " Disk space comes back when you empty the Trash."
        }
        if state.useTrash, targets.contains(where: { $0.id == "trash" }) {
            text += " What's already in the Trash stays there."
        }
        if targets.contains(where: { $0.inUseCount > 0 }) {
            text += " Items in use are included; quit the programs using them first."
        }
        return text
    }
}

/// What the last cleanup did. Stays until dismissed.
struct CleanReportView: View {
    let report: CleanReport
    let onDone: () -> Void

    private var icon: (name: String, color: Color) {
        if !report.skipped.isEmpty { return ("exclamationmark.circle.fill", .orange) }
        return report.didWork ? ("checkmark.circle.fill", .green) : ("info.circle.fill", .secondary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: icon.name).font(.title2).foregroundStyle(icon.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.headline).font(.headline)
                    Text("\(Format.bytes(report.freeBefore)) → \(Format.bytes(report.freeAfter)) free")
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button("Done", action: onDone)
            }
            if report.trashed > 0 {
                Text("Empty the Trash to get this space back.").font(.callout).foregroundStyle(.secondary)
            }
            if !report.skipped.isEmpty {
                DisclosureGroup("\(report.skipped.count) skipped") {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(report.skipped) { item in
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(item.name).lineLimit(1).truncationMode(.middle)
                                    Text(item.reason).foregroundStyle(.secondary)
                                }
                                .help(item.name)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 110)
                }
                .font(.caption)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.4)))
    }
}
