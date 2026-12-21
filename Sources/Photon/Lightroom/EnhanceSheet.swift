import AppKit
import PhotonCore
import SwiftUI

/// Photo ▸ Enhance… (⌃⌥I), Lightroom Classic's Enhance dialog: a 100 % preview loupe (drag to look
/// around, press and hold to see the photo before), Denoise with its Amount, Raw Details, Super
/// Resolution, Create Stack and the estimated time. Enhance writes the new photo beside each
/// selected one, adds it to the library next to it (stacked when asked) and selects it.
@MainActor @Observable
final class EnhanceSession {
    let targets: [PhotoItem]
    /// What the first photo can take (the dialog's checkboxes follow it, as Lightroom's do).
    let availability: EnhanceAvailability
    var options: EnhanceOptions {
        didSet {
            guard options != oldValue else { return }
            Self.remember(options)
            if options.denoise != oldValue.denoise || options.superResolution != oldValue.superResolution || options.rawDetails != oldValue.rawDetails {
                schedulePreview()
            }
        }
    }
    /// Where the loupe looks (0…1 of the upright photo).
    var center = CGPoint(x: 0.5, y: 0.5)
    var before: CGImage?
    var after: CGImage?
    var previewing = false
    var previewNote: String?
    /// Press and hold in the loupe: the photo before.
    var showingBefore = false
    var running = false
    var progress = 0.0
    var stage = ""
    @ObservationIgnored var cancelFlag = CancelFlag()
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    /// The loupe's size in pixels.
    static let loupe = CGSize(width: 400, height: 400)

