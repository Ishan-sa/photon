import AppKit
import PhotonCore
import SwiftUI

/// Photo ▸ Photo Merge (Lightroom Classic): HDR… (⌃H), Panorama… (⌃M), HDR Panorama…, and the ⇧
/// "headless" versions that merge straight away with the last settings. The merge runs in the
/// background; the result (a floating-point DNG beside the first photo) joins the open photos and
/// becomes current, stacked over its sources with Create Stack.
@MainActor @Observable final class PhotoMergeController {
    static let shared = PhotoMergeController()

    /// The dialog showing (nil = none).
    var kind: PhotoMergeKind?
    var urls: [URL] = []
    var hdr = HDRMergeOptions()
    var pano = PanoMergeOptions()
    var preview: CGImage?
    var previewing = false
    var previewError: String?
    /// What the last preview found (the projection Auto Select Projection chose, gains, …).
    var report: [String: String] = [:]
    var autoProjection: PanoMergeOptions.Projection?
    /// Merges running in the background.
    var running = 0
    /// The last merge's result (for the harness).
    var lastOutput: URL?
    var lastError: String?

    @ObservationIgnored weak var model: LibraryModel?
    /// The harness keeps the last settings in memory only (it never writes the app's settings).
    @ObservationIgnored private var harnessMemory = PhotoMergeMemory()
    private var harness: Bool { ProcessInfo.processInfo.arguments.contains("--harness") }
    private func loadMemory() -> PhotoMergeMemory { harness ? harnessMemory : PhotoMergeMemory.load() }
    private func saveMemory(_ m: PhotoMergeMemory) { if harness { harnessMemory = m } else { m.save() } }
    @ObservationIgnored private var generation = 0
    /// The preview wanted now, read off the main thread by the preview being made (a newer one stops it).
    nonisolated(unsafe) static var wanted = 0

    /// The settings the next HDR merge without a dialog uses.
    var lastHDR: HDRMergeOptions { loadMemory().hdr }

    /// The selected photos, in filmstrip order (virtual copies use their photo). For HDR and HDR
    /// Panorama a folded stack is the photos in it, without a merge made of them before.
    static func selectedPhotos(_ model: LibraryModel, _ kind: PhotoMergeKind) -> [URL] {
        var seen = Set<URL>()
        if kind != .pano {
            let folded = model.items.filter { model.selection.contains($0.id) && model.stack($0.id)?.collapsed == true }
            let jobs = StackMerge.jobs(selected: Set(folded.map(\.id)), photos: StackMergeBatch.photos(model))
            if !jobs.isEmpty {
                let of = Dictionary(jobs.flatMap { j in j.members.map { ($0, j) } }, uniquingKeysWith: { a, _ in a })
                return model.items.filter { model.selection.contains($0.id) }.flatMap { i in of[i.id].map(\.sources) ?? [i.master] }.filter { seen.insert($0).inserted }
            }
        }
        return model.items.filter { model.selection.contains($0.id) }.map(\.master).filter { seen.insert($0).inserted }
    }

    func open(_ kind: PhotoMergeKind, model: LibraryModel) {
        if kind == .hdr, StackMergeBatch.shared.take(model, options: lastHDR) { return }     // several stacks: each, with the last settings
        let photos = Self.selectedPhotos(model, kind)
        guard photos.count >= 2 else {
            NSSound.beep(); model.catalog.showToast("Select two or more photos to merge"); return
        }
        self.model = model
        let memory = loadMemory()
        hdr = memory.hdr; pano = memory.pano
        urls = photos
        preview = nil; report = [:]; previewError = nil; autoProjection = nil
        self.kind = kind
        model.flushSaves()
        refreshPreview()
    }

    /// The ⇧ versions: no dialog, the last settings.
    func headless(_ kind: PhotoMergeKind, model: LibraryModel) {
        if kind == .hdr, StackMergeBatch.shared.take(model, options: lastHDR, one: true) { return }
        let photos = Self.selectedPhotos(model, kind)
        guard photos.count >= 2 else {
            NSSound.beep(); model.catalog.showToast("Select two or more photos to merge"); return
        }
        self.model = model
        let memory = loadMemory()
        start(kind, urls: photos, hdr: memory.hdr, pano: memory.pano)
    }

    func cancel() {
        generation += 1
        Self.wanted = generation
        kind = nil
        preview = nil
    }

    func merge() {
        guard let kind else { return }
        var memory = loadMemory()
        if kind == .hdr { memory.hdr = hdr } else { memory.pano = pano }
        saveMemory(memory)
        generation += 1
        Self.wanted = generation
        self.kind = nil
        start(kind, urls: urls, hdr: hdr, pano: pano)
    }

