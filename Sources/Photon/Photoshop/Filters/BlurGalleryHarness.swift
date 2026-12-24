import AppKit
import PhotonCore

/// --ps-blur field|iris|tilt|spin|path|edit, then in order: --ps-blur-click x,y · --ps-blur-drag x0,y0,x1,y1 · --ps-blur-ring degrees ·
/// --ps-blur-part irisLine|irisDot0…3|irisSquare|irisInner|tiltSharp|tiltFade|tiltTurn|spinCentre|shapeStart|shapeEnd|shapeBoth,x1,y1 (from where the handle is; shapes turn Edit Blur Shapes on) · --ps-blur-opt x,y (⌥-click) · --ps-blur-cmd x0,y0,x1,y1 (⌘-drag) · --ps-blur-double x,y ·
/// --ps-blur-key return|esc|delete|h · --ps-blur-set key=value. Commits at the end unless --ps-blur-keep.
@MainActor enum BlurGalleryHarness {
    static func run(_ a: [String], session: DocumentSession) {
        guard let i = a.firstIndex(of: "--ps-blur"), i + 1 < a.count, let doc = session.active else { return }
        if let name = a.firstIndex(of: "--ps-blur-layer").map({ a[$0 + 1] }), let l = doc.document.layers.first(where: { $0.name == name }) { doc.select([l.id]) }
        if a[i + 1] == "edit" {
            if let l = doc.activeLayer, let k = l.filters.lastIndex(where: { $0.kind == .blurGallery }) { SmartFilterDialog.edit(layer: l.id, index: k, in: doc) }
        } else if let k = BlurGallerySession.Kind(rawValue: a[i + 1]) { BlurGalleryWorkspace.begin(k, doc) }
        guard let s = BlurGalleryWorkspace.session(doc) else { print("ps-blur: can't start on", doc.activeLayer?.name ?? "-"); return }
        let h = BlurGalleryToolHandler.shared
        func ev(_ p: CGPoint, _ m: NSEvent.ModifierFlags = [], clicks: Int = 1) -> CanvasEvent { CanvasEvent(point: p, viewPoint: p, modifiers: m, clickCount: clicks) }
        func drag(_ p: [CGPoint], _ m: NSEvent.ModifierFlags = [], clicks: Int = 1) {
            h.down(ev(p[0], m, clicks: clicks), doc: doc, session: session)
            print("ps-blur: grabbed", s.drag.map { "\($0.part)" } ?? "nothing")
            for q in p.dropFirst() { h.drag(ev(q, m.intersection(.shift)), doc: doc, session: session) }
            h.up(ev(p.last!), doc: doc, session: session)
        }
        for (j, arg) in a.enumerated() where j + 1 < a.count {
            let n = a[j + 1].split(separator: ",").compactMap { Double($0) }
            switch arg {
            case "--ps-blur-click" where n.count == 2: drag([CGPoint(x: n[0], y: n[1])])
            case "--ps-blur-drag" where n.count == 4: drag((0...6).map { let t = Double($0) / 6; return CGPoint(x: n[0] + (n[2] - n[0]) * t, y: n[1] + (n[3] - n[1]) * t) })
            case "--ps-blur-opt" where n.count == 2: drag([CGPoint(x: n[0], y: n[1])], .option)
            case "--ps-blur-double" where n.count == 2: drag([CGPoint(x: n[0], y: n[1])], clicks: 2)
            case "--ps-blur-cmd" where n.count == 4: drag([CGPoint(x: n[0], y: n[1]), CGPoint(x: n[2], y: n[3])], .command)
            case "--ps-blur-ring" where n.count == 1:
                guard let c = s.pins.first(where: { $0.id == s.selected })?.at else { continue }
                let r = BlurGallerySession.ring * handleRadius(doc) / 8
                drag((0...24).map { let t = n[0] * .pi / 180 * Double($0) / 24; return CGPoint(x: c.x + r * cos(t), y: c.y + r * sin(t)) })
            case "--ps-blur-part" where n.count == 2:
                let name = String(a[j + 1].prefix { $0 != "," })
                var from: CGPoint?
                if name == "spinCentre", let k = s.spin {
                    drag([s.canvas(k.x, k.y), CGPoint(x: n[0], y: n[1])], .option); continue
                }
                if name.hasPrefix("shape"), let p = s.path {
                    s.shapes = true
                    if let from = s.shape(p, end: name != "shapeStart") { drag([from, CGPoint(x: n[0], y: n[1])], name == "shapeBoth" ? .shift : []) }
                    continue
                }
                if let i = s.ellipse {
                    switch name {
                    case "irisLine": from = s.irisPoint(i, 0.35)
                    case "irisSquare": from = s.irisPoint(i, BlurGallerySession.square)
                    case "irisInner": from = s.irisPoint(i, .pi / 4, i.inner)
                    default: from = name.last.flatMap { Int(String($0)) }.map { s.irisPoint(i, Double($0) * .pi / 2) }
                    }
                } else if let t = s.tilt {
                    let c = s.canvas(t.x, t.y)
                    from = name == "tiltTurn" ? s.turned(0, t.sharp, t.angle, about: c) : s.turned(0.2, name == "tiltSharp" ? t.sharp : t.fade, t.angle, about: c)
                }
                if let from { drag([from, CGPoint(x: (from.x + n[0]) / 2, y: (from.y + n[1]) / 2), CGPoint(x: n[0], y: n[1])]) }
            case "--ps-blur-set":
                let kv = a[j + 1].split(separator: "=").map(String.init)
                if kv.count == 2, let v = Double(kv[1]) { BlurGalleryWorkspace.change(doc) { if kv[0] == "blur" { $0.blur = v } else { $0.filter[kv[0]] = v } } }
            case "--ps-blur-key":
                if let c: UInt16 = ["return": 36, "esc": 53, "delete": 51, "h": 4][a[j + 1]],
                   let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: c) {
                    _ = h.key(e, doc: doc, session: session)
                }
            default: break
            }
        }
        print("ps-blur:", SmartFilterParams.describe(s.filter).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
        if BlurGalleryWorkspace.isActive(doc), !a.contains("--ps-blur-keep") { BlurGalleryWorkspace.commit(doc) }
        print("ps-blur: open \(BlurGalleryWorkspace.isActive(doc)) filters", doc.activeLayer?.filters.map(\.kind.label) ?? [], "history", doc.historyLabels.suffix(3))
    }
}