    final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var isSet: Bool { lock.withLock { on } }
        func set() { lock.withLock { on = true } }
    }

    /// The first photo's settings, for the loupe (its lens profile and exposure).
    let previewSettings: EditSettings

    init(targets: [PhotoItem], previewSettings: EditSettings) {
        self.targets = targets
        self.previewSettings = previewSettings
        let first = targets.first
        availability = first.map { Enhance.availability($0.master, isRAW: $0.isRAW) }
            ?? EnhanceAvailability(denoise: false, rawDetails: false, superResolution: false, note: nil)
        var o = Self.remembered()
        if !availability.denoise { o.denoise = false }
        if !availability.rawDetails { o.rawDetails = false }
        if !availability.superResolution { o.superResolution = false }
        options = o
    }

    // MARK: Remembered choices (Lightroom keeps the last ones)

    static func remembered() -> EnhanceOptions {
        let d = UserDefaults.standard
        guard let data = d.data(forKey: "lr.enhanceOptions"), let o = try? JSONDecoder().decode(EnhanceOptions.self, from: data) else {
            return EnhanceOptions()
        }
        return o
    }

    static func remember(_ o: EnhanceOptions) {
        guard !LRSystem.harness, let data = try? JSONEncoder().encode(o) else { return }
        UserDefaults.standard.set(data, forKey: "lr.enhanceOptions")
    }

    // MARK: What the dialog shows

    var fitted: EnhanceOptions { options.fitted(isRAW: targets.first?.isRAW ?? false) }

    /// Models the chosen options need that aren't installed.
    var missingModels: [EnhanceModelKind] {
        var m: [EnhanceModelKind] = []
        if fitted.denoise, !EnhanceModels.isInstalled(.denoise) { m.append(.denoise) }
        if fitted.superResolution, !EnhanceModels.isInstalled(.superResolution) { m.append(.superResolution) }
        return m
    }

    var canEnhance: Bool { !fitted.isEmpty && missingModels.isEmpty && !running && availability.any }

    var estimatedTime: String {
        let mps = targets.map { t -> Double in
            let s = t.isRAW ? Enhance.rawSize(t.master) : SourceImage.orientedSize(t.master)
            return s.map { Double($0.width * $0.height) / 1e6 } ?? 24
        }
        return Enhance.estimatedTimeText(Enhance.estimatedSeconds(megapixels: mps, options: fitted))
    }

    // MARK: Preview

    func schedulePreview(delay: Duration = .milliseconds(150)) {
        previewTask?.cancel()
        guard let item = targets.first else { return }
        let o = fitted, c = center
        if o.isEmpty { after = nil; before = nil; previewNote = nil; return }
        if !missingModels.isEmpty {
            previewNote = missingModels.map { "The \($0.label) model isn't installed." }.joined(separator: " ") + " " + EnhanceModels.installHint
        } else {
            previewNote = nil
        }
        let settings = previewSettings
        let missing = !missingModels.isEmpty
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.previewing = true
            // without the models the loupe still shows the photo (Raw Details needs none)
            var po = o
            if missing { po.denoise = false; po.superResolution = false }
            let r = await Task.detached(priority: .userInitiated) {
                Result { try Enhance.preview(photo: item.master, isRAW: item.isRAW, settings: settings, options: po, center: c, size: Self.loupe) }
            }.value
            guard !Task.isCancelled else { return }
            self.previewing = false
            switch r {
            case .success(let p): self.before = p.before; self.after = p.after
            case .failure(let e): self.previewNote = e.localizedDescription
            }
        }
    }

    /// The loupe was dragged by `d` points: look at another part of the photo.
    func pan(by d: CGSize) {
        guard let item = targets.first, let full = item.isRAW ? Enhance.rawSize(item.master) : SourceImage.orientedSize(item.master) else { return }
        let k: CGFloat = fitted.superResolution ? 0.5 : 1
        center.x = min(1, max(0, center.x - d.width * k / full.width))
        center.y = min(1, max(0, center.y - d.height * k / full.height))
        schedulePreview(delay: .zero)
    }

    // MARK: Enhance

    func run(model: LibraryModel, done: @escaping @MainActor () -> Void) {
        guard canEnhance else { NSSound.beep(); return }
        running = true
        let o = fitted
        let flag = CancelFlag()
        cancelFlag = flag
        let jobs: [(PhotoItem, EditSettings, LibraryMetadata)] = targets.map { ($0, model.settings(for: $0.id), model.metadata($0.id)) }
        model.flushSaves()
        Task { [weak self] in
            var made: [(PhotoItem, URL, LibraryMetadata, LibraryMetadata)] = []
            var failure: String?
            for (n, (item, e, meta)) in jobs.enumerated() {
                let avail = Enhance.availability(item.master, isRAW: item.isRAW)
                var oo = o.fitted(isRAW: item.isRAW)
                if !avail.superResolution { oo.superResolution = false }
                if oo.isEmpty || !avail.any { continue }
                let label = jobs.count > 1 ? "\(n + 1) of \(jobs.count): " : ""
                let total = Double(jobs.count)
                let r = await Task.detached(priority: .userInitiated) {
                    Result {
                        try Enhance.enhance(photo: item.master, isRAW: item.isRAW, settings: e, options: oo, progress: { p in
                            Task { @MainActor in
                                self?.stage = label + p.stage + "…"
                                self?.progress = (Double(n) + p.fraction) / total
                            }
                        }, cancelled: { flag.isSet })
                    }
                }.value
                switch r {
                case .success(let res):
                    do {
                        try Sidecar.save(Enhance.settings(from: e, options: oo), snapshots: [], for: res.output)
                        let (orig, new) = Enhance.metadata(original: meta, stack: oo.createStack, stackID: UUID().uuidString)
                        try Sidecar.saveMetadata(new.isEmpty ? nil : new, for: res.output)
                        made.append((item, res.output, orig, new))
                    } catch { failure = error.localizedDescription }
                case .failure(let err):
                    if err is CancellationError { failure = nil } else { failure = err.localizedDescription }
                }
                if flag.isSet || failure != nil { break }
            }
            guard let self else { return }
            self.running = false
            if !made.isEmpty {
                model.add(made.map { PhotoItem(master: $0.1) })
                // each new photo sits beside its original (where the folder's name order puts it)
                for m in made {
                    guard let i = model.items.firstIndex(where: { $0.master == m.1 }) else { continue }
                    let it = model.items.remove(at: i)
                    let at = model.items.firstIndex { $0.master == m.0.master } ?? model.items.endIndex
                    model.items.insert(it, at: at)
                }
                let stacked = made.filter { $0.2.stack != nil }.map { ($0.0, $0.2) }
                if !stacked.isEmpty, let f = model.catalog.set(stacked) { model.alert = f }
                model.catalog.showToast(made.count == 1 ? "Enhanced “\(made[0].1.lastPathComponent)”" : "Enhanced \(made.count) photos")
                if LRSystem.harness { for m in made { print("enhanced:", m.1.lastPathComponent, "stack:", m.3.stack.map { "\($0.id.prefix(4))\($0.top ? " top" : "")" } ?? "-") } }
            }
            if let failure { model.alert = failure }
            done()
        }
    }
}