    private func start(_ kind: PhotoMergeKind, urls: [URL], hdr: HDRMergeOptions, pano: PanoMergeOptions) {
        running += 1
        model?.flushSaves()             // the merge turns the photos as they're turned here
        lastError = nil
        model?.catalog.showToast("Merging \(kind.title)… (\(urls.count) photos)")
        Task.detached(priority: .userInitiated) {
            let result: Result<PhotoMerge.Output, Error>
            do {
                switch kind {
                case .hdr: result = .success(try PhotoMerge.mergeHDR(urls, options: hdr))
                case .pano: result = .success(try PhotoMerge.mergePano(urls, options: pano))
                case .hdrPano: result = .success(try PhotoMerge.mergeHDRPano(urls, hdr: hdr, pano: pano))
                }
            } catch { result = .failure(error) }
            await MainActor.run { self.finished(kind, result, from: urls) }
        }
    }

    private func finished(_ kind: PhotoMergeKind, _ result: Result<PhotoMerge.Output, Error>, from urls: [URL]) {
        running -= 1
        switch result {
        case .success(let out):
            lastOutput = out.url
            if ProcessInfo.processInfo.arguments.contains("--harness") {
                print("photo merge \(kind.rawValue): \(out.url.lastPathComponent) \(out.width)×\(out.height) in \(String(format: "%.2f", out.seconds)) s",
                      out.report.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
            }
            guard let model else { return }
            // the photos it was made from may not be open any more: then it's in their folder
            let shown = model.join([(PhotoItem(master: out.url), urls[0])], under: Sidecar.metadata(for: out.url)?.stack == nil ? nil : urls)
            model.reloadLibraryMetadata()
            model.catalog.showToast("\(kind.title) merge done: \(out.url.lastPathComponent)"
                                    + (shown ? "" : " in “\(out.url.deletingLastPathComponent().lastPathComponent)”"), seconds: shown ? 1.3 : 4)
        case .failure(let e):
            lastError = e.localizedDescription
            if ProcessInfo.processInfo.arguments.contains("--harness") { print("photo merge failed:", e.localizedDescription) }
            model?.alert = e.localizedDescription
        }
    }

    /// Makes the dialog's preview again (the options changed); a newer request wins.
    func refreshPreview() {
        guard let kind else { return }
        generation += 1
        let token = generation
        Self.wanted = token
        previewing = true
        previewError = nil
        let urls = urls, hdr = hdr, pano = pano
        Task.detached(priority: .userInitiated) {
            let r: Result<PhotoMerge.Preview, Error>
            let stale = { PhotoMergeController.wanted != token }
            do {
                switch kind {
                case .hdr: r = .success(try PhotoMerge.previewHDR(urls, options: hdr, cancelled: stale))
                case .pano: r = .success(try PhotoMerge.previewPano(urls, options: pano, cancelled: stale))
                case .hdrPano: r = .success(try PhotoMerge.previewPano(urls, options: pano, hdr: true, hdrOptions: hdr, cancelled: stale))
                }
            } catch { r = .failure(error) }
            await MainActor.run {
                guard token == self.generation else { return }
                self.previewing = false
                switch r {
                case .success(let p):
                    self.preview = p.image; self.report = p.report; self.autoProjection = p.projection
                case .failure(let e):
                    self.preview = nil; self.previewError = e.localizedDescription
                }
            }
        }
    }
}

/// HDR Merge Preview / Panorama Merge Preview / HDR Panorama Merge Preview.
struct PhotoMergeSheet: View {
    @Bindable var merge: PhotoMergeController

    var body: some View {
        let kind = merge.kind ?? .hdr
        VStack(alignment: .leading, spacing: 10) {
            Text(kind.dialogTitle).font(.headline)
            HStack(alignment: .top, spacing: 14) {
                previewBox(kind)
                VStack(alignment: .leading, spacing: 10) {
                    if kind == .hdr { hdrOptions } else { panoOptions(kind) }
                    Spacer(minLength: 8)
                    Toggle("Create Stack", isOn: Binding(
                        get: { kind == .hdr ? merge.hdr.createStack : merge.pano.createStack },
                        set: { v in if kind == .hdr { merge.hdr.createStack = v } else { merge.pano.createStack = v } }))
                        .toggleStyle(.checkbox)
                    HStack {
                        Button("Cancel", role: .cancel) { merge.cancel() }.keyboardShortcut(.cancelAction)
                        Spacer()
                        Button("Merge") { merge.merge() }.keyboardShortcut(.defaultAction)
                    }
                }
                .frame(width: 220)
            }
        }
        .padding(16)
        .frame(width: 1020, height: 600)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func previewBox(_ kind: PhotoMergeKind) -> some View {
        ZStack {
            Rectangle().fill(Color(white: 0.12))
            if let cg = merge.preview {
                Image(decorative: cg, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit).padding(8)
            }
            if merge.previewing {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(kind == .hdr ? "Creating HDR Preview…" : "Creating Panorama Preview…").font(.callout).foregroundStyle(.white)
                }
                .padding(12).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
            } else if let e = merge.previewError {
                Text(e).font(.callout).foregroundStyle(.white).multilineTextAlignment(.center).padding(20)
            }
        }
        .frame(width: 750, height: 540)
    }

