import AppKit
import Observation
import PhotonCore

// Owner: type agent. On-canvas type editing, Photoshop's way: the text is drawn by the
// document renderer as it changes (so it looks exactly like the result), while an invisible
// NSTextView takes the keyboard: typing, IME, word moves, deletion, cut/copy/paste, ⌘A and the
// text's own undo. Each character carries its `TextRun` style as an attribute, so styling a
// selection splits and merges runs. Caret and selection are drawn from `TypeLayout` (the
// renderer's own layout), and ↑/↓/line ends move by it too. Each character also carries its
// paragraph's `ParagraphStyle` (a paragraph's settings are its first character's), so typing,
// deleting, pasting and the text's undo keep the per-paragraph settings with their text:
// splitting a paragraph copies its settings, joining keeps the first's (Photoshop).
//
// One editing session is one History step ("Type Tool" for new text, "Edit Type Layer"):
// ⌘Return, Enter on the keypad, the options bar's ✓ or choosing another tool commit; Esc cancels.

/// A `TextRun` style on a character of the text view's storage.
final class TypeStyleBox: NSObject {
    let run: TextRun
    init(_ r: TextRun) { run = r.style }
    override func isEqual(_ o: Any?) -> Bool { (o as? TypeStyleBox)?.run == run }
    override var hash: Int { run.hashValue }
}

/// The `ParagraphStyle` of the paragraph a character is in.
final class TypeParagraphBox: NSObject {
    let style: ParagraphStyle
    init(_ s: ParagraphStyle) { style = s }
    override func isEqual(_ o: Any?) -> Bool { (o as? TypeParagraphBox)?.style == style }
    override var hash: Int { style.hashValue }
}

extension NSAttributedString.Key {
    static let photonTypeStyle = NSAttributedString.Key("PhotonTypeStyle")
    static let photonParagraphStyle = NSAttributedString.Key("PhotonParagraphStyle")
}

@MainActor @Observable
final class TypeEditor: NSObject {
    static let shared = TypeEditor()

    struct Editing: Equatable {
        var docID: UUID
        var layerID: UUID
        var isNew: Bool
        /// The Type Mask tools: no layer, the text (`maskText`) becomes a selection.
        var isMask = false
    }

    /// The layer being edited, if any.
    private(set) var editing: Editing?
    /// The Type Mask tools' text while it is typed.
    private var maskText: TextContent?
    var isMask: Bool { editing?.isMask == true }
    /// The text view's selection (UTF-16), mirrored for the overlay and panels.
    private(set) var selection = NSRange(location: 0, length: 0)
    /// Bumped when styles or the typing style change (panels and the options bar re-read).
    private(set) var revision = 0
    /// The paragraph box being dragged out (canvas px), before the layer exists.
    var pendingBox: CGRect?
    /// When the caret last moved (it stays solid for a moment instead of blinking).
    private(set) var lastActivity = Date()

    /// The tool's settings for new text (Photoshop shows these with no text layer active).
    var defaultRun = TypeEditor.standardRun
    static let standardRun: TextRun = {
        var r = TextRun("")
        r.font = "MyriadPro-Regular"
        if NSFont(name: r.font, size: 12) == nil { r.font = "HelveticaNeue" }
        r.size = 36
        return r
    }()
    var defaultParagraph = TypeEditor.standardParagraph
    static let standardParagraph = TextContent(runs: [], transform: LayerTransform(x: 0, y: 0))

    @ObservationIgnored private weak var doc: DocumentModel?
    @ObservationIgnored private(set) var textView: TypeInputView?
    @ObservationIgnored private var startDocument: PhotonDocument?
    @ObservationIgnored private var startSelection: [UUID] = []
    @ObservationIgnored private var autoName = true
    @ObservationIgnored private var lastLayout: TypeLayout?
    @ObservationIgnored private var applying = false
    /// The fixed end of a selection being extended (↑/↓ with ⇧, drags).
    @ObservationIgnored private var anchorIndex = 0
    @ObservationIgnored private var activeEnd = 0
    @ObservationIgnored private var goalX: CGFloat?
    /// The Glyphs panel is typing (its alternate glyph goes with the character).
    @ObservationIgnored var insertingGlyph = false

    func isEditing(_ doc: DocumentModel) -> Bool { editing?.docID == doc.id }
    var editingDoc: DocumentModel? { editing == nil ? nil : doc }

    // MARK: Starting

    /// Click with the Type tool: a new point text layer with its first baseline at `point`
    /// (canvas px), or a paragraph box when `box` is given; along or inside `path` when the click
    /// was on or in one.
    func startNew(in doc: DocumentModel, at point: CGPoint, box: CGRect? = nil, path: TypeOnPath.Target? = nil, vertical: Bool = false, mask: Bool = false) {
        commit()
        let session = DocumentSession.shared
        var run = defaultRun
        run.text = ""
        run.color = session.foreground
        var t = defaultParagraph
        t.runs = [run]
        t.orientation = vertical ? .vertical : .horizontal
        t.path = nil
        if let path {
            t.transform = LayerTransform(x: 0, y: 0)
            t.setCanvasPath(path.path, kind: path.kind)
            if path.kind == .onPath {
                t.startPath(at: path.param)
                t = t.paragraphsStyled { $0.alignment = $0.pointAlignment }
            }
        } else if let box {
            t.boxWidth = Double(max(box.width, 4)); t.boxHeight = Double(max(box.height, 4))
            t.transform = LayerTransform(x: Double(box.midX), y: Double(box.midY))
        } else {
            t.boxWidth = nil; t.boxHeight = nil
            t = t.paragraphsStyled { $0.alignment = $0.pointAlignment }
            let lay = TypeLayout(t, ppi: doc.document.canvas.ppi)
            t.transform = TextContent.placing(LayerTransform(x: 0, y: 0), contentPoint: lay.anchor, size: lay.size, at: point)
        }
        if mask {
            maskText = t
            attach(doc: doc, layerID: UUID(), isNew: true, isMask: true, select: NSRange(location: 0, length: 0))
            return
        }
        var layer = DocLayer(.text(t))
        layer.name = "Layer"
        startSelection = doc.selectedLayerIDs
        doc.beginGesture(label: "Type Tool")
        startDocument = doc.document
        var newID: UUID?
        doc.live { d in newID = DocumentLayerOps.insertNew(layer, active: doc.activeLayerID, in: &d) }
        guard let id = newID else { doc.endGesture(); return }
        doc.selectedLayerIDs = [id]
        doc.targetsMask = false
        attach(doc: doc, layerID: id, isNew: true, select: NSRange(location: 0, length: 0))
    }

