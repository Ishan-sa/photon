import AppKit
import PhotonCore
import SwiftUI

// Owner: type agent. Horizontal/Vertical Type (T), on-canvas editing, Character & Paragraph panels, Type menu.
//
// Click: new point text (the click is the first baseline); on a path that shows, type along it, and
// inside a closed one, type that fills it (Type/TypeOnPath.swift; ⇧ makes ordinary type there). Drag: a paragraph box. Click on a text
// layer: edit it (⇧-click makes new text there instead). While editing: click/drag selects, double
// click a word, triple a line, four times the paragraph; drag the box handles to resize a paragraph
// box; a click outside commits. See `TypeEditor` for the keyboard.

final class TypeToolHandler: CanvasToolHandler {
    static let shared = TypeToolHandler()

    private enum Drag {
        case create(start: CGPoint, path: TypeOnPath.Target?)
        case select
        case resize(handle: Int, start: TextContent, startPoint: CGPoint)
        case none
    }
    private var drag: Drag = .none

    private var editor: TypeEditor { .shared }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let ed = editor
        if ed.isEditing(doc) {
            ed.focus()
            if let h = handle(at: e.viewPoint, doc: doc), let t = ed.content {
                drag = .resize(handle: h, start: t, startPoint: e.point)
                return
            }
            let slack = 6 / max(doc.mapping.scale, 0.0001)
            if let i = ed.index(atCanvas: e.point, slack: slack) {
                ed.click(at: i, count: e.clickCount, extend: e.modifiers.contains(.shift))
                drag = .select
                return
            }
            ed.commit()            // a click outside the text commits (Photoshop)
            drag = .none
            return
        }
        if !session.tool.isTypeMask, !e.modifiers.contains(.shift), let hit = ed.textLayer(at: e.point, in: doc) {
            ed.startEditing(hit.id, in: doc, at: hit.index, selectAll: e.clickCount >= 2)
            drag = .select
            return
        }
        drag = .create(start: e.point, path: e.modifiers.contains(.shift) ? nil : TypeOnPath.target(at: e.viewPoint, doc: doc))
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        switch drag {
        case .create(let s, _):
            let threshold = 4 / max(doc.mapping.scale, 0.0001)
            guard editor.pendingBox != nil || hypot(e.point.x - s.x, e.point.y - s.y) > threshold else { return }
            var r = CGRect(x: min(s.x, e.point.x), y: min(s.y, e.point.y), width: abs(e.point.x - s.x), height: abs(e.point.y - s.y))
            if e.modifiers.contains(.option) {      // ⌥: from the centre
                r = CGRect(x: s.x - abs(e.point.x - s.x), y: s.y - abs(e.point.y - s.y), width: 2 * abs(e.point.x - s.x), height: 2 * abs(e.point.y - s.y))
            }
            editor.pendingBox = r
        case .select:
            editor.extendSelection(to: editor.nearestIndex(atCanvas: e.point))
        case .resize(let h, let start, let p0):
            resize(handle: h, start: start, from: p0, to: e.point, doc: doc)
        case .none: break
        }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        defer { drag = .none }
        guard case .create(let s, let path) = drag else { return }
        let vertical = session.tool.isVerticalType
        if let box = editor.pendingBox, box.width >= 4, box.height >= 4 {
            editor.pendingBox = nil
            editor.startNew(in: doc, at: s, box: box, vertical: vertical, mask: session.tool.isTypeMask)
        } else {
            editor.pendingBox = nil
            editor.startNew(in: doc, at: s, path: path, vertical: vertical, mask: session.tool.isTypeMask)
        }
    }

    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard editor.isEditing(doc) else { return false }
        switch event.keyCode {
        case 53: editor.cancel(); return true
        case 36, 76: editor.commit(); return true
        default:
            editor.focus()            // typing goes back to the text
            editor.textView?.keyDown(with: event)
            return true
        }
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? {
        AnyView(TypeOverlay(doc: doc, editor: editor, mapping: mapping))
    }

    var cursor: NSCursor {
        DocumentSession.shared.tool.isVerticalType ? .iBeamCursorForVerticalLayout : .iBeam
    }

    /// Photoshop's I-beam: with the dotted box where a click starts a new text layer, without it
    /// over existing text; a paragraph box's handle shows the resize arrow.
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if let v = c.viewPoint, let h = handle(at: v, doc: doc), let pts = Self.handlePoints(doc: doc, mapping: c.mapping) {
            let mid = CGPoint(x: pts.map(\.x).reduce(0, +) / 8, y: pts.map(\.y).reduce(0, +) / 8)
            return PSCursors.cursor(.scale(angle: PSCursorLogic.handleAngle(from: mid, to: pts[h]) % 180))
        }
        let over = !session.tool.isTypeMask && c.point.map { editor.textLayer(at: $0, in: doc) != nil } == true
        let path = over || editor.isEditing(doc) ? nil : c.viewPoint.flatMap { TypeOnPath.target(at: $0, doc: doc) }
        return c.standard(session.tool) { $0.overText = over; $0.overPath = path?.kind == .onPath; $0.insidePath = path?.kind == .inside }
    }

    // MARK: Paragraph box handles

    /// Handles 0…7 clockwise from the top-left, in view points.
    static func handlePoints(doc: DocumentModel, mapping m: CanvasMapping) -> [CGPoint]? {
        guard let t = TypeEditor.shared.content, t.isParagraph, let lay = TypeEditor.shared.currentLayout else { return nil }
        let A = t.transform.affine(content: lay.size)
        let w = lay.size.width, h = lay.size.height
        let pts = [CGPoint(x: 0, y: 0), CGPoint(x: w / 2, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: h / 2),
                   CGPoint(x: w, y: h), CGPoint(x: w / 2, y: h), CGPoint(x: 0, y: h), CGPoint(x: 0, y: h / 2)]
        return pts.map { m.toView($0.applying(A)) }
    }

    private func handle(at v: CGPoint, doc: DocumentModel) -> Int? {
        guard let pts = Self.handlePoints(doc: doc, mapping: doc.mapping) else { return nil }
        return pts.indices.first { hypot(pts[$0].x - v.x, pts[$0].y - v.y) < 7 }
    }

    /// Resizes the paragraph box by a handle; the opposite side stays put.
    private func resize(handle h: Int, start t: TextContent, from p0: CGPoint, to p: CGPoint, doc: DocumentModel) {
        guard let w0 = t.boxWidth, let h0 = t.boxHeight else { return }
        let size0 = CGSize(width: w0, height: h0)
        let inv = t.transform.affine(content: size0).inverted()
        let a = p0.applying(inv), b = p.applying(inv)
        let dx = b.x - a.x, dy = b.y - a.y
        var r = CGRect(origin: .zero, size: size0)
        if [0, 6, 7].contains(h) { r.origin.x += dx; r.size.width -= dx }
        if [2, 3, 4].contains(h) { r.size.width += dx }
        if [0, 1, 2].contains(h) { r.origin.y += dy; r.size.height -= dy }
        if [4, 5, 6].contains(h) { r.size.height += dy }
        r.size.width = max(r.size.width, 8); r.size.height = max(r.size.height, 8)
        if [0, 6, 7].contains(h) { r.origin.x = w0 - r.size.width }
        if [0, 1, 2].contains(h) { r.origin.y = h0 - r.size.height }
        TypeEditor.shared.editContent { c in
            c.boxWidth = Double(r.width); c.boxHeight = Double(r.height)
            c.transform = TextContent.moving(t.transform, contentPoint: r.origin, size: size0, to: .zero, size: r.size)
        }
    }
}