extension LibraryModel {
    /// Photo ▸ Enhance… (⌃⌥I) on the selected photos.
    func openEnhance() {
        let t = libraryTargets.isEmpty ? [current].compactMap { $0 } : libraryTargets
        guard !t.isEmpty else { NSSound.beep(); return }
        let s = EnhanceSession(targets: t, previewSettings: settings(for: t[0].id))
        enhance = s
        s.schedulePreview(delay: .zero)
    }
}

struct EnhanceSheet: View {
    @Bindable var model: LibraryModel
    @Bindable var session: EnhanceSession
    @Environment(\.dismiss) private var dismiss
    @State private var drag: CGSize = .zero

    var body: some View {
        let a = session.availability
        VStack(alignment: .leading, spacing: 14) {
            Text("Enhance").font(.headline)
            HStack(alignment: .top, spacing: 18) {
                loupe
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Denoise", isOn: $session.options.denoise).disabled(!a.denoise || session.running)
                    HStack(spacing: 8) {
                        Text("Amount").foregroundStyle(session.fitted.denoise ? .primary : .secondary).fixedSize()
                        Slider(value: Binding(get: { session.options.amount }, set: { session.options.amount = $0.rounded() }), in: 0...100) { editing in
                            if !editing { session.schedulePreview() }
                        }
                        .frame(width: 130)
                        Text("\(Int(session.options.amount))").monospacedDigit().frame(width: 28, alignment: .trailing)
                    }
                    .disabled(!session.fitted.denoise || session.running)
                    .padding(.leading, 20)
                    // Denoise includes Raw Details: ticked and locked while it's on, as in Lightroom
                    Toggle("Raw Details", isOn: Binding(get: { session.fitted.rawDetails }, set: { session.options.rawDetails = $0 }))
                        .disabled(!a.rawDetails || session.options.denoise || session.running)
                    Toggle("Super Resolution", isOn: $session.options.superResolution).disabled(!a.superResolution || session.running)
                    Divider()
                    Toggle("Create Stack", isOn: $session.options.createStack).disabled(session.running)
                    Text(session.estimatedTime).font(.callout).foregroundStyle(.secondary)
                    if let n = a.note { Text(n).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    if let n = session.previewNote { Text(n).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                    if session.targets.count > 1 { Text("\(session.targets.count) photos").font(.caption).foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                }
                .toggleStyle(.checkbox)
                .frame(width: 250, alignment: .leading)
            }
            if session.running {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: session.progress)
                    Text(session.stage).font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    if session.running { session.cancelFlag.set() } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                Button("Enhance") { session.run(model: model) { model.enhance = nil } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!session.canEnhance)
            }
        }
        .padding(20)
        .frame(width: 720)
        .background(Color(nsColor: .windowBackgroundColor))     // also what harness snapshots of the sheet see
    }

    /// The 100 % loupe: drag to move around, press and hold for the photo before.
    private var loupe: some View {
        let img = session.showingBefore ? session.before : (session.after ?? session.before)
        return ZStack {
            Rectangle().fill(Color.black)
            if let img {
                Image(decorative: img, scale: 1).resizable().interpolation(.none)
                    .aspectRatio(contentMode: .fit)
                    .offset(drag)
            }
            if session.previewing { ProgressView().controlSize(.small).padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing) }
            if session.showingBefore {
                Text("Before").font(.caption).padding(4).background(.black.opacity(0.6)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(6)
            }
        }
        .frame(width: EnhanceSession.loupe.width, height: EnhanceSession.loupe.height)
        .clipped()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { drag = $0.translation }
            .onEnded { v in drag = .zero; session.pan(by: v.translation) })
        .onLongPressGesture(minimumDuration: 0.15, perform: {}, onPressingChanged: { session.showingBefore = $0 })
        .help("Drag to look around the photo; press and hold to see it before.")
    }
}