    /// Edits an existing text layer: caret at `index`, or all of it selected.
    func startEditing(_ id: UUID, in doc: DocumentModel, at index: Int? = nil, selectAll: Bool = false) {
        if editing?.layerID == id, editing?.docID == doc.id {
            if selectAll { setSelection(NSRange(location: 0, length: textView?.string.utf16.count ?? 0)) }
            return
        }
        commit()
        guard let l = doc.document.layer(id), case .text(let t) = l.content else { return }
        startSelection = doc.selectedLayerIDs
        doc.selectedLayerIDs = [id]
        doc.targetsMask = false
        doc.beginGesture(label: "Edit Type Layer")
        startDocument = doc.document
        autoName = l.name == LayerContent.text(t).defaultName || l.name == "Layer"
        let n = t.length
        let sel = selectAll ? NSRange(location: 0, length: n) : NSRange(location: min(index ?? n, n), length: 0)
        attach(doc: doc, layerID: id, isNew: false, select: sel)
    }

    /// Double-click on a text layer's thumbnail: the Type tool, all its text selected.
    func editLayer(_ id: UUID, in doc: DocumentModel, selectAll: Bool) {
        let s = DocumentSession.shared
        if !s.tool.isType {
            s.tool = .type
            s.remember(.type)
        }
        startEditing(id, in: doc, selectAll: selectAll)
    }

    private func attach(doc: DocumentModel, layerID: UUID, isNew: Bool, isMask: Bool = false, select: NSRange) {
        self.doc = doc
        if isNew { autoName = true }
        editing = Editing(docID: doc.id, layerID: layerID, isNew: isNew, isMask: isMask)
        let tv = textView ?? makeTextView()
        textView = tv
        host(tv, for: doc)
        guard let t = content else { return }
        lastLayout = TypeLayout.cached(t, ppi: doc.document.canvas.ppi)
        applying = true
        tv.textStorage?.setAttributedString(Self.storage(for: t))
        tv.typingAttributes = [.photonTypeStyle: TypeStyleBox(t.style(at: select.location)),
                               .photonParagraphStyle: TypeParagraphBox(t.paragraphStyle(t.paragraphIndex(at: select.location)))]
        tv.undoManager?.removeAllActions()
        applying = false
        tv.setSelectedRange(select)
        anchorIndex = select.location; activeEnd = select.location + select.length
        selection = select
        goalX = nil
        lastActivity = Date()
        revision &+= 1
        focus()
        watchContext()
    }

    private func makeTextView() -> TypeInputView {
        let tv = TypeInputView(frame: NSRect(x: 0, y: 0, width: 4, height: 4))
        tv.editor = self
        tv.delegate = self
        tv.textStorage?.delegate = self
        tv.isRichText = true
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.usesFontPanel = false
        tv.drawsBackground = false
        tv.alphaValue = 0
        tv.textContainer?.size = NSSize(width: 1e6, height: 1e6)
        return tv
    }

