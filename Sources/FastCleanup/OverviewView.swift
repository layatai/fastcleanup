import SwiftUI

/// The window's first page: the disk, the one action, then what was found grouped by
/// what cleaning it costs you.
struct OverviewView: View {
    @EnvironmentObject private var state: AppState
    let onOpen: (String) -> Void
    let onReview: (Set<String>) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let report = state.lastClean {
                    CleanReportView(report: report) { state.lastClean = nil }
                }
                summary
                ForEach(CleanCost.allCases, id: \.self) { cost in
                    let group = state.visibleResults.filter { $0.definition.cleanCost == cost }
                    if !group.isEmpty { section(cost, group) }
                }
            }
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
            .padding(20)
        }
        .navigationTitle("Overview")
        .navigationSubtitle(state.lastScan.map { "Scanned \(Format.relativeDate($0))" } ?? "")
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                FreeSpaceText()
                Spacer(minLength: 8)
                Button(state.selected.isEmpty ? "Nothing Selected" : "Clean \(Format.bytes(state.selectedSize))…") {
                    onReview(state.selected)
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(!state.canCleanSelection)
            }
            DiskBar(disk: state.disk, selected: state.selectedSize, found: state.reclaimable, goal: state.freeSpaceGoal)
            GoalLine()
            if state.isScanning {
                HStack(spacing: 8) {
                    ProgressView(value: state.progress.fraction).accessibilityLabel("Scanning")
                    Text("Scanning \(state.progress.completed) of \(state.progress.total)")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Button("Cancel") { state.cancelScan() }.controlSize(.small)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.4)))
    }

    private func section(_ cost: CleanCost, _ group: [CategoryResult]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(cost.title).font(.headline)
                Spacer()
                Text(Format.bytes(group.reduce(0) { $0 + $1.totalSize }))
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(group) { result in
                    row(result)
                    if result.id != group.last?.id { Divider().padding(.leading, 74) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.4)))
        }
    }

    private func row(_ result: CategoryResult) -> some View {
        HStack(spacing: 12) {
            SelectionToggle(result: result)
            Button { onOpen(result.id) } label: {
                HStack(spacing: 10) {
                    Image(systemName: result.definition.systemImage)
                        .foregroundStyle(result.definition.tint).frame(width: 22)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(result.definition.title)
                        Text(result.detailText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if result.cleanFirstSize > 0 {
                        Text("\(Format.bytes(result.cleanFirstSize)) to clean first")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(result.sizeText).monospacedDigit().frame(minWidth: 76, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(result.definition.subtitle)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// "86 GB free of 494 GB", shared by the panel and the overview.
struct FreeSpaceText: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(Format.bytes(state.disk.free)).font(.title2.weight(.semibold))
                .foregroundStyle(state.disk.usedFraction > 0.95 ? .red : state.disk.usedFraction > 0.9 ? .orange : .primary)
            Text("free of \(Format.bytes(state.disk.total))").font(.callout).foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

struct GoalLine: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        Text(state.freeSpaceGap > 0
             ? "\(Format.bytes(state.freeSpaceGap)) short of your \(Format.bytes(state.freeSpaceGoal)) goal"
             : "Above your \(Format.bytes(state.freeSpaceGoal)) goal")
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
    }
}

/// Selected space sits right beside free space, so the bar shows what cleaning gets you:
/// reach the goal mark and the goal is met.
struct DiskBar: View {
    let disk: DiskSpace
    let selected: Int64
    let found: Int64
    let goal: Int64
    var showsLegend = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Segment: Identifiable {
        let id: String
        let bytes: Int64
        let color: Color
    }

    private var segments: [Segment] {
        // Categories can overlap a little, so never draw more than the disk really uses.
        let found = min(found, disk.used), selected = min(selected, found)
        return [
            Segment(id: "Other files", bytes: disk.used - found, color: .secondary.opacity(0.45)),
            Segment(id: "Other found", bytes: found - selected, color: .accentColor.opacity(0.4)),
            Segment(id: "Selected", bytes: selected, color: .accentColor),
            Segment(id: "Free", bytes: disk.free, color: .secondary.opacity(0.15)),
        ]
    }

    /// Where free space would start if the goal were exactly met, from the leading edge.
    static func goalPosition(goal: Int64, total: Int64) -> Double? {
        guard goal > 0, goal < total else { return nil }
        return 1 - Double(goal) / Double(total)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geometry in
                HStack(spacing: 1) {
                    ForEach(segments.filter { $0.bytes > 0 }) { segment in
                        segment.color.frame(width: max(2, geometry.size.width * CGFloat(segment.bytes)
                                                          / CGFloat(max(disk.total, 1)) - 1))
                    }
                }
            }
            .frame(height: showsLegend ? 10 : 6)
            .clipShape(Capsule())
            .overlay {
                GeometryReader { geometry in
                    if let position = Self.goalPosition(goal: goal, total: disk.total) {
                        Capsule().fill(.primary).frame(width: 2, height: geometry.size.height + 6)
                            .offset(x: geometry.size.width * position - 1, y: -3)
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: selected)
            .accessibilityHidden(true)
            if showsLegend { legends }
        }
    }

    private var legends: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { ForEach(segments) { legend($0) } }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow { ForEach(segments.prefix(2)) { legend($0) } }
                GridRow { ForEach(segments.suffix(2)) { legend($0) } }
            }
        }
        .font(.caption).lineLimit(1)
    }

    private func legend(_ segment: Segment) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(segment.color).frame(width: 9, height: 9)
            Text(segment.id).foregroundStyle(.secondary)
            Text(Format.bytes(segment.bytes)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
