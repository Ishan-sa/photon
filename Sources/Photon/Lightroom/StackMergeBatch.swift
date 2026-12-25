import AppKit
import PhotonCore
import SwiftUI

/// Photo Merge ▸ HDR with several stacks selected: every stack is merged with the last settings, in
/// the background, as Lightroom Classic does. A row above the photos shows how far it is.
@MainActor @Observable final class StackMergeBatch {
    static let shared = StackMergeBatch()

    /// The stacks there's no new photo for, shown when the batch ends.
    struct Report: Identifiable { let id = UUID(); let summary: String; let missing: [StackMerge.Result] }
    var report: Report?
    /// The last batch's results (for the harness).
    private(set) var last: [StackMerge.Result] = []
    /// Stacks waiting or being merged now: choosing the command again doesn't take them twice.
    @ObservationIgnored private var busy: Set<String> = []

    static func photos(_ model: LibraryModel) -> [StackMerge.Photo] {
        model.items.map { StackMerge.Photo(item: $0, stack: model.stack($0.id)) }
    }

    /// The stacks the selection means: folded ones, and open ones selected whole (some photos of an
    /// open stack are just those photos).
    static func stacks(selectedIn model: LibraryModel) -> [StackMerge.Job] {
        StackMerge.jobs(selected: model.selection, photos: photos(model)).filter { j in
            j.members.allSatisfy(model.selection.contains) || j.members.contains { model.stack($0)?.collapsed == true }
        }
    }

    /// Takes the command when it's for stacks: two or more, or (`one`: no dialog) a folded one by itself.
    func take(_ model: LibraryModel, options: HDRMergeOptions, one: Bool = false) -> Bool {
        let jobs = Self.stacks(selectedIn: model)
        guard jobs.count > 1 || (one && jobs.count == 1 && model.selection.count == 1) else { return false }
        start(jobs, model: model, options: options)
        return true
    }

    func start(_ jobs: [StackMerge.Job], model: LibraryModel, options: HDRMergeOptions, again: Bool = false) {
        let jobs = jobs.filter { !busy.contains($0.id) }
        guard !jobs.isEmpty else { model.catalog.showToast("Those stacks are being merged already", seconds: 2.5); return }
        busy.formUnion(jobs.map(\.id))
        model.flushSaves()                          // the merge turns the photos as they're turned here
        LibraryCatalog.finishWrites()
        let merge = PhotoMergeController.shared
        merge.running += 1
        let activity = ActivityCenter.shared.start("Merging \(jobs.count) stack\(jobs.count == 1 ? "" : "s") to HDR")
        activity.detail = "1 of \(jobs.count)"
        let flag = activity.flag
        Task.detached(priority: .userInitiated) {
            let results = StackMerge.run(jobs, options: options, again: again, cancelled: { flag.isSet }, started: { n, job in
                Task { @MainActor in activity.detail = "\(n + 1) of \(jobs.count): \(job.name)"; activity.fraction = Double(n) / Double(jobs.count) }
            }, finished: { r in
                Task { @MainActor in self.show(r, model: model) }
            })
            await MainActor.run {
                merge.running -= 1
                self.busy.subtract(jobs.map(\.id))
                ActivityCenter.shared.end(activity)
                self.ended(results, of: jobs.count, cancelled: flag.isSet, model: model)
            }
        }
    }

    /// A merged photo joins the photos open, on top of its stack; what's selected stays. Not in the
    /// middle of a slider's drag: the photo under it would change, and the drag go on on the merge (and,
    /// with Auto Sync on, on everything selected with it).
    private func show(_ r: StackMerge.Result, model: LibraryModel) {
        guard let out = r.output else { return }
        if model.isChanging { model.afterGesture.append { [weak self, weak model] in if let model { self?.show(r, model: model) } }; return }
        PhotoMergeController.shared.lastOutput = out
        guard model.join([(PhotoItem(master: out), r.job.sources[0])], select: false, under: r.job.sources) else { return }
        let below = model.items.compactMap { item -> (PhotoItem, LibraryMetadata)? in
            var m = model.metadata(item.id)
            guard item.master != out, m.stack?.id == r.job.id, m.stack?.top == true else { return nil }
            m.stack?.top = false
            return (item, m)
        }
        if let f = model.catalog.set(below) { model.alert = f }
        // where a photo of the stack was selected or being looked at, the merge takes its place. With Auto
        // Sync on it's selected alone: nobody chose to change the merges together with the photos selected
        let under = Set(r.job.members), id = model.items.first { $0.master == out }?.id ?? out
        if model.visibleItems.contains(where: { $0.id == id }), !model.selection.isDisjoint(with: under) {
            let now = model.selection.subtracting(under), isCurrent = model.currentID.map(under.contains) == true
            if isCurrent { model.select(id) }
            if !model.autoSync { model.selection = now.union([id]) } else if !isCurrent { model.selection = now }
        }
        model.keepCurrentVisible()
    }

    private func ended(_ results: [StackMerge.Result], of total: Int, cancelled: Bool, model: LibraryModel) {
        last = results
        let text = (cancelled ? "Cancelled: " : "") + StackMerge.summary(results, of: total)
        if LRSystem.harness { print("stack merge:", text, results.compactMap { r in r.reason.map { "\(r.job.name): \($0)" } }) }
        let missing = results.filter { $0.output == nil }
        if missing.isEmpty { model.catalog.showToast(text, seconds: 3) } else { report = Report(summary: text, missing: missing) }
    }

    func mergeAgain(_ r: Report, model: LibraryModel, options: HDRMergeOptions) {
        report = nil
        start(r.missing.filter { !$0.failed }.map(\.job), model: model, options: options, again: true)
    }
}

/// The stacks a batch made no photo for, and why.
struct StackMergeReportSheet: View {
    let model: LibraryModel
    let report: StackMergeBatch.Report

    var body: some View {
        let skipped = report.missing.filter { !$0.failed }.count
        VStack(alignment: .leading, spacing: 12) {
            Text("HDR Merge").font(.headline)
            Text(report.summary + ".")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(report.missing.enumerated()), id: \.element.id) { i, r in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: r.failed ? "exclamationmark.triangle.fill" : "checkmark.circle").foregroundStyle(r.failed ? Color.orange : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(r.job.name) and its stack (\(r.job.members.count) photos)")
                                Text(r.reason ?? "").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(i % 2 == 0 ? Color.white.opacity(0.04) : .clear)
                    }
                }
            }
            .frame(minHeight: 60, maxHeight: 300)
            .background(Color.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                if skipped > 0 {
                    Button("Merge Again") { StackMergeBatch.shared.mergeAgain(report, model: model, options: PhotoMergeController.shared.lastHDR) }
                        .help("Make a second merge of the \(skipped) stack\(skipped == 1 ? " that has" : "s that have") one already")
                }
                Spacer()
                Button("Done") { StackMergeBatch.shared.report = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
