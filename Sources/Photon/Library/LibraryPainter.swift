import AppKit
import PhotonCore
import SwiftUI

/// Lightroom's Painter (Metadata ▸ Enable Painting, ⌥⌘K, or the spray can in the Grid's toolbar):
/// click a photo in the Grid, or drag across several, to put on it what the toolbar's Paint menu
/// says. With ⌥ it's an eraser and takes it off again. A whole drag is one step for ⌘Z. Esc, Done
/// or another click on the can puts it down.
///
/// Marks (keywords, label, flag, rating, the Quick Collection) change as the pointer passes; the
/// develop settings, turns and a target collection are written once, when the button is let go.
@MainActor @Observable final class LibraryPainter {
    /// The Paint menu, in Lightroom's order.
    enum Paint: String, CaseIterable, Identifiable {
        case keywords = "Keywords", label = "Label", flag = "Flag", rating = "Rating"
        case metadata = "Metadata", settings = "Settings", rotation = "Rotation", target = "Target Collection"
        var id: String { rawValue }
    }

    enum Turn: String, CaseIterable, Identifiable {
        case left = "Rotate Left", right = "Rotate Right"
        var id: String { rawValue }
    }

    var isOn = false
    var paint = Paint.keywords
    /// As typed in the Keywording panel: commas between, "Places > Dubai" nests.
    var keywords = ""
    var label = ColorLabel.red
    var flag = PhotoFlag.pick
    var rating = 5
    /// The metadata preset Metadata puts on.
    var metadataPreset: String?
    /// The develop preset Settings puts on.
    var preset: UUID?
    var turn = Turn.right

    private struct Stroke {
        let erase: Bool
        /// Steps counted before it: what's later is the stroke's.
        let start: Int
        let order: [URL]
        /// The keywords it paints.
        var names: [String] = []
        /// The metadata preset it paints.
        var preset: MetadataPreset?
        var photos: [PhotoItem] = []
        var done: Set<URL> = []
    }
    @ObservationIgnored private var stroke: Stroke?
    var isPainting: Bool { stroke != nil }

    /// Painting works on the Grid's photos only.
    func isActive(_ m: LibraryModel) -> Bool { isOn && m.module == .library && m.viewLayout == .grid && m.isolatedPhoto == nil }

    func toggle(_ m: LibraryModel) {
        if isActive(m) { isOn = false; return }
        if m.module != .library || m.viewLayout != .grid { m.goToGrid() }
        isOn = true
    }

    var presets: [Preset] { Preset.builtIns + PresetLibrary.shared.presets }

    /// Why a stroke would do nothing; nil when it can paint.
    func problem(erase: Bool) -> String? {
        switch paint {
        case .keywords: LibraryMetadata.parseKeywords(keywords).isEmpty ? "Type the keywords to paint in the toolbar first" : nil
        case .metadata: MetadataPresetList.shared.named(metadataPreset) == nil ? "Choose the metadata preset to paint in the toolbar first" : nil
        case .settings: erase ? "Develop settings can't be erased: use ⌘Z, or Reset" : presets.contains { $0.id == preset } ? nil : "Choose the preset to paint in the toolbar first"
        default: nil
        }
    }

    // MARK: A stroke

    /// The button went down. False when there's nothing to paint with (it says why).
    @discardableResult
    func begin(erase: Bool, model m: LibraryModel) -> Bool {
        end(model: m)
        if let why = problem(erase: erase) { m.catalog.showToast(why, seconds: 3); return false }
        if m.isChanging { m.endChange() }
        // (new keywords go in the Keyword List once, before the stroke's own step)
        let names = paint != .keywords ? [] : erase ? LibraryMetadata.parseKeywords(keywords).map { Self.last($0) } : m.keywords.take(keywords, model: m)
        let words = paint == .metadata ? MetadataPresetList.shared.named(metadataPreset).map { erase ? $0 : m.ready($0) } : nil
        stroke = Stroke(erase: erase, start: StepClock.now, order: m.visibleItems.map(\.id), names: names, preset: words)
        return true
    }

    /// The keyword itself of "Places > Dubai".
    private static func last(_ s: String) -> String {
        s.split(separator: ">").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? s
    }

    /// The pointer is on a photo: each is painted once a stroke, however often it's crossed.
    func paint(_ item: PhotoItem, model m: LibraryModel) {
        guard var s = stroke, s.done.insert(item.id).inserted else { return }
        s.photos.append(item)
        stroke = s
        let was = m.metadata(item.id)
        var now = was
        switch paint {
        case .keywords:
            if s.erase {
                let gone = Set(s.names.map { $0.lowercased() })
                now.keywords.removeAll { gone.contains($0.lowercased()) }
            } else { now.keywords += s.names }
        case .label: now.label = s.erase ? .none : label
        case .flag: now.flag = s.erase ? .none : flag
        case .rating: now.rating = s.erase ? 0 : rating
        case .metadata: if let p = s.preset { now = s.erase ? p.off(was) : p.on(was) }
        case .target where m.collections.target == nil: now.quick = !s.erase
        case .target, .settings, .rotation: return
        }
        if let f = m.changeMarks([(item, now)], name: "Paint \(paint.rawValue)") { m.alert = f }
    }