    /// Puts the text view inside the document's canvas view (it must be in the window to get keys).
    private func host(_ tv: NSTextView, for doc: DocumentModel) {
        let canvas = DocCanvasNSView.live.allObjects.first { $0.doc === doc && $0.window != nil }
        let parent: NSView? = canvas ?? NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }?.contentView
        if let parent, tv.superview !== parent { tv.removeFromSuperview(); parent.addSubview(tv) }
    }

    /// Gives the keyboard back to the text (after a click on the canvas or a panel field).
    func focus() {
        guard let tv = textView, let doc, editing != nil else { return }
        host(tv, for: doc)
        if tv.window?.firstResponder !== tv { tv.window?.makeFirstResponder(tv) }
        placeTextView()
    }

    // MARK: Ending

    /// ⌘Return / ✓ / another tool: one History step; an empty layer goes away (Photoshop).
    func commit() {
        guard let e = editing, let doc else { editing = nil; return }
        syncFromStorage()
        if e.isMask {
            let t = maskText
            finish()
            if let t { doc.selectTypeMask(t) }
            return
        }
        if let l = doc.document.layer(e.layerID), case .text(let t) = l.content, t.plainText.isEmpty {
            doc.live { d in _ = DocumentLayerOps.delete([e.layerID], in: &d) }
            doc.selectedLayerIDs = startSelection.filter { doc.document.layer($0) != nil }
            if doc.selectedLayerIDs.isEmpty, let top = doc.document.layers.last { doc.selectedLayerIDs = [top.id] }
        }
        doc.endGesture(label: e.isNew ? "Type Tool" : "Edit Type Layer")
        finish()
    }

    /// Esc: back to how it was before editing started (a new layer disappears).
    func cancel() {
        guard let e = editing, let doc else { editing = nil; return }
        if e.isMask { finish(); return }
        if let start = startDocument { doc.live { $0 = start } }
        doc.endGesture()
        if e.isNew {
            doc.selectedLayerIDs = startSelection.filter { doc.document.layer($0) != nil }
            if doc.selectedLayerIDs.isEmpty, let top = doc.document.layers.last { doc.selectedLayerIDs = [top.id] }
        }
        finish()
    }

    private func finish() {
        editing = nil
        maskText = nil
        startDocument = nil
        lastLayout = nil
        pendingBox = nil
        if let tv = textView {
            let w = tv.window
            applying = true
            tv.textStorage?.setAttributedString(NSAttributedString())
            applying = false
            tv.undoManager?.removeAllActions()
            tv.removeFromSuperview()
            if let canvas = DocCanvasNSView.live.allObjects.first(where: { $0.window === w }) { w?.makeFirstResponder(canvas) }
        }
        revision &+= 1
    }

    /// Commits when the tool, the document or Free Transform changes underneath the edit.
    private func watchContext() {
        guard let e = editing, let doc else { return }
        let session = DocumentSession.shared
        withObservationTracking {
            _ = session.tool; _ = session.activeID; _ = doc.transformState.isActive
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.editing == e else { return }
                let t = session.tool
                if !t.isType || t.isTypeMask != e.isMask || session.active?.id != e.docID || doc.transformState.isActive {
                    self.commit()
                } else {
                    self.watchContext()
                }
            }
        }
    }

    // MARK: The layer

    var layer: DocLayer? {
        guard let e = editing, let doc else { return nil }
        return doc.document.layer(e.layerID)
    }

    var content: TextContent? {
        if editing?.isMask == true { return maskText }
        if case .text(let t) = layer?.content { return t }
        return nil
    }

    static func storage(for t: TextContent) -> NSAttributedString {
        let s = NSMutableAttributedString()
        for r in t.runs where !r.text.isEmpty {
            s.append(NSAttributedString(string: r.text, attributes: [.photonTypeStyle: TypeStyleBox(r)]))
        }
        let ranges = TextContent.paragraphRanges(s.string)
        for (i, r) in ranges.enumerated() {
            let full = NSRange(location: r.location, length: r.length + (i < ranges.count - 1 ? 1 : 0))
            if full.length > 0 { s.addAttribute(.photonParagraphStyle, value: TypeParagraphBox(t.paragraphStyle(i)), range: full) }
        }
        return s
    }

    /// A paragraph's range in the text view's storage, its return included.
    private static func fullRange(_ ranges: [NSRange], _ i: Int) -> NSRange {
        NSRange(location: ranges[i].location, length: ranges[i].length + (i < ranges.count - 1 ? 1 : 0))
    }

    /// Paragraph `i`'s settings as the storage has them: its first character's. An empty last
    /// paragraph has no characters: it keeps the layer's settings for it while the paragraph
    /// count is unchanged, else takes the paragraph before's (a return typed at the end).
    private func storageParagraphStyle(_ i: Int, in storage: NSAttributedString, model t: TextContent) -> ParagraphStyle {
        let ranges = TextContent.paragraphRanges(storage.string)
        let i = min(max(i, 0), ranges.count - 1)
        let full = Self.fullRange(ranges, i)
        if full.length > 0, let b = storage.attribute(.photonParagraphStyle, at: full.location, effectiveRange: nil) as? TypeParagraphBox { return b.style }
        if full.length == 0, t.paragraphCount != ranges.count, full.location > 0,
           let b = storage.attribute(.photonParagraphStyle, at: full.location - 1, effectiveRange: nil) as? TypeParagraphBox { return b.style }
        return t.paragraphStyle(i)
    }

    /// The typing style with `run` (nil: keep the current) and the caret paragraph's settings.
    func setTyping(run: TextRun? = nil) {
        guard let tv = textView, let storage = tv.textStorage, let t = content else { return }
        let r = run ?? (tv.typingAttributes[.photonTypeStyle] as? TypeStyleBox)?.run ?? t.style(at: tv.selectedRange().location)
        let pi = TextContent.paragraphIndex(storage.string, at: tv.selectedRange().location)
        tv.typingAttributes = [.photonTypeStyle: TypeStyleBox(r), .photonParagraphStyle: TypeParagraphBox(storageParagraphStyle(pi, in: storage, model: t))]
    }

    /// The text view's characters and styles → the layer's runs (point text keeps its anchor).
    func syncFromStorage() {
        guard let e = editing, let doc, let tv = textView, let storage = tv.textStorage, let t = content else { return }
        let typing = (tv.typingAttributes[.photonTypeStyle] as? TypeStyleBox)?.run ?? t.style(at: 0)
        var runs: [TextRun] = []
        let ns = storage.string as NSString
        storage.enumerateAttribute(.photonTypeStyle, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
            var run = (v as? TypeStyleBox)?.run ?? typing
            run.text = ns.substring(with: r)
            runs.append(run)
        }
        if runs.isEmpty { var r = typing; r.text = ""; runs = [r] }
        var u = t
        u.runs = TextContent.merged(runs)
        u.paragraphs = (0..<TextContent.paragraphRanges(storage.string).count).map { storageParagraphStyle($0, in: storage, model: t) }
        guard u != t else { return }
        let ppi = doc.document.canvas.ppi
        let newLay = TypeLayout.cached(u, ppi: ppi)
        if !u.isParagraph, let old = lastLayout { u.transform = TextContent.reanchored(t.transform, old: old, new: newLay) }
        lastLayout = newLay
        let name = autoName ? LayerContent.text(u).defaultName : nil
        if e.isMask { maskText = u; placeTextView(); return }
        doc.live { d in
            d.update(e.layerID) { l in
                l.content = .text(u)
                if let name { l.name = name }
            }
        }
        placeTextView()
    }

    /// Changes the layer's text content directly (paragraph settings, box resizes) while editing.
    func editContent(_ change: (inout TextContent) -> Void) {
        guard let e = editing, let doc, var t = content else { return }
        let before = t
        change(&t)
        guard t != before else { return }
        let ppi = doc.document.canvas.ppi
        let newLay = TypeLayout.cached(t, ppi: ppi)
        if !t.isParagraph, !before.isParagraph, t.transform == before.transform {
            t.transform = TextContent.reanchored(before.transform, old: TypeLayout.cached(before, ppi: ppi), new: newLay)
        }
        lastLayout = newLay
        if e.isMask { maskText = t } else { doc.live { d in d.update(e.layerID) { $0.content = .text(t) } } }
        revision &+= 1
    }

    /// The styles changed (the panels re-read).
    func touchStyles() { revision &+= 1 }

    /// The text view takes the characters and settings the layer has now (its styles changed).
    func reloadStorage() {
        guard editing != nil, let tv = textView, let t = content else { return }
        let sel = tv.selectedRange()
        applying = true
        tv.textStorage?.setAttributedString(Self.storage(for: t))
        tv.undoManager?.removeAllActions()
        applying = false
        tv.setSelectedRange(sel)
        lastLayout = currentLayout
        setTyping(run: t.style(at: sel.location))
    }

    /// Reformats the text being edited (its characters stay) as one step of the text's undo:
    /// `change` gets the text, the selected characters and the paragraphs the selection touches.
    /// With only a caret, the characters are those typed next.
    func reformatEdited(_ label: String, _ change: (TextContent, NSRange?, ClosedRange<Int>?) -> TextContent) {
        guard let tv = textView, let storage = tv.textStorage else { return }
        syncFromStorage()
        guard let t = content else { return }
        let sel = tv.selectedRange(), idx = t.paragraphIndices(touching: sel)
        // the typing style: as a character of the caret's paragraph
        var typed = t
        var r = (tv.typingAttributes[.photonTypeStyle] as? TypeStyleBox)?.run ?? t.style(at: sel.location)
        r.text = "x"; r.alternate = nil
        typed.runs = [r]; typed.paragraphs = [t.paragraphStyle(idx.lowerBound)]
        var typing = change(typed, NSRange(location: 0, length: 1), 0...0).runs.first ?? r
        typing.text = ""
        let u = sel.length == 0 && t.length > 0 ? change(t, NSRange(location: sel.location, length: 0), idx) : change(t, sel.length == 0 ? nil : sel, idx)
        if storage.length > 0, u != t {
            let all = NSRange(location: 0, length: storage.length)
            tv.breakUndoCoalescing()
            if tv.shouldChangeText(in: all, replacementString: nil) {
                let n = Self.storage(for: u)
                storage.beginEditing()
                n.enumerateAttributes(in: all) { a, range, _ in storage.addAttributes(a, range: range) }
                storage.endEditing()
                tv.didChangeText()
                tv.undoManager?.setActionName(label)
            }
            tv.breakUndoCoalescing()
        }
        if storage.length == 0 || t.paragraphRanges.last?.length == 0 { editContent { $0.paragraphs = u.paragraphs; if $0.length == 0 { $0.runs = [typing] } } }
        setTyping(run: typing)
        revision &+= 1
    }

    // MARK: Selection and caret

    func setSelection(_ r: NSRange, extendFrom anchor: Int? = nil) {
        guard let tv = textView else { return }
        let n = tv.string.utf16.count
        let loc = min(max(r.location, 0), n), len = min(max(r.length, 0), n - loc)
        tv.setSelectedRange(NSRange(location: loc, length: len))
    }

    /// Mouse down inside the text: caret, word (double), line (triple) or paragraph (4×).
    func click(at index: Int, count: Int, extend: Bool) {
        guard let tv = textView, let lay = currentLayout else { return }
        let ns = tv.string as NSString
        goalX = nil
        if extend {
            anchorIndex = selection.location == activeEnd ? selection.location + selection.length : selection.location
            extendSelection(to: index)
            return
        }
        switch count {
        case 2:
            let r = wordRange(ns, at: index)
            tv.setSelectedRange(r)
        case 3:
            let (s, e) = lay.lineBounds(index)
            tv.setSelectedRange(NSRange(location: s, length: max(0, e - s) + (e < ns.length && lay.lines[lay.lineIndex(for: index)].paragraphEnd == false ? 1 : 0)))
        case 4...:
            tv.setSelectedRange(ns.paragraphRange(for: NSRange(location: min(index, ns.length), length: 0)))
        default:
            tv.setSelectedRange(NSRange(location: index, length: 0))
        }
        anchorIndex = tv.selectedRange().location
        activeEnd = index
    }

    private func wordRange(_ ns: NSString, at i: Int) -> NSRange {
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        let tv = textView!
        return tv.selectionRange(forProposedRange: NSRange(location: min(i, ns.length - 1), length: 0), granularity: .selectByWord)
    }

    /// Drag-selecting: from the anchor to `index`.
    func extendSelection(to index: Int) {
        guard let tv = textView else { return }
        let a = anchorIndex
        tv.setSelectedRange(NSRange(location: min(a, index), length: abs(index - a)))
        activeEnd = index
    }

    var currentLayout: TypeLayout? {
        guard let t = content, let doc else { return nil }
        return TypeLayout.cached(t, ppi: doc.document.canvas.ppi)
    }

    /// ↑ ↓, line ends and page moves by the layout the canvas shows (the text view's own layout
    /// is invisible and differs).
    func move(_ sel: Selector) -> Bool {
        guard let lay = currentLayout, let tv = textView else { return false }
        let name = NSStringFromSelector(sel)
        let extend = name.contains("ModifySelection")
        let r = tv.selectedRange()
        let caret = extend ? activeEnd : (name.hasPrefix("moveUp") || name.hasPrefix("moveToBeginning") || name.hasPrefix("moveToLeft") || name.hasPrefix("pageUp") ? r.location : r.location + r.length)
        var target: Int
        let vertical = lay.vertical
        switch name {
        case "moveUp:", "moveUpAndModifySelection:", "moveDown:", "moveDownAndModifySelection:":
            if vertical { return false }
            let delta = name.hasPrefix("moveUp") ? -1 : 1
            if goalX == nil { goalX = lay.caret(at: caret).0.x }
            target = lay.index(from: caret, lines: delta, x: goalX)
        case "pageUp:", "pageUpAndModifySelection:": target = 0
        case "pageDown:", "pageDownAndModifySelection:": target = lay.length
        case "moveToBeginningOfLine:", "moveToBeginningOfLineAndModifySelection:", "moveToLeftEndOfLine:", "moveToLeftEndOfLineAndModifySelection:":
            target = lay.lineBounds(caret).0; goalX = nil
        case "moveToEndOfLine:", "moveToEndOfLineAndModifySelection:", "moveToRightEndOfLine:", "moveToRightEndOfLineAndModifySelection:":
            target = lay.lineBounds(caret).1; goalX = nil
        default:
            goalX = nil
            return false
        }
        let keepGoal = goalX
        if extend {
            if r.length == 0 { anchorIndex = r.location }
            extendSelection(to: target)
        } else {
            tv.setSelectedRange(NSRange(location: target, length: 0))
            anchorIndex = target; activeEnd = target
        }
        goalX = keepGoal
        return true
    }

    /// The text view's frame follows the caret (where input methods put their candidates).
    private func placeTextView() {
        guard let tv = textView, let sv = tv.superview, let doc, let t = content, let lay = currentLayout else { return }
        let c = lay.caret(at: selection.location + selection.length)
        let A = t.transform.affine(content: lay.size)
        let m = doc.mapping
        let p = m.toView(c.1.applying(A))
        let viewPoint = sv.isFlipped ? p : CGPoint(x: p.x, y: sv.bounds.height - p.y)
        tv.frame = NSRect(x: viewPoint.x, y: viewPoint.y, width: 4, height: 4)
    }

    /// The caret's rectangle on screen, for input methods.
    func screenRect() -> NSRect {
        guard let tv = textView, let w = tv.window else { return .zero }
        return w.convertToScreen(tv.convert(tv.bounds, to: nil))
    }

    // MARK: Hit testing

    /// The topmost visible text layer under a canvas point (with a few view points of slack).
    func textLayer(at p: CGPoint, in doc: DocumentModel) -> (id: UUID, index: Int)? {
        let slack = 4 / max(doc.mapping.scale, 0.0001)
        for l in doc.document.allLayers.reversed() where l.visible {
            guard case .text(let t) = l.content, !isHidden(l.id, in: doc.document) else { continue }
            let lay = TypeLayout.cached(t, ppi: doc.document.canvas.ppi)
            let A = t.transform.affine(content: lay.size)
            let c = p.applying(A.inverted())
            let sx = max(abs(t.transform.scaleX), 0.0001)
            if lay.hit(c, slack: slack / sx) {
                return (l.id, lay.index(at: c))
            }
        }
        return nil
    }

    private func isHidden(_ id: UUID, in d: PhotonDocument) -> Bool {
        DocumentLayerOps.ancestors(of: id, in: d).contains { d.layer($0)?.visible == false }
    }

    /// The editing layer's content point for a canvas point.
    func contentPoint(_ p: CGPoint) -> CGPoint? {
        guard let t = content, let lay = currentLayout else { return nil }
        return p.applying(t.transform.affine(content: lay.size).inverted())
    }

    /// The caret index under a canvas point, if it's on (or near) the edited text's box.
    func index(atCanvas p: CGPoint, slack: CGFloat) -> Int? {
        guard let lay = currentLayout, let c = contentPoint(p), let t = content else { return nil }
        let s = slack / max(abs(t.transform.scaleX), 0.0001)
        guard lay.hit(c, slack: s) else { return nil }
        return lay.index(at: c)
    }

    /// Any caret index for a canvas point (drag-selecting past the box).
    func nearestIndex(atCanvas p: CGPoint) -> Int {
        guard let lay = currentLayout, let c = contentPoint(p) else { return 0 }
        return lay.index(at: c)
    }

    // MARK: Styles

    /// What the panels show: the selection's styles while editing, the active text layer's
    /// otherwise, or the tool's defaults.
    func currentStyles(doc: DocumentModel?) -> [TextRun] {
        _ = revision
        if let tv = textView, editing != nil, let t = content {
            if selection.length == 0 { return [(tv.typingAttributes[.photonTypeStyle] as? TypeStyleBox)?.run ?? t.style(at: selection.location)] }
            return t.styles(in: selection)
        }
        let ts = textLayers(doc)
        if !ts.isEmpty {
            var out: [TextRun] = []
            for (_, t) in ts { for r in t.runs where !out.contains(where: { $0.sameStyle(r) }) { out.append(r.style) } }
            return out
        }
        return [defaultRun]
    }

    /// The layer-wide type settings shown (anti-alias, orientation, point/paragraph): the edited
    /// or active text layer's, or the defaults.
    func currentParagraph(doc: DocumentModel?) -> TextContent {
        _ = revision
        if let t = content { return t }
        return textLayers(doc).first?.1 ?? defaultParagraph
    }

    /// The paragraphs the Paragraph panel acts on, as storage indices: those the caret or
    /// selection touches while editing.
    private func touchedParagraphs() -> ClosedRange<Int>? {
        guard editing != nil, let tv = textView, let storage = tv.textStorage else { return nil }
        let s = storage.string, r = tv.selectedRange()
        let a = TextContent.paragraphIndex(s, at: r.location)
        let b = r.length > 0 ? TextContent.paragraphIndex(s, at: r.location + r.length - 1) : a
        return a...max(a, b)
    }

    /// How many paragraphs the Paragraph panel acts on while editing.
    var currentParagraphTargets: Int {
        _ = revision; _ = selection
        return touchedParagraphs()?.count ?? 0
    }

    /// The distinct paragraph settings shown by the Paragraph panel (more than one = mixed, shown
    /// blank): the touched paragraphs while editing, every paragraph of the selected text layers
    /// otherwise, or the tool's settings for new text.
    func currentParagraphStyles(doc: DocumentModel?) -> [ParagraphStyle] {
        _ = revision
        if let tv = textView, let storage = tv.textStorage, let t = content, let idx = touchedParagraphs() {
            var out: [ParagraphStyle] = []
            for i in idx {
                let st = storageParagraphStyle(i, in: storage, model: t)
                if !out.contains(st) { out.append(st) }
            }
            _ = selection
            return out
        }
        let ts = textLayers(doc)
        if !ts.isEmpty {
            var out: [ParagraphStyle] = []
            for (_, t) in ts { for st in t.distinctParagraphStyles() where !out.contains(st) { out.append(st) } }
            return out
        }
        return [defaultParagraph.paragraphStyle(0)]
    }

    /// The selected text layers of a document.
    func textLayers(_ doc: DocumentModel?) -> [(UUID, TextContent)] {
        guard let doc else { return [] }
        return doc.selectedLayers.compactMap { l in
            if case .text(let t) = l.content { return (l.id, t) }
            return nil
        }
    }

    /// Applies a character change: to the selected characters (or the typing style) while
    /// editing, else to every selected text layer, and to the tool's defaults.
    /// `live` (scrubbing, colour panel) changes without a History step until `endLive`.
    func applyCharacter(_ label: String, live: Bool = false, _ change: (inout TextRun) -> Void) {
        let doc = DocumentSession.shared.active
        if editing != nil, let tv = textView, let storage = tv.textStorage {
            let r = tv.selectedRange()
            if r.length == 0 {
                var st = (tv.typingAttributes[.photonTypeStyle] as? TypeStyleBox)?.run ?? content?.style(at: r.location) ?? defaultRun
                change(&st)
                setTyping(run: st)
                change(&defaultRun)
                revision &+= 1
                return
            }
            guard tv.shouldChangeText(in: r, replacementString: nil) else { return }
            storage.beginEditing()
            var parts: [(NSRange, TextRun)] = []
            storage.enumerateAttribute(.photonTypeStyle, in: r) { v, sub, _ in
                var st = (v as? TypeStyleBox)?.run ?? defaultRun
                change(&st)
                parts.append((sub, st))
            }
            for (sub, st) in parts { storage.addAttribute(.photonTypeStyle, value: TypeStyleBox(st), range: sub) }
            storage.endEditing()
            tv.didChangeText()
            if let last = parts.last { setTyping(run: last.1) }
            revision &+= 1
            return
        }
        change(&defaultRun)
        defer { revision &+= 1 }
        guard let doc else { return }
        let ts = textLayers(doc)
        guard !ts.isEmpty else { return }
        let ppi = doc.document.canvas.ppi
        let body: (inout PhotonDocument) -> Void = { d in
            for (id, _) in ts {
                guard let l = d.layer(id), case .text(let t) = l.content else { continue }
                var u = t.styled(nil, change)
                if !u.isParagraph { u.transform = TextContent.reanchored(t.transform, old: TypeLayout.cached(t, ppi: ppi), new: TypeLayout.cached(u, ppi: ppi)) }
                let rename = l.name == LayerContent.text(t).defaultName
                d.update(id) { $0.content = .text(u); if rename { $0.name = LayerContent.text(u).defaultName } }
            }
        }
        if live { doc.live(body) } else { doc.change(label: label, body) }
    }

    /// Applies a Paragraph panel change (alignment, indents, spacing, hyphenation), Photoshop's
    /// way: while editing to the paragraphs the caret or selection touches (an undoable step of
    /// the text), else to every paragraph of the selected text layers; and to the tool's settings
    /// for new text.
    func applyParagraphStyle(_ label: String, live: Bool = false, _ change: (inout ParagraphStyle) -> Void) {
        defaultParagraph = defaultParagraph.paragraphsStyled(0...0, change)
        defer { revision &+= 1 }
        if editing != nil, let tv = textView, let storage = tv.textStorage, let idx = touchedParagraphs() {
            syncFromStorage()
            guard let t = content else { return }
            let ranges = TextContent.paragraphRanges(storage.string)
            var parts: [(NSRange, ParagraphStyle)] = []
            var emptyLast = false
            for i in idx {
                var st = storageParagraphStyle(i, in: storage, model: t)
                change(&st)
                let full = Self.fullRange(ranges, i)
                if full.length > 0 { parts.append((full, st)) } else { emptyLast = true }
            }
            if let first = parts.first, let last = parts.last {
                let all = NSRange(location: first.0.location, length: last.0.location + last.0.length - first.0.location)
                // its own step of the text's undo, not merged into the typing around it
                tv.breakUndoCoalescing()
                if tv.shouldChangeText(in: all, replacementString: nil) {
                    storage.beginEditing()
                    for (r, st) in parts { storage.addAttribute(.photonParagraphStyle, value: TypeParagraphBox(st), range: r) }
                    storage.endEditing()
                    tv.didChangeText()
                    tv.undoManager?.setActionName(label)
                }
                tv.breakUndoCoalescing()
            }
            // an empty last paragraph has no characters to carry it: the layer keeps it
            if emptyLast { let li = ranges.count - 1; editContent { $0 = $0.paragraphsStyled(li...li, change) } }
            setTyping()
            return
        }
        guard let doc = DocumentSession.shared.active else { return }
        let ts = textLayers(doc)
        guard !ts.isEmpty else { return }
        let ppi = doc.document.canvas.ppi
        let body: (inout PhotonDocument) -> Void = { d in
            for (id, _) in ts {
                guard let l = d.layer(id), case .text(let t) = l.content else { continue }
                var u = t.paragraphsStyled(nil, change)
                if !u.isParagraph { u.transform = TextContent.reanchored(t.transform, old: TypeLayout.cached(t, ppi: ppi), new: TypeLayout.cached(u, ppi: ppi)) }
                d.update(id) { $0.content = .text(u) }
            }
        }
        if live { doc.live(body) } else { doc.change(label: label, body) }
    }

    /// Applies a layer-wide type change (anti-alias, orientation…).
    func applyParagraph(_ label: String, live: Bool = false, _ change: (inout TextContent) -> Void) {
        change(&defaultParagraph)
        defer { revision &+= 1 }
        if editing != nil { editContent(change); return }
        guard let doc = DocumentSession.shared.active else { return }
        let ts = textLayers(doc)
        guard !ts.isEmpty else { return }
        let ppi = doc.document.canvas.ppi
        let body: (inout PhotonDocument) -> Void = { d in
            for (id, _) in ts {
                guard let l = d.layer(id), case .text(let t) = l.content else { continue }
                var u = t
                change(&u)
                if !u.isParagraph, !t.isParagraph { u.transform = TextContent.reanchored(t.transform, old: TypeLayout.cached(t, ppi: ppi), new: TypeLayout.cached(u, ppi: ppi)) }
                d.update(id) { $0.content = .text(u) }
            }
        }
        if live { doc.live(body) } else { doc.change(label: label, body) }
    }

    /// Ends a live (scrub / colour panel) change as one History step; editing keeps its own.
    func endLive(_ label: String) {
        guard editing == nil else { return }
        DocumentSession.shared.active?.endGesture(label: label)
    }

    // MARK: Type shortcuts while editing (Photoshop's)

    func shortcut(_ e: NSEvent) -> Bool {
        let m = e.modifierFlags.intersection([.command, .shift, .option, .control])
        guard m == [.command, .shift] else { return false }
        let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
        let styles = currentStyles(doc: doc)
        let first = styles.first ?? defaultRun
        switch ch {
        case ".", ">": applyCharacter("Character") { $0.size = min(1296, $0.size + 2) }
        case ",", "<": applyCharacter("Character") { $0.size = max(1, $0.size - 2) }
        case "l": applyParagraphStyle("Paragraph Alignment") { $0.alignment = .left }
        case "c": applyParagraphStyle("Paragraph Alignment") { $0.alignment = .center }
        case "r": applyParagraphStyle("Paragraph Alignment") { $0.alignment = .right }
        case "j": applyParagraphStyle("Paragraph Alignment") { $0.alignment = .justify }
        case "f": applyParagraphStyle("Paragraph Alignment") { $0.alignment = .justifyAll }
        case "k": let v = !first.allCaps; applyCharacter("Character") { $0.allCaps = v }
        case "h": let v = !first.smallCaps; applyCharacter("Character") { $0.setSmallCaps(v) }
        case "u": let v = !first.underline; applyCharacter("Character") { $0.underline = v }
        case "/", "?": let v = !first.strikethrough; applyCharacter("Character") { $0.strikethrough = v }
        case "b": let v = !first.fauxBold; applyCharacter("Character") { $0.fauxBold = v }
        case "i": let v = !first.fauxItalic; applyCharacter("Character") { $0.fauxItalic = v }
        default: return false
        }
        return true
    }

    /// ⌥← / ⌥→ with characters selected: tracking ±20 (Photoshop); ⌥↑ / ⌥↓: leading ±2 pt.
    func optionArrow(_ e: NSEvent) -> Bool {
        guard editing != nil, e.modifierFlags.intersection([.command, .shift, .option, .control]) == [.option] else { return false }
        let step = 20.0
        switch e.keyCode {
        case 123 where selection.length > 0: applyCharacter("Character") { $0.tracking -= step }
        case 124 where selection.length > 0: applyCharacter("Character") { $0.tracking += step }
        case 126: applyCharacter("Character") { $0.leading = max(1, ($0.leading ?? $0.size * 1.2) - 2) }
        case 125: applyCharacter("Character") { $0.leading = ($0.leading ?? $0.size * 1.2) + 2 }
        default: return false
        }
        return true
    }
}

