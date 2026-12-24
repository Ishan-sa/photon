import AppKit
import CoreText
import PhotonCore

/// `--ps-type-suite <folder>`: type on a path and in a shape, the Type Mask tools, the styles and
/// Glyphs panels and the OpenType buttons, driven through the tools' own handlers on documents of its
/// own (needs PHOTON_SUPPORT_DIR). Prints PASS or FAIL per check and writes a picture per stage.
enum TypeSuiteHarness {
    @MainActor static func run(_ a: [String], session: DocumentSession) async {
        guard let i = a.firstIndex(of: "--ps-type-suite"), i + 1 < a.count else { return }
        guard ProcessInfo.processInfo.environment["PHOTON_SUPPORT_DIR"] != nil else { return print("ps-type-suite: needs PHOTON_SUPPORT_DIR") }
        let out = URL(fileURLWithPath: a[i + 1])
        TypeTools.install()
        var passed = 0, failed = 0
        func check(_ n: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", n); if ok { passed += 1 } else { failed += 1 } }
        func wait(_ ms: Int = 150) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func picture(_ n: String) async { await wait(500); PhotonHarnessPictures.write(out.appendingPathComponent(n + ".png")) }
        let ed = TypeEditor.shared, tool = TypeToolHandler.shared, arrow = PathSelectionToolHandler.shared
        let ws = WorkspaceController.shared
        func panels(_ ids: [String]) {
            for id in PanelID.photoshop where ws.layout.isShowing(id) != ids.contains(id) { ws.toggle(id) }
        }
        for id in PanelID.photoshop where ws.layout.collapsed.contains(id) { ws.update(animated: false) { $0.toggleCollapsed(id) } }
        func newDoc() async -> DocumentModel? {
            ed.commit()
            session.newDocument(width: 1200, height: 800, ppi: 72, background: .white, color: .white, colorSpace: .sRGB, name: "Type")
            await wait(400)
            return session.active
        }
        guard let doc = await newDoc() else { return print("ps-type-suite: no document") }
        func event(_ x: CGFloat, _ y: CGFloat, _ m: NSEvent.ModifierFlags = []) -> CanvasEvent {
            let d = session.active ?? doc, p = CGPoint(x: x, y: y)
            return CanvasEvent(point: p, viewPoint: d.mapping.toView(p), modifiers: m, clickCount: 1)
        }
        func click(_ x: CGFloat, _ y: CGFloat) async {
            let d = session.active ?? doc
            tool.down(event(x, y), doc: d, session: session); tool.up(event(x, y), doc: d, session: session)
            await wait(80)
        }
        func drag(_ p: CGPoint, _ q: CGPoint) async {
            let d = session.active ?? doc
            arrow.down(event(p.x, p.y), doc: d, session: session)
            for k in 1...8 { let t = CGFloat(k) / 8; arrow.drag(event(p.x + (q.x - p.x) * t, p.y + (q.y - p.y) * t), doc: d, session: session) }
            arrow.up(event(q.x, q.y), doc: d, session: session)
            await wait(80)
        }
        func type(_ s: String) async {
            ed.textView?.insertText(s, replacementRange: ed.textView?.selectedRange() ?? NSRange(location: 0, length: 0))
            await wait(80)
        }
        func text(_ d: DocumentModel) -> TextContent? { if case .text(let t)? = d.activeLayer?.content { return t }; return nil }
        func bounds(_ p: [CGPoint]) -> CGRect { p.dropFirst().reduce(CGRect(origin: p.first ?? .zero, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) } }
        func layout(_ t: TextContent) -> TypeLayout { TypeLayout.cached(t, ppi: 72) }

        // MARK: On a path
        panels([PanelID.layers, PanelID.paths])
        let arc = VectorPath(subpaths: [VectorPath.Subpath(nodes: [
            PathNode(CGPoint(x: 150, y: 360), out: CGPoint(x: 350, y: 60)),
            PathNode(CGPoint(x: 1050, y: 360), in: CGPoint(x: 850, y: 60)),
        ], closed: false)])
        doc.change(label: "Work Path") { $0.workPath = arc }
        ed.defaultRun.size = 44
        session.foreground = RGB(0.1, 0.2, 0.5)
        session.tool = .type
        let on = PathRuler(arc.subpaths[0]).point(at: 60).point
        await click(on.x, on.y)
        await type("Type follows the path it is set on")
        check("a click on a path starts type along it", ed.content?.path?.kind == .onPath)
        check("it starts where the click was", abs((ed.content?.path?.start ?? 0) - PathRuler(arc.subpaths[0]).param(at: 60)) < 0.02)
        await picture("1-path-editing")
        ed.commit(); await wait()
        check("the layer keeps its own path", text(doc)?.path?.path.subpaths.count == 1 && doc.pathTarget == .type(doc.activeLayerID ?? UUID()))
        doc.change(label: "Delete Path") { $0.workPath = nil }
        check("deleting the first path leaves it", text(doc)?.isOnPath == true && layout(text(doc)!).lines.first?.visible == true)

        session.tool = .pathSelection
        func mark(_ start: Bool) -> CGPoint? {
            guard let t = text(doc), let m = layout(t).pathMarks else { return nil }
            return (start ? m.start.0 : m.end.0).applying(t.transform.affine(content: layout(t).size))
        }
        if let s = mark(true) {
            let was = text(doc)!.path!.start
            await drag(s, PathRuler(arc.subpaths[0]).point(at: 160).point)
            let now = text(doc)!.path!
            check("the start mark moves", now.start > was && abs(now.start - PathRuler(arc.subpaths[0]).param(at: 160)) < 0.03)
            check("one History step", doc.historyLabels.last == "Move Type on Path")
        } else { check("the start mark moves", false) }
        if let e = mark(false) {
            await drag(e, PathRuler(arc.subpaths[0]).point(at: 420).point)
            check("a nearer end mark overflows", layout(text(doc)!).overflows)
            await picture("2-path-overflow")
            doc.undo()
            check("undo puts the end back", !layout(text(doc)!).overflows)
        }
        if let t = text(doc), let c = layout(t).selectionShapes(NSRange(location: 4, length: 1)).first {
            let m = bounds(c), p = CGPoint(x: m.midX, y: m.midY).applying(t.transform.affine(content: layout(t).size))
            await drag(p, CGPoint(x: p.x, y: p.y + 110))
            check("dragging across flips it", text(doc)?.path?.flipped == true && doc.historyLabels.last == "Flip Type on Path")
            await picture("3-path-flipped")
            doc.undo()
        }
        // the path edited: the text follows
        if let t = text(doc) {
            let before = layout(t).selectionShapes(NSRange(location: 12, length: 1)).first.map(bounds)
            var p = doc.displayedPath ?? arc
            let n = p.subpaths[0].nodes
            p.subpaths[0].nodes = [PathNode(n[0].anchor, out: CGPoint(x: n[0].outHandle.x, y: n[0].outHandle.y + 120)),
                                   PathNode(n[1].anchor, in: CGPoint(x: n[1].inHandle.x, y: n[1].inHandle.y + 120))]
            let target = doc.pathTarget
            doc.change(label: "Direct Selection") { DocumentModel.setPath(p, target, in: &$0) }
            await wait()
            let u = text(doc)!, after = layout(u).selectionShapes(NSRange(location: 12, length: 1)).first.map(bounds)
            check("the text follows its edited path", u.isOnPath && before != nil && after != nil && u.path != t.path)
        }

        // MARK: In a shape
        let circle = VectorPath.ellipse(in: CGRect(x: 380, y: 420, width: 340, height: 340))
        doc.change(label: "Work Path") { $0.workPath = circle }
        doc.selectedLayerIDs = [doc.document.layers.first!.id]
        await wait()
        ed.defaultRun.size = 20
        session.tool = .type
        await click(550, 590)
        await type("Area type fills the shape it was clicked in: each line is as wide as the shape is at that height, so a circle has short lines at the top and the bottom and long ones in the middle.")
        check("a click inside a closed path makes area type", ed.content?.path?.kind == .inside)
        ed.commit(); await wait()
        if let t = text(doc) {
            let l = layout(t), w = l.lines.filter(\.visible).map(\.rect.width)
            check("lines are longer in the middle", w.count > 3 && (w.max() ?? 0) > (w.first ?? 0) * 1.2)
        }
        await picture("4-area-type")

        // MARK: Type masks
        doc.deselect()
        session.tool = .typeMask
        ed.defaultRun.size = 120
        let layers = doc.document.layers.count
        await click(80, 720)
        await type("MASK")
        check("the mask tool makes no layer", ed.isMask && doc.document.layers.count == layers)
        await picture("5-mask-overlay")
        ed.commit(); await wait()
        let sel = doc.selection
        check("✓ makes a selection", sel != nil && ed.editing == nil && doc.document.layers.count == layers && doc.historyLabels.last == "Type Mask")
        await picture("6-mask-selection")
        session.tool = .verticalTypeMask
        await click(1100, 80); await type("AB"); ed.cancel(); await wait()
        check("Esc leaves the selection as it was", doc.selection == sel)

        // MARK: Styles
        guard let d2 = await newDoc() else { return }
        panels([PanelID.layers, PanelID.paragraphStyles, PanelID.characterStyles])
        session.tool = .type
        ed.defaultRun.size = 40; ed.defaultRun.font = "HelveticaNeue"
        session.foreground = RGB(0.7, 0.1, 0.1)
        await click(80, 120); await type("Heading\nBody text of the page")
        ed.commit(); await wait()
        let heading = ed.newStyle(.paragraph, name: "Heading"), strong = ed.newStyle(.character, name: "Strong")
        check("new styles", d2.document.styles.paragraph.count == 1 && d2.document.styles.character.count == 1)
        d2.change(label: "Style") { d in
            d.styles.paragraph[0].character.size = 64; d.styles.paragraph[0].character.font = "Georgia-Bold"
            d.styles.character[0].fields = [.color, .fauxBold]; d.styles.character[0].character.fauxBold = true
        }
        if let id = d2.activeLayerID { ed.startEditing(id, in: d2, at: 2) }
        ed.applyStyle(.paragraph, heading); await wait()
        check("a paragraph style is for the caret's paragraph", ed.content?.paragraphStyle(0).style == heading && ed.content?.paragraphStyle(1).style == nil
              && ed.content?.runs.first?.size == 64 && ed.content?.runs.last?.size == 40)
        check("no override", !ed.shownStyle(.paragraph, doc: d2).overridden)
        ed.setSelection(NSRange(location: 0, length: 4))
        ed.applyCharacter("Size") { $0.size = 90 }; await wait()
        check("a change on top is an override (+)", ed.shownStyle(.paragraph, doc: d2).overridden)
        await picture("7-styles-override")
        ed.clearOverrides(.paragraph); await wait()
        check("Clear Override", ed.content?.runs.first?.size == 64 && !ed.shownStyle(.paragraph, doc: d2).overridden)
        ed.applyCharacter("Size") { $0.size = 80 }; ed.setSelection(NSRange(location: 0, length: 7)); ed.applyCharacter("Size") { $0.size = 80 }
        ed.redefineStyle(.paragraph); await wait()
        check("Redefine Style", d2.document.styles.paragraph(heading)?.character.size == 80 && !ed.shownStyle(.paragraph, doc: d2).overridden)
        ed.setSelection(NSRange(location: 8, length: 4)); ed.applyStyle(.character, strong); await wait()
        check("a character style is for the selected characters", ed.content?.styles(in: NSRange(location: 8, length: 4)).allSatisfy { $0.characterStyle == strong && $0.fauxBold } == true
              && ed.content?.style(at: 16).characterStyle == nil)
        ed.commit(); await wait()
        if let heading { TypeStyleOptions.present(.paragraph, heading, d2) }
        await wait(400)
        check("Paragraph Style Options opens", PSDialog.isOpen)
        await picture("8-style-options")
        PSDialog.closeCurrent(); d2.endGesture()
        // from another document, and defaults
        ed.saveDefaultStyles()
        let saved = out.appendingPathComponent("Styles.photon")
        do { _ = try d2.package.saveAs(to: saved, d2.document) } catch { check("save: \(error.localizedDescription)", false) }
        guard let d3 = await newDoc() else { return }
        check("a new document has the default styles", d3.document.styles == d2.document.styles)
        d3.change(label: "No Styles") { $0.typeStyles = nil }
        ed.loadStyles(.paragraph, from: saved)
        check("Load Paragraph Styles takes only those", d3.document.styles.paragraph.map(\.name) == ["Heading"] && d3.document.styles.character.isEmpty)
        try? TypeStyles.saveDefaults(TypeStyles())

        // MARK: Glyphs and OpenType
        panels([PanelID.layers, PanelID.glyphs, PanelID.character])
        session.tool = .type
        ed.defaultRun = TextRun(""); ed.defaultRun.font = "AvenirNext-Regular"; ed.defaultRun.size = 90
        session.foreground = .black
        await click(80, 200); await type("office 1/2 1st")
        let runs = { ed.content?.styles(in: NSRange(location: 0, length: ed.content?.length ?? 0)) ?? [] }
        ed.setSelection(NSRange(location: 0, length: 14))
        func width() -> CGFloat { ed.content.map { TypeLayout($0, ppi: 72).size.width } ?? 0 }
        let plain = width()
        ed.toggleFeature(.fractions, styles: runs()); await wait()
        check("Fractions narrows 1/2", runs().allSatisfy { $0.has(.fractions) } && width() < plain - 5)
        ed.toggleFeature(.ordinals, styles: runs()); await wait()
        check("Ordinals", runs().allSatisfy { $0.has(.ordinals) })
        await picture("9-opentype")
        ed.setSelection(NSRange(location: ed.content?.length ?? 0, length: 0))
        let glyphs = GlyphsModel.shared, info = TypeFontInfo.of("AvenirNext-Regular")
        glyphs.font = "AvenirNext-Regular"; glyphs.category = .all
        check("the grid has the whole font", glyphs.shown(doc: d3).count > 500)
        if let g = info.glyphs.first(where: { $0.text == "&" }) { glyphs.insert(g, doc: d3) }
        await wait()
        check("a double-click types the glyph", ed.content?.plainText.hasSuffix("&") == true && glyphs.recent.first?.text == "&")
        if let alt = info.glyphs.first(where: { $0.isAlternate && $0.text.count == 1 }) {
            glyphs.insert(alt, doc: d3); await wait()
            check("an alternate shows its own glyph", ed.content?.runs.last?.alternate?.glyph == alt.id)
            await type("x")
            check("what is typed next is plain", ed.content?.runs.last?.alternate == nil && ed.content?.plainText.hasSuffix("x") == true)
        } else { check("the font has alternates", false) }
        ed.setSelection(NSRange(location: 7, length: 1)); glyphs.category = .alternates; await wait()
        check("Alternates for Selection", ed.selectedCharacter == "1" && glyphs.shown(doc: d3).count > 1)
        glyphs.category = .all
        await picture("10-glyphs")
        ed.commit()
        // a variable font's axes
        if let v = TypeFonts.families.lazy.flatMap({ TypeFonts.members($0).prefix(1) }).map(\.ps).first(where: { !TypeFontInfo.of($0).axes.isEmpty }) {
            let ax = TypeFontInfo.of(v).axes[0]
            ed.defaultRun.font = v; ed.defaultRun.openType = nil
            await click(80, 420); await type("Variable")
            ed.setSelection(NSRange(location: 0, length: 8))
            let was = ed.content.map { TypeLayout($0, ppi: 72).glyphPaths() } ?? []
            ed.applyCharacter("Font Variation") { $0.axes = [ax.tag: $0.axes?[ax.tag] == ax.max ? ax.min : ax.max] }; await wait()
            check("\(v)’s \(ax.name) axis changes the letters", !was.isEmpty && ed.content.map { TypeLayout($0, ppi: 72).glyphPaths() } != was)
            await picture("11-axes")
            ed.commit()
        } else { print("SKIP no variable font on this Mac") }
        await wait()
        // each step undone and redone
        for (n, d) in [("path", doc), ("styles", d2), ("glyphs", d3)] {
            let end = d.document
            var k = 0
            while d.canUndo, k < 200 { d.undo(); k += 1 }
            let back = d.document
            while d.canRedo { d.redo() }
            check("\(n): \(k) steps undone and redone", k > 0 && d.document == end && back != end)
        }
        print("type suite: \(passed) passed, \(failed) failed")
    }
}

/// A picture of the Compose window, its sheet and floating panels.
@MainActor enum PhotonHarnessPictures {
    static func write(_ url: URL) {
        Debug.writeSheetAndPanels(to: url)
        PSHarness.snapshot(to: url)
    }
}