    private var hdrOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("HDR Options").font(.subheadline.bold())
            Toggle("Auto Align", isOn: hdrBinding(\.autoAlign)).toggleStyle(.checkbox)
            Toggle("Auto Settings", isOn: hdrBinding(\.autoSettings)).toggleStyle(.checkbox)
            Text("Deghost Amount").padding(.top, 6)
            Picker("Deghost Amount", selection: hdrBinding(\.deghost)) {
                ForEach(HDRMergeOptions.Deghost.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.radioGroup).labelsHidden()
            Toggle("Show Deghost Overlay", isOn: hdrBinding(\.showDeghostOverlay)).toggleStyle(.checkbox)
                .disabled(merge.hdr.deghost == .none)
            if let ev = merge.report["evRange"] {
                Text("Exposure range: \(ev) EV").font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            }
        }
    }

    private func panoOptions(_ kind: PhotoMergeKind) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Panorama Options").font(.subheadline.bold())
            Text("Select Projection")
            Toggle("Auto Select Projection", isOn: panoBinding(\.autoSelectProjection)).toggleStyle(.checkbox)
            Picker("Projection", selection: Binding(
                get: { merge.pano.autoSelectProjection ? (merge.autoProjection ?? merge.pano.projection) : merge.pano.projection },
                set: { merge.pano.projection = $0; merge.pano.autoSelectProjection = false; merge.refreshPreview() })) {
                ForEach(PanoMergeOptions.Projection.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.radioGroup).labelsHidden()
            HStack {
                Text("Boundary Warp")
                Spacer()
                Text("\(Int(merge.pano.boundaryWarp.rounded()))").monospacedDigit()
            }
            .padding(.top, 6)
            Slider(value: Binding(get: { merge.pano.boundaryWarp }, set: { merge.pano.boundaryWarp = $0.rounded() }), in: 0...100,
                   onEditingChanged: { editing in if !editing { merge.refreshPreview() } })
            Toggle("Fill Edges", isOn: panoBinding(\.fillEdges)).toggleStyle(.checkbox)
            Toggle("Auto Crop", isOn: panoBinding(\.autoCrop)).toggleStyle(.checkbox)
            Toggle("Auto Settings", isOn: panoBinding(\.autoSettings)).toggleStyle(.checkbox)
            if kind == .hdrPano {
                Text("Each bracket is merged to HDR first (Auto Align on, Deghost: \(merge.hdr.deghost.label)).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func hdrBinding<T>(_ k: WritableKeyPath<HDRMergeOptions, T>) -> Binding<T> {
        Binding(get: { merge.hdr[keyPath: k] }, set: { merge.hdr[keyPath: k] = $0; merge.refreshPreview() })
    }

    private func panoBinding<T>(_ k: WritableKeyPath<PanoMergeOptions, T>) -> Binding<T> {
        Binding(get: { merge.pano[keyPath: k] }, set: { merge.pano[keyPath: k] = $0; merge.refreshPreview() })
    }
}

/// Photo ▸ Photo Merge: HDR… ⌃H, Panorama… ⌃M, HDR Panorama…, as Lightroom's menu. The ⇧
/// versions (⇧⌃H, ⇧⌃M: merge without the dialog, with the last settings) are keys only, as there.
struct PhotoMergeMenu: View {
    let model: LibraryModel
    var body: some View {
        let enough = model.selection.count >= 2 || model.selection.first.flatMap { model.stack($0)?.collapsed } == true
        Button("HDR…") { PhotoMergeController.shared.open(.hdr, model: model) }
            .keyboardShortcut("h", modifiers: .control).disabled(!enough)
        Button("Panorama…") { PhotoMergeController.shared.open(.pano, model: model) }
            .keyboardShortcut("m", modifiers: .control).disabled(!enough)
        Button("HDR Panorama…") { PhotoMergeController.shared.open(.hdrPano, model: model) }.disabled(!enough)
    }
}
