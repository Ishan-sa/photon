import PhotonCore
import SwiftUI

/// History: every step of this photo's edits this session, newest at the top (Lightroom's
/// order). The current step is highlighted; steps after it (undone) are dimmed. Click a step to
/// go back to it; the later steps stay until the next change, so you can come back to them.
struct HistorySection: View {
    @Bindable var model: LibraryModel

    var body: some View {
        // the steps are their own view: they change with the photo, the panel round them doesn't
        PanelSection(title: "History") { HistorySteps(model: model) }
    }
}

/// History's steps and its footer.
private struct HistorySteps: View {
    @Bindable var model: LibraryModel
    private let rowHeight: CGFloat = 22

    var body: some View {
        let history = model.currentID.flatMap { model.history[$0] } ?? EditHistory()
        let steps = Array(history.steps(current: model.edit).reversed())
        VStack(alignment: .leading, spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(steps) { step in
                            HistoryRow(label: step.label, isCurrent: step.isCurrent, isUndone: step.isUndone, height: rowHeight) {
                                model.jumpToHistoryStep(step.index)
                            }
                            .lrContextMenu { LRContextMenu.history(model, step: step.index, count: steps.count) }
                            .id(step.index)
                        }
                    }
                }
                .frame(height: min(CGFloat(steps.count), 10) * rowHeight)
                .onChange(of: history.position) { _, p in proxy.scrollTo(p) }
            }
            .padding(.horizontal, -6)
            HStack {
                Text(steps.count == 1 ? "No changes yet" : "\(steps.count - 1) step\(steps.count == 2 ? "" : "s") this session")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Clear History") { model.clearHistory() }
                    .controlSize(.small)
                    .disabled(history.isEmpty)
                    .help("Forget these steps; the photo keeps its current settings")
            }
        }
    }
}

private struct HistoryRow: View {
    let label: String
    let isCurrent: Bool
    let isUndone: Bool
    let height: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(label).font(.callout).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(isCurrent ? Color.white : isUndone ? Color.secondary.opacity(0.6) : Color.primary)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
                .background(isCurrent ? Color.accentColor.opacity(0.55) : hovering ? Color.white.opacity(0.08) : .clear,
                            in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