    /// The button came up: the stroke becomes one step.
    func end(model m: LibraryModel) {
        guard let s = stroke else { return }
        stroke = nil
        guard !s.photos.isEmpty else { return }
        let ids = s.photos.map(\.id)
        var what = ""
        switch paint {
        case .keywords: what = (s.erase ? "Erased " : "Painted ") + s.names.joined(separator: ", ")
        case .label: what = s.erase ? "Label erased" : "Painted \(label.label)"
        case .flag: what = s.erase ? "Flag erased" : "Painted \(flag.label)"
        case .rating: what = s.erase ? "Rating erased" : rating == 0 ? "Painted no stars" : "Painted \(String(repeating: "★", count: rating))"
        case .metadata: what = (s.erase ? "Erased " : "Painted ") + "“\(s.preset?.name ?? "")”"
        case .settings:
            guard let p = presets.first(where: { $0.id == preset }) else { return }
            m.changeEach(Set(ids), label: p.name) { _, e in p.apply(to: e) }
            what = "Painted \(p.name)"
        case .rotation:
            let right = (turn == .right) != s.erase
            m.rotate(s.photos, clockwise: right)
            what = right ? "Rotated right" : "Rotated left"
        case .target:
            m.collections.putInTarget(s.photos, on: !s.erase, model: m)
            what = (s.erase ? "Removed from " : "Added to ") + (m.collections.target.map { "“\($0.name)”" } ?? "the Quick Collection")
        }
        m.joinMarks(after: s.start, name: "Paint \(paint.rawValue)")
        m.catalog.showToast(what + (ids.count > 1 ? " (\(ids.count) photos)" : ""))
        m.keepCurrentVisible(order: s.order)
    }
}

extension LibraryModel {
    /// Turns photos 90°, one step for all of them (⌘[ and ⌘] turn the open one).
    func rotate(_ photos: [PhotoItem], clockwise: Bool) {
        let byID = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        changeEach(Set(byID.keys), label: clockwise ? "Rotate Right" : "Rotate Left") { id, e in
            guard let item = byID[id] else { return e }
            // the photo's size only matters to guides and masks: without them its file isn't decoded
            if e.guides.isEmpty, e.layers.isEmpty, let s = SourceImage.orientedSize(item.master) { return e.rotated(clockwise: clockwise, sourceSize: s) }
            guard let src = try? SourceImage(url: item.master, isRAW: item.isRAW) else { return e }
            var r = e.rotated(clockwise: clockwise, sourceSize: src.size)
            let u = e.transform.upright.mode
            if !r.guides.isEmpty, u == .guided || (u == .off && !e.transform.isIdentity) { r = Upright.choose(.guided, r, src) }
            return r
        }
        if let c = currentID, byID[c] != nil { selectedGuide = nil }
    }
}

// MARK: The spray can

/// The Painter's icon and cursors, drawn here.
@MainActor enum PainterArt {
    /// A spray can leaning left with its mist, in a 22 × 22 box; the nozzle is at the top left.
    private static func draw(_ color: NSColor) {
        color.set()
        let t = NSAffineTransform()
        t.translateX(by: 13.5, yBy: 9); t.rotate(byDegrees: -18)
        let body = NSBezierPath(roundedRect: NSRect(x: -4.5, y: -7.5, width: 9, height: 12), xRadius: 1.6, yRadius: 1.6)
        body.append(NSBezierPath(roundedRect: NSRect(x: -3, y: 5.2, width: 6, height: 1.8), xRadius: 0.8, yRadius: 0.8))
        body.append(NSBezierPath(rect: NSRect(x: -1.6, y: 7.4, width: 3.2, height: 2.6)))
        body.transform(using: t as AffineTransform)
        body.fill()
        for (x, y) in [(7.5, 19.0), (4.6, 20.6), (4.9, 17.4), (1.8, 19.2), (2.2, 15.6)] {
            NSBezierPath(ovalIn: NSRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6)).fill()
        }
    }

    static let icon: NSImage = {
        let i = NSImage(size: NSSize(width: 22, height: 22), flipped: false) { _ in draw(.black); return true }
        i.isTemplate = true
        return i
    }()

    /// White with a dark edge, to read on any photo.
    private static func outlined(_ size: NSSize, _ body: @escaping (NSColor) -> Void) -> NSImage {
        NSImage(size: size, flipped: false) { _ in
            for (x, y) in [(-1, 0), (1, 0), (0, -1), (0, 1)] as [(CGFloat, CGFloat)] {
                NSGraphicsContext.saveGraphicsState()
                let t = NSAffineTransform(); t.translateX(by: x, yBy: y); t.concat()
                body(.black)
                NSGraphicsContext.restoreGraphicsState()
            }
            body(.white)
            return true
        }
    }

    static let paint = NSCursor(image: outlined(NSSize(width: 24, height: 24)) { draw($0) }, hotSpot: NSPoint(x: 4, y: 5))

    static let erase: NSCursor = {
        let size = NSSize(width: 24, height: 24)
        return NSCursor(image: outlined(size) { c in
            let t = NSAffineTransform()
            t.translateX(by: 12, yBy: 12); t.rotate(byDegrees: -45)
            let p = NSBezierPath(roundedRect: NSRect(x: -4, y: -9, width: 8, height: 6), xRadius: 1.5, yRadius: 1.5)
            p.append(NSBezierPath(roundedRect: NSRect(x: -4, y: -1.8, width: 8, height: 10.5), xRadius: 1.2, yRadius: 1.2))
            p.transform(using: t as AffineTransform)
            c.set(); p.fill()
        }, hotSpot: NSPoint(x: 6, y: 18))
    }()
}