// MARK: - Text view delegate

extension TypeEditor: NSTextViewDelegate, NSTextStorageDelegate {
    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        MainActor.assumeIsolated {
            guard !applying, editing != nil else { return }
            // after the text view finishes its own bookkeeping
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.applying else { return }
                    self.syncFromStorage()
                    self.lastActivity = Date()
                    self.revision &+= 1
                }
            }
        }
    }

    /// Inserted text joins the paragraph it goes into (at a paragraph's start, that paragraph,
    /// not the one before whose return precedes it).
    nonisolated func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString s: String?) -> Bool {
        MainActor.assumeIsolated {
            guard s != nil, editing != nil, let storage = textView.textStorage, let t = content else { return }
            let pi = TextContent.paragraphIndex(storage.string, at: range.location)
            // a glyph from the Glyphs panel is its character's alone
            if let r = (textView.typingAttributes[.photonTypeStyle] as? TypeStyleBox)?.run, r.alternate != nil, !insertingGlyph {
                var x = r
                x.alternate = nil
                textView.typingAttributes[.photonTypeStyle] = TypeStyleBox(x)
            }
            textView.typingAttributes[.photonParagraphStyle] = TypeParagraphBox(storageParagraphStyle(pi, in: storage, model: t))
        }
        return true
    }

    nonisolated func textViewDidChangeSelection(_ n: Notification) {
        MainActor.assumeIsolated {
            guard let tv = textView, editing != nil else { return }
            let r = tv.selectedRange()
            // the end that moved is the active one (for ⇧-extending with our own moves)
            if r.location == selection.location, r.length != selection.length { activeEnd = r.location + r.length }
            else if r.location + r.length == selection.location + selection.length, r.location != selection.location { activeEnd = r.location }
            else if r.length == 0 { activeEnd = r.location }
            selection = r
            lastActivity = Date()
            placeTextView()
        }
    }
}