// MARK: - Overlay

/// The edited text's box, selection and caret (drawn from the renderer's own layout), and the
/// paragraph box being dragged out.
struct TypeOverlay: View {
    @Bindable var doc: DocumentModel
    @Bindable var editor: TypeEditor
    let mapping: CanvasMapping

    var body: some View {
        let _ = doc.followLive()
        let _ = doc.revision
        ZStack(alignment: .topLeading) {
            if editor.isEditing(doc), editor.isMask, let t = editor.content, let lay = editor.currentLayout { TypeMaskOverlay(doc: doc, mapping: mapping, text: t, layout: lay) }
            TypePathMarks(doc: doc, mapping: mapping, outline: true)
            if let r = editor.pendingBox {
                let pts = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map(mapping.toView)
                poly(pts).stroke(Color.black.opacity(0.6), style: StrokeStyle(lineWidth: 1))
                poly(pts).stroke(Color.white, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            if editor.isEditing(doc), let t = editor.content, let lay = editor.currentLayout {
                editing(t, lay)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func editing(_ t: TextContent, _ lay: TypeLayout) -> some View {
        let A = t.transform.affine(content: lay.size)
        let map: (CGPoint) -> CGPoint = { mapping.toView($0.applying(A)) }
        let box = [CGPoint.zero, CGPoint(x: lay.size.width, y: 0), CGPoint(x: lay.size.width, y: lay.size.height), CGPoint(x: 0, y: lay.size.height)].map(map)
        // the text's box: dashed for a paragraph box, a thin line for point text (type on a path has its path)
        if !t.isOnPath {
            poly(box).stroke(Color.black.opacity(0.45), lineWidth: 1)
            poly(box).stroke(t.isParagraph ? Color.white : PSLook.accent.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: t.isParagraph ? [3, 3] : []))
        }
        // selection
        let sel = editor.selection
        ForEach(Array(lay.selectionShapes(sel).enumerated()), id: \.offset) { _, r in
            poly(r.map(map)).fill(PSLook.accent.opacity(0.42))
        }
        // caret, blinking like a text field's
        if sel.length == 0 {
            let c = lay.caret(at: sel.location)
            let a = map(c.0), b = map(c.1)
            TimelineView(.periodic(from: .now, by: 0.5)) { tl in
                let since = tl.date.timeIntervalSince(editor.lastActivity)
                let on = since < 0.6 || Int(since / 0.5) % 2 == 0
                ZStack {
                    Path { p in p.move(to: a); p.addLine(to: b) }.stroke(on ? Color.white.opacity(0.8) : .clear, lineWidth: 3)
                    Path { p in p.move(to: a); p.addLine(to: b) }.stroke(on ? Color.black : .clear, lineWidth: 1.5)
                }
            }
        }
        if t.isParagraph, let pts = TypeToolHandler.handlePoints(doc: doc, mapping: mapping) {
            ForEach(pts.indices, id: \.self) { i in
                Rectangle().fill(Color.white).frame(width: 7, height: 7)
                    .overlay(Rectangle().stroke(Color.black.opacity(0.7), lineWidth: 1))
                    .position(pts[i])
            }
        }
        if lay.overflows, !t.isOnPath, let corner = box.dropFirst(2).first {
            // Photoshop's overflow mark: text that doesn't fit the box
            Image(systemName: "plus.square.fill").font(.system(size: 11)).foregroundStyle(.white, .red)
                .position(x: corner.x - 7, y: corner.y - 7)
        }
    }

    private func poly(_ pts: [CGPoint]) -> Path {
        Path { p in p.addLines(pts); p.closeSubpath() }
    }
}

// MARK: - Harness

extension PSHarness {
    /// --ps-type x,y,"text"[,size] · --ps-type-box x,y,w,h,"text" · --ps-type-set key=value (font, size, color, tracking, leading, alignment)
    ///   --ps-type-vertical (new text is vertical) · --ps-type-edit (stay in editing) · --ps-type-select a,b (selection while editing)
    ///   --ps-type-panels (show Character + Paragraph) · --ps-type-menu rasterize|workpath|shape|paragraph|point|vertical|horizontal
    ///   --ps-type-caret a[,b] (caret / selection while editing) · --ps-type-para key=value (the Paragraph
    ///   panel on the paragraphs the caret or selection touches: align, indent, right, first, before, after, hyphenate)
    ///   --ps-type-shortcut l|c|r|j|f (⇧⌘ key events into the text, as typed) · --ps-type-undo 1 (⌘Z in the text)
    ///   --ps-type-commit 1 (✓: ends editing; then --ps-type-para sets every paragraph of the selected layer)
    ///   `\n` in the text is a return.
    static func typeTool(_ a: [String], session: DocumentSession) async {
        TypeTools.install()
        if a.contains("--ps-type-panels") { TypeMenuActions.showPanel(PanelID.character); TypeMenuActions.showPanel(PanelID.paragraph) }
        let points = values(a, "--ps-type"), boxes = values(a, "--ps-type-box")
        let sets = values(a, "--ps-type-set"), menus = values(a, "--ps-type-menu")
        let pointer = values(a, "--ps-type-click") + values(a, "--ps-type-drag")
        guard !points.isEmpty || !boxes.isEmpty || !sets.isEmpty || !menus.isEmpty || !pointer.isEmpty || a.contains("--ps-type-edit")
                || !values(a, "--ps-type-para").isEmpty,
              let doc = session.active else { return }
        let ed = TypeEditor.shared
        session.tool = a.contains("--ps-type-vertical") ? .verticalType : .type
        try? await Task.sleep(for: .milliseconds(200))
        let keepEditing = a.contains("--ps-type-edit")
        func text(_ parts: ArraySlice<Substring>) -> String { parts.joined(separator: ",").replacingOccurrences(of: "\\n", with: "\n") }
        func type(_ s: String) async {
            ed.textView?.insertText(s, replacementRange: ed.textView?.selectedRange() ?? NSRange(location: 0, length: 0))
            try? await Task.sleep(for: .milliseconds(60))
        }
        // flags run in order, so each --ps-type-set styles the text made just before it
        let ordered: [(String, String)] = a.indices.compactMap { i in
            guard i + 1 < a.count, ["--ps-type", "--ps-type-box", "--ps-type-set", "--ps-type-click", "--ps-type-drag", "--ps-type-keys",
                                       "--ps-type-caret", "--ps-type-para", "--ps-type-shortcut", "--ps-type-undo", "--ps-type-commit"].contains(a[i]) else { return nil }
            return (a[i], a[i + 1])
        }
        let lastMake = ordered.lastIndex { $0.0 == "--ps-type" || $0.0 == "--ps-type-box" }
        // the tool itself: --ps-type-click x,y[,clicks] and --ps-type-drag x1,y1,x2,y2 (canvas px), --ps-type-keys text
        let h = TypeToolHandler.shared
        func ev(_ x: Double, _ y: Double, _ n: Int = 1) -> CanvasEvent {
            let p = CGPoint(x: x, y: y)
            return CanvasEvent(point: p, viewPoint: doc.mapping.toView(p), modifiers: [], clickCount: n)
        }
        let stay = keepEditing || value(a, "--ps-type-select") != nil
        for (i, (flag, spec)) in ordered.enumerated() {
            // the harness runs its steps from a task, not from events, so the text's undo wouldn't
            // close a group between them: each editing step is its own group, as each key press or
            // click is when typing
            let um = ed.editing != nil && ["--ps-type-para", "--ps-type-shortcut", "--ps-type-keys", "--ps-type-set"].contains(flag) ? ed.textView?.undoManager : nil
            let grouped = um.map { $0.groupingLevel == 0 } ?? false
            if grouped, let um { um.groupsByEvent = false; um.beginUndoGrouping() }
            defer { if grouped, let um { if um.groupingLevel > 0 { um.endUndoGrouping() }; um.groupsByEvent = true } }
            if ProcessInfo.processInfo.environment["PHOTON_TRACE_UNDO"] != nil, let um = ed.textView?.undoManager {
                print("ps-type: undo", flag, spec, "level", um.groupingLevel, "top", um.undoActionName)
            }
            let p = spec.split(separator: ",", omittingEmptySubsequences: false)
            if flag == "--ps-type-keys" { await type(spec.replacingOccurrences(of: "\\n", with: "\n")); continue }
            if flag == "--ps-type-caret" {
                if ed.editing == nil, let l = doc.activeLayer, case .text = l.content { ed.startEditing(l.id, in: doc) }
                let n = spec.split(separator: ",").compactMap { Int($0) }
                if let s0 = n.first { ed.setSelection(NSRange(location: s0, length: n.count > 1 ? max(0, n[1] - s0) : 0)) }
                try? await Task.sleep(for: .milliseconds(60))
                continue
            }
            if flag == "--ps-type-para" {
                let kv = spec.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { applyParagraphSetting(kv[0], kv[1]) }
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            if flag == "--ps-type-shortcut" {
                // a real ⇧⌘ key event, as the window would hand it to the text
                if let tv = ed.textView, let w = tv.window,
                   let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: w.windowNumber, context: nil, characters: spec.uppercased(), charactersIgnoringModifiers: spec.lowercased(),
                                            isARepeat: false, keyCode: 0) {
                    print("ps-type: shortcut ⇧⌘\(spec.uppercased()) handled", w.performKeyEquivalent(with: e))
                }
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            if flag == "--ps-type-commit" { ed.commit(); try? await Task.sleep(for: .milliseconds(60)); continue }
            if flag == "--ps-type-undo" {
                print("ps-type: undo", ed.textView?.undoManager?.undoActionName ?? "-")
                ed.textView?.undoManager?.undo()
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            if flag == "--ps-type-click" || flag == "--ps-type-drag" {
                let n = spec.split(separator: ",").compactMap { Double($0) }
                if flag == "--ps-type-click", n.count >= 2 {
                    h.down(ev(n[0], n[1], n.count > 2 ? Int(n[2]) : 1), doc: doc, session: session)
                    h.up(ev(n[0], n[1]), doc: doc, session: session)
                } else if n.count == 4 {
                    h.down(ev(n[0], n[1]), doc: doc, session: session)
                    for k in 1...8 { let t = Double(k) / 8; h.drag(ev(n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t), doc: doc, session: session) }
                    h.up(ev(n[2], n[3]), doc: doc, session: session)
                }
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            if flag == "--ps-type-set" {
                let kv = spec.split(separator: "=", maxSplits: 1).map(String.init)
                guard kv.count == 2 else { continue }
                // a caret only would style just what's typed next: the harness styles the whole text
                let caret = ed.editing != nil && ed.selection.length == 0 ? ed.selection.location : nil
                if caret != nil { ed.setSelection(NSRange(location: 0, length: ed.content?.length ?? 0)) }
                applySetting(kv[0], kv[1])
                if let c = caret { ed.setSelection(NSRange(location: c, length: 0)) }
                continue
            }
            ed.commit()
            if flag == "--ps-type", p.count >= 3, let x = Double(p[0]), let y = Double(p[1]) {
                var body = p.dropFirst(2)
                if body.count > 1, let s = Double(body.last!) { ed.defaultRun.size = s; body = body.dropLast() }
                ed.startNew(in: doc, at: CGPoint(x: x, y: y), vertical: session.tool.isVerticalType, mask: session.tool.isTypeMask)
                await type(text(body))
            } else if flag == "--ps-type-box", p.count >= 5, let x = Double(p[0]), let y = Double(p[1]), let w = Double(p[2]), let h = Double(p[3]) {
                ed.startNew(in: doc, at: CGPoint(x: x, y: y), box: CGRect(x: x, y: y, width: w, height: h), vertical: session.tool.isVerticalType, mask: session.tool.isTypeMask)
                await type(text(p.dropFirst(4)))
            }
            if !(stay && i == lastMake) { ed.commit() }
            if stay && i == lastMake, let r = value(a, "--ps-type-select") {
                let n = r.split(separator: ",").compactMap { Int($0) }
                if n.count == 2 { ed.setSelection(NSRange(location: n[0], length: n[1] - n[0])) }
            }
        }
        if keepEditing, ed.editing == nil, let l = doc.activeLayer, case .text = l.content { ed.startEditing(l.id, in: doc) }
        for m in menus {
            switch m {
            case "rasterize": doc.rasterizeTypeLayer()
            case "workpath": doc.createWorkPathFromType()
            case "shape": doc.convertTypeToShape()
            case "paragraph", "point": doc.toggleParagraphText()
            case "vertical": ed.applyParagraph("Orientation") { $0.orientation = .vertical }
            case "horizontal": ed.applyParagraph("Orientation") { $0.orientation = .horizontal }
            default: break
            }
        }
        try? await Task.sleep(for: .milliseconds(400))
        for l in doc.document.allLayers {
            if case .text(let t) = l.content {
                let size = TypeLayout.cached(t, ppi: doc.document.canvas.ppi).size
                print("ps-type:", "“\(l.name)”", "runs:", t.runs.map { "\($0.text.debugDescription)@\($0.font) \($0.size)pt" },
                      "box:", t.isParagraph ? "\(Int(t.boxWidth!))x\(Int(t.boxHeight!))" : "point",
                      "size:", "\(Int(size.width))x\(Int(size.height))", "at:", Int(t.transform.x), Int(t.transform.y), "align:", t.alignment.rawValue)
                for (i, p) in t.paragraphStyles.enumerated() {
                    print("ps-type:   ¶\(i + 1)", p.alignment.rawValue, "indent", p.indentLeft, p.indentRight, p.indentFirst,
                          "space", p.spaceBefore, p.spaceAfter, p.hyphenate ? "hyphenate" : "")
                }
            }
        }
        print("ps-type: editing", ed.editing != nil, "selection", ed.selection, "history", doc.historyLabels.suffix(4),
              "work path", doc.document.workPath?.subpaths.count ?? 0)
    }

    /// One `--ps-type-set` key: font, size, color (#hex), tracking, leading, alignment, plus
    /// baseline, caps, underline, bold, italic, hscale, vscale, kerning, indent, space, hyphenate, aa.
    @MainActor static func applySetting(_ k: String, _ v: String) {
        let ed = TypeEditor.shared
        let d = Double(v)
        switch k {
        case "font": ed.applyCharacter("Font") { $0.font = v }
        case "size": if let d { ed.applyCharacter("Font Size") { $0.size = d } }
        case "color": if let c = typeHex(v) { ed.applyCharacter("Color") { $0.color = c } }
        case "tracking": if let d { ed.applyCharacter("Tracking") { $0.tracking = d } }
        case "leading": ed.applyCharacter("Leading") { $0.leading = d }
        case "baseline": if let d { ed.applyCharacter("Baseline Shift") { $0.baselineShift = d } }
        case "caps": ed.applyCharacter("All Caps") { $0.allCaps = v == "1" || v == "true" }
        case "smallcaps": ed.applyCharacter("Small Caps") { $0.setSmallCaps(v == "1" || v == "true") }
        case "underline": ed.applyCharacter("Underline") { $0.underline = v == "1" || v == "true" }
        case "strike": ed.applyCharacter("Strikethrough") { $0.strikethrough = v == "1" || v == "true" }
        case "bold": ed.applyCharacter("Faux Bold") { $0.fauxBold = v == "1" || v == "true" }
        case "italic": ed.applyCharacter("Faux Italic") { $0.fauxItalic = v == "1" || v == "true" }
        case "hscale": if let d { ed.applyCharacter("Horizontal Scale") { $0.horizontalScale = d } }
        case "vscale": if let d { ed.applyCharacter("Vertical Scale") { $0.verticalScale = d } }
        case "kerning": if let kk = TextKerning(rawValue: v) { ed.applyCharacter("Kerning") { $0.kerning = kk } }
        case "alignment": applyParagraphSetting("align", v)
        case "indent": applyParagraphSetting("indent", v)
        case "first": applyParagraphSetting("first", v)
        case "space": applyParagraphSetting("before", v)
        case "hyphenate": applyParagraphSetting("hyphenate", v)
        case "aa": if let aa = TextAntiAlias(rawValue: v) { ed.applyParagraph("Anti-Alias") { $0.antiAlias = aa } }
        default: print("ps-type: unknown setting", k)
        }
    }

    /// One Paragraph panel change, on the paragraphs the caret or selection touches while
    /// editing, else on every paragraph of the selected text layers.
    @MainActor static func applyParagraphSetting(_ k: String, _ v: String) {
        let ed = TypeEditor.shared
        let d = Double(v)
        switch k {
        case "align", "alignment": if let al = PhotonCore.TextAlignment(rawValue: v) { ed.applyParagraphStyle("Paragraph Alignment") { $0.alignment = al } }
        case "indent", "left": if let d { ed.applyParagraphStyle("Indent Left") { $0.indentLeft = d } }
        case "right": if let d { ed.applyParagraphStyle("Indent Right") { $0.indentRight = d } }
        case "first": if let d { ed.applyParagraphStyle("Indent First Line") { $0.indentFirst = d } }
        case "before", "space": if let d { ed.applyParagraphStyle("Space Before") { $0.spaceBefore = d } }
        case "after": if let d { ed.applyParagraphStyle("Space After") { $0.spaceAfter = d } }
        case "hyphenate": ed.applyParagraphStyle("Hyphenate") { $0.hyphenate = v == "1" || v == "true" }
        default: print("ps-type: unknown paragraph setting", k)
        }
    }

    static func typeHex(_ s: String) -> RGB? {
        let h = s.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count == 6, let n = Int(h, radix: 16) else { return nil }
        return RGB(Double((n >> 16) & 255) / 255, Double((n >> 8) & 255) / 255, Double(n & 255) / 255)
    }
}