// MARK: The toolbar

/// The Painter in the Grid's toolbar: the can, and with it in hand the Paint menu, what it paints
/// and Done.
struct PainterBar: View {
    let model: LibraryModel

    var body: some View {
        @Bindable var p = model.painter
        HStack(spacing: 8) {
            Button { p.toggle(model) } label: { Image(nsImage: PainterArt.icon).renderingMode(.template).resizable().frame(width: 17, height: 17) }
                .buttonStyle(.borderless)
                .foregroundStyle(p.isOn ? Color.accentColor : .secondary)
                .help(p.isOn ? "Put the Painter down (Esc)" : "Painter: click or drag across photos to put keywords, a rating or settings on them (⌥⌘K)")
            if p.isOn {
                Text("Paint:").font(.caption).foregroundStyle(.secondary)
                Picker("", selection: $p.paint) { ForEach(LibraryPainter.Paint.allCases) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().fixedSize()
                value(p)
                Button("Done") { p.isOn = false }.help("Puts the Painter down (Esc)")
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder private func value(_ painter: LibraryPainter) -> some View {
        @Bindable var p = painter
        switch p.paint {
        case .keywords:
            TextField("Keywords, commas between", text: $p.keywords).textFieldStyle(.roundedBorder).frame(minWidth: 90, idealWidth: 190, maxWidth: 240)
            Menu("") {
                let s = model.keywords.sets.sets
                Section(s.current.name) {
                    ForEach(Array(s.current.keywords.enumerated()), id: \.offset) { _, k in if !k.isEmpty { Button(k) { p.keywords = k } } }
                }
                if !s.shortcut.isEmpty { Section("Keyword Shortcut") { let k = s.shortcut.joined(separator: ", "); Button(k) { p.keywords = k } } }
            }
            .menuStyle(.borderlessButton).frame(width: 14).help("A keyword of the keyword set shown, or the keyword shortcut")
        case .label:
            Picker("", selection: $p.label) { ForEach(ColorLabel.allCases.filter { $0 != .none } + [.none], id: \.self) { Text($0 == .none ? "None" : $0.label).tag($0) } }.labelsHidden().fixedSize()
        case .flag:
            Picker("", selection: $p.flag) {
                Text("Flagged").tag(PhotoFlag.pick); Text("Unflagged").tag(PhotoFlag.none); Text("Rejected").tag(PhotoFlag.reject)
            }.labelsHidden().fixedSize()
        case .rating:
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { n in
                    Image(systemName: n <= p.rating ? "star.fill" : "star").font(.system(size: 10)).foregroundStyle(n <= p.rating ? .white : .secondary)
                        .contentShape(Rectangle()).onTapGesture { p.rating = p.rating == n ? 0 : n }
                }
            }
            .help("The stars to paint; click the last one again for none")
        case .metadata:
            MetadataPresetPicker(chosen: $p.metadataPreset, none: "Choose a Preset").labelsHidden().frame(maxWidth: 200)
        case .settings:
            Picker("", selection: $p.preset) {
                Text("Choose a Preset").tag(UUID?.none)
                ForEach(p.presets) { Text($0.name).tag(UUID?.some($0.id)) }
            }.labelsHidden().frame(maxWidth: 200)
        case .rotation:
            Picker("", selection: $p.turn) { ForEach(LibraryPainter.Turn.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().fixedSize()
        case .target:
            Text(model.collections.target.map(\.name) ?? "Quick Collection").font(.caption).lineLimit(1)
        }
    }
}