// MARK: - The invisible text view

/// Takes the keyboard while type is edited; draws nothing (the canvas shows the text).
final class TypeInputView: NSTextView {
    weak var editor: TypeEditor?

    override func keyDown(with e: NSEvent) {
        let cmd = e.modifierFlags.contains(.command)
        if e.keyCode == 53 { editor?.cancel(); return }                               // Esc
        if e.keyCode == 76 || (e.keyCode == 36 && cmd) { editor?.commit(); return }   // keypad Enter, ⌘Return
        if editor?.optionArrow(e) == true { return }
        super.keyDown(with: e)
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if window?.firstResponder === self, editor?.shortcut(e) == true { return true }
        return super.performKeyEquivalent(with: e)
    }

    override func doCommand(by sel: Selector) {
        if editor?.move(sel) == true { return }
        super.doCommand(by: sel)
    }

    override func moveUp(_ s: Any?) { if editor?.move(#selector(moveUp(_:))) != true { super.moveUp(s) } }
    override func moveDown(_ s: Any?) { if editor?.move(#selector(moveDown(_:))) != true { super.moveDown(s) } }
    override func moveUpAndModifySelection(_ s: Any?) { if editor?.move(#selector(moveUpAndModifySelection(_:))) != true { super.moveUpAndModifySelection(s) } }
    override func moveDownAndModifySelection(_ s: Any?) { if editor?.move(#selector(moveDownAndModifySelection(_:))) != true { super.moveDownAndModifySelection(s) } }
    override func moveToBeginningOfLine(_ s: Any?) { if editor?.move(#selector(moveToBeginningOfLine(_:))) != true { super.moveToBeginningOfLine(s) } }
    override func moveToEndOfLine(_ s: Any?) { if editor?.move(#selector(moveToEndOfLine(_:))) != true { super.moveToEndOfLine(s) } }
    override func moveToLeftEndOfLine(_ s: Any?) { if editor?.move(#selector(moveToLeftEndOfLine(_:))) != true { super.moveToLeftEndOfLine(s) } }
    override func moveToRightEndOfLine(_ s: Any?) { if editor?.move(#selector(moveToRightEndOfLine(_:))) != true { super.moveToRightEndOfLine(s) } }
    override func moveToBeginningOfLineAndModifySelection(_ s: Any?) {
        if editor?.move(#selector(moveToBeginningOfLineAndModifySelection(_:))) != true { super.moveToBeginningOfLineAndModifySelection(s) }
    }
    override func moveToEndOfLineAndModifySelection(_ s: Any?) {
        if editor?.move(#selector(moveToEndOfLineAndModifySelection(_:))) != true { super.moveToEndOfLineAndModifySelection(s) }
    }
    override func moveToLeftEndOfLineAndModifySelection(_ s: Any?) {
        if editor?.move(#selector(moveToLeftEndOfLineAndModifySelection(_:))) != true { super.moveToLeftEndOfLineAndModifySelection(s) }
    }
    override func moveToRightEndOfLineAndModifySelection(_ s: Any?) {
        if editor?.move(#selector(moveToRightEndOfLineAndModifySelection(_:))) != true { super.moveToRightEndOfLineAndModifySelection(s) }
    }
    override func pageUp(_ s: Any?) { if editor?.move(#selector(pageUp(_:))) != true { super.pageUp(s) } }
    override func pageDown(_ s: Any?) { if editor?.move(#selector(pageDown(_:))) != true { super.pageDown(s) } }

    override func cancelOperation(_ sender: Any?) { editor?.cancel() }
    /// Type copied in Photon keeps its formatting; other text takes the style at the caret.
    override func paste(_ sender: Any?) { editor?.pasteText(formatted: true) }
    override func pasteAsPlainText(_ sender: Any?) { editor?.pasteText(formatted: false) }
    override func copy(_ sender: Any?) { editor?.copyText() }
    override func cut(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        editor?.copyText()
        insertText("", replacementRange: selectedRange())
    }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    // the colour and font panels talk to the Character panel, not to this view
    override func changeColor(_ sender: Any?) {}
    override func changeFont(_ sender: Any?) {}
    override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        editor?.screenRect() ?? super.firstRect(forCharacterRange: range, actualRange: actualRange)
    }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}
