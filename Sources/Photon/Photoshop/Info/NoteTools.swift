import AppKit
import PhotonCore
import SwiftUI

// Photoshop's Note and Count tools (I group). A note is pinned where the canvas is clicked and
// written in the Notes panel (Window ▸ Notes); a count puts a number on each thing clicked, in
// groups. Both are the document's own (PhotonCore's DocumentNotes.swift) and show with Extras.

@MainActor @Observable final class NotesUI {
    static let shared = NotesUI()
    /// View ▸ Show ▸ Notes and Count.
    var showNotes = true
    var showCounts = true
    /// The note the panel shows, per document.
    private var picked: [UUID: UUID] = [:]
    /// For the next notes, as in the options bar.
    var author = UserDefaults.standard.string(forKey: "ps.note.author") ?? NSFullUserName() { didSet { UserDefaults.standard.set(author, forKey: "ps.note.author") } }
    var color = DocNote.yellow

    func index(_ doc: DocumentModel) -> Int? {
        let n = doc.document.notes
        return n.firstIndex { $0.id == picked[doc.id] } ?? (n.isEmpty ? nil : 0)
    }
    func note(_ doc: DocumentModel) -> DocNote? { index(doc).map { doc.document.notes[$0] } }
    func pick(_ id: UUID?, in doc: DocumentModel) { picked[doc.id] = id }

    /// Previous / Next, going round.
    func step(_ by: Int, in doc: DocumentModel) {
        let n = doc.document.notes
        guard let i = index(doc) else { return }
        pick(n[(i + by + n.count) % n.count].id, in: doc)
    }

    func showPanel() { WorkspaceController.shared.reveal(PanelID.notes) }
    /// The note whose text wants the keyboard: one just placed.
    var writing: UUID?
}

extension DocumentModel {
    func deleteNote(_ id: UUID) {
        guard let i = document.notes.firstIndex(where: { $0.id == id }) else { return }
        change(label: "Delete Note") { $0.notes.removeAll { $0.id == id } }
        let n = document.notes
        NotesUI.shared.pick(n.isEmpty ? nil : n[min(i, n.count - 1)].id, in: self)
    }

    func editNote(_ id: UUID, _ body: (inout DocNote) -> Void) {
        coalescedChange("Edit Note") { d in if let i = d.notes.firstIndex(where: { $0.id == id }) { body(&d.notes[i]) } }
    }
}

@MainActor private func onCanvas(_ p: CGPoint, _ doc: DocumentModel) -> CGPoint {
    let c = doc.document.canvas
    return CGPoint(x: min(max(p.x, 0), CGFloat(c.width)).rounded(), y: min(max(p.y, 0), CGFloat(c.height)).rounded())
}

@MainActor private func isOnCanvas(_ p: CGPoint, _ doc: DocumentModel) -> Bool { doc.document.canvasRect.contains(p) }

// MARK: - Tools

final class NoteToolHandler: CanvasToolHandler {
    static let shared = NoteToolHandler()
    static let size: CGFloat = 20
    private var drag: (id: UUID, from: CGPoint, at: CGPoint, moved: Bool)?

    /// The note whose icon is under a view point; the top one.
    static func hit(_ v: CGPoint, _ doc: DocumentModel, _ m: CanvasMapping) -> DocNote? {
        guard NotesUI.shared.showNotes else { return nil }
        return doc.document.notes.last { CGRect(origin: m.toView($0.point), size: CGSize(width: size, height: size)).insetBy(dx: -2, dy: -2).contains(v) }
    }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        let ui = NotesUI.shared
        PSViewOptions.shared.extras = true; ui.showNotes = true
        ui.showPanel()
        if let n = Self.hit(e.viewPoint, doc, doc.mapping) { ui.pick(n.id, in: doc); drag = (n.id, e.point, n.point, false); return }
        drag = nil
        guard isOnCanvas(e.point, doc) else { return }
        let n = DocNote(onCanvas(e.point, doc), author: ui.author, color: ui.color)
        doc.change(label: "New Note") { $0.notes.append(n) }
        ui.pick(n.id, in: doc)
        ui.writing = n.id
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard var d = drag else { return }
        let to = onCanvas(CGPoint(x: d.at.x + e.point.x - d.from.x, y: d.at.y + e.point.y - d.from.y), doc)
        if !d.moved { guard hypot(e.point.x - d.from.x, e.point.y - d.from.y) * doc.viewScale >= 3 else { return }; d.moved = true; drag = d; doc.beginGesture(label: "Move Note") }
        doc.live { x in if let i = x.notes.firstIndex(where: { $0.id == d.id }) { x.notes[i].point = to } }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if drag?.moved == true { doc.endGesture() }
        drag = nil
    }

    /// Delete removes the picked note, as in Photoshop.
    func key(_ event: NSEvent, doc: DocumentModel, session: DocumentSession) -> Bool {
        guard [51, 117].contains(event.keyCode), let n = NotesUI.shared.note(doc) else { return false }
        doc.deleteNote(n.id)
        return true
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? { nil }      // RemarksOverlay
    var cursor: NSCursor { PSCursors.cursor(.note) }
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if let v = c.viewPoint, Self.hit(v, doc, c.mapping) != nil { return PSCursors.cursor(.blackArrow) }
        return c.standard(.note)
    }
}

final class CountToolHandler: CanvasToolHandler {
    static let shared = CountToolHandler()
    private var held: (group: UUID, index: Int)?

    /// The marker under a view point, the active group's first.
    static func hit(_ v: CGPoint, _ doc: DocumentModel, _ m: CanvasMapping) -> (group: UUID, index: Int)? {
        guard NotesUI.shared.showCounts else { return nil }
        let active = doc.document.activeCountGroup?.id
        for g in doc.document.counts.filter({ $0.id == active }) + doc.document.counts.filter({ $0.id != active }) where g.visible {
            if let i = g.markers.lastIndex(where: { let q = m.toView($0.point); return hypot(q.x - v.x, q.y - v.y) <= max(6, g.markerSize + 3) }) { return (g.id, i) }
        }
        return nil
    }

    func down(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        PSViewOptions.shared.extras = true; NotesUI.shared.showCounts = true
        held = nil
        if let h = Self.hit(e.viewPoint, doc, doc.mapping) {
            if e.modifiers.contains(.option) {
                doc.change(label: "Delete Count") { $0.updateCountGroup(h.group) { $0.markers.remove(at: h.index) } }
            } else { held = h }
            return
        }
        guard !e.modifiers.contains(.option), isOnCanvas(e.point, doc) else { return }
        doc.change(label: "Count") { $0.addCount(at: onCanvas(e.point, doc)) }
        if let g = doc.document.activeCountGroup { held = (g.id, g.markers.count - 1) }
    }

    func drag(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        guard let h = held else { return }
        if !doc.isInGesture {
            guard let g = doc.document.counts.first(where: { $0.id == h.group }), g.markers.indices.contains(h.index),
                  hypot(g.markers[h.index].x - e.point.x, g.markers[h.index].y - e.point.y) * doc.viewScale >= 3 else { return }
            doc.beginGesture(label: "Move Count")
        }
        doc.live { $0.updateCountGroup(h.group) { if $0.markers.indices.contains(h.index) { $0.markers[h.index].point = onCanvas(e.point, doc) } } }
    }

    func up(_ e: CanvasEvent, doc: DocumentModel, session: DocumentSession) {
        if held != nil, doc.isInGesture { doc.endGesture() }
        held = nil
    }

    func overlay(doc: DocumentModel, session: DocumentSession, mapping: CanvasMapping) -> AnyView? { nil }      // RemarksOverlay
    var cursor: NSCursor { PSCursors.cursor(.count) }
    func cursor(_ c: CanvasCursorContext, doc: DocumentModel, session: DocumentSession) -> NSCursor {
        if let v = c.viewPoint, Self.hit(v, doc, c.mapping) != nil { return PSCursors.cursor(c.modifiers.contains(.option) ? .scissors : .blackArrow) }
        return c.standard(.count)
    }
}

// MARK: - On the canvas

private extension RGB {
    var ui: Color { Color(.sRGB, red: r, green: g, blue: b) }
}

/// Notes and count markers, whatever the tool, at one size on the screen.
struct RemarksOverlay: View {
    @Bindable var doc: DocumentModel
    @Bindable var session: DocumentSession
    let mapping: CanvasMapping

    var body: some View {
        let _ = doc.followLive()
        let ui = NotesUI.shared, on = PSViewOptions.shared.extras
        let notes = on && ui.showNotes ? doc.document.notes : [], counts = on && ui.showCounts ? doc.document.counts.filter(\.visible) : []
        if !notes.isEmpty || !counts.isEmpty {
            let picked = session.tool == .note ? ui.note(doc)?.id : nil
            Canvas { ctx, _ in
                for g in counts { draw(g, ctx) }
                for n in notes { draw(n, picked: n.id == picked, ctx) }
            }
            .allowsHitTesting(false)
        }
    }

    private func draw(_ g: CountGroup, _ ctx: GraphicsContext) {
        for (i, m) in g.markers.enumerated() {
            let p = mapping.toView(m.point), r = g.markerSize + 1
            let dot = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            ctx.stroke(dot, with: .color(.black.opacity(0.6)), lineWidth: 2)
            ctx.fill(dot, with: .color(g.color.ui))
            var shaded = ctx
            shaded.addFilter(.shadow(color: .black.opacity(0.8), radius: 1))
            shaded.draw(Text("\(i + 1)").font(.system(size: g.labelSize, weight: .semibold)).foregroundColor(g.color.ui), at: CGPoint(x: p.x + r + 2, y: p.y + r), anchor: .topLeading)
        }
    }

    private func draw(_ n: DocNote, picked: Bool, _ ctx: GraphicsContext) {
        let p = mapping.toView(n.point), s = NoteToolHandler.size, fold = s * 0.35
        var sheet = Path(), corner = Path(), lines = Path()
        sheet.addLines([p, CGPoint(x: p.x + s, y: p.y), CGPoint(x: p.x + s, y: p.y + s - fold), CGPoint(x: p.x + s - fold, y: p.y + s), CGPoint(x: p.x, y: p.y + s)])
        sheet.closeSubpath()
        corner.addLines([CGPoint(x: p.x + s, y: p.y + s - fold), CGPoint(x: p.x + s - fold, y: p.y + s - fold), CGPoint(x: p.x + s - fold, y: p.y + s)])
        for y in [0.28, 0.5] { lines.move(to: CGPoint(x: p.x + 4, y: p.y + s * y)); lines.addLine(to: CGPoint(x: p.x + s - 4, y: p.y + s * y)) }
        ctx.fill(sheet, with: .color(n.color.ui))
        if !n.text.isEmpty { ctx.stroke(lines, with: .color(.black.opacity(0.55)), lineWidth: 1.2) }
        ctx.stroke(corner, with: .color(.black.opacity(0.55)), lineWidth: 1)
        ctx.stroke(sheet, with: .color(picked ? .white : .black.opacity(0.7)), lineWidth: picked ? 2 : 1)
        if picked { ctx.stroke(sheet, with: .color(.black), lineWidth: 0.75) }
    }
}

// MARK: - Options bars

struct NoteOptionsView: View {
    @Bindable var doc: DocumentModel
    @Bindable private var ui = NotesUI.shared
    var body: some View {
        HStack(spacing: 10) {
            Text("Author:").foregroundStyle(.secondary)
            TextField("", text: $ui.author).textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 150)
            Text("Color:").foregroundStyle(.secondary)
            FXColorWell(color: $ui.color)
            PSBarButton(title: "Clear All", help: "Delete every note", disabled: doc.document.notes.isEmpty) { doc.change(label: "Clear All Notes") { $0.notes = [] } }
            PSBarButton(title: "Notes Panel", help: "Show the Notes panel") { ui.showPanel() }
        }
        .fixedSize()
    }
}

struct CountOptionsView: View {
    @Bindable var doc: DocumentModel
    var body: some View {
        let d = doc.document, g = d.activeCountGroup
        HStack(spacing: 10) {
            Text("Count:").foregroundStyle(.secondary)
            Text("\(g?.markers.count ?? 0)").monospacedDigit().frame(minWidth: 24, alignment: .leading)
            Menu(g?.name ?? "Count Group 1") {
                ForEach(Array(d.counts.enumerated()), id: \.element.id) { _, x in
                    Button("\(x.id == g?.id ? "✓ " : "")\(x.name) (\(x.markers.count))") { doc.change(label: "Count Group") { $0.activeCount = x.id } }
                }
                if !d.counts.isEmpty { Divider() }
                Button("Rename…") { if let g { CountGroupName.present(doc, g) } }.disabled(g == nil)
            }
            .controlSize(.small).fixedSize()
            icon(g?.visible == false ? "eye.slash" : "eye", "Show or hide the group", g == nil) { edit("Count Group Visibility") { $0.visible.toggle() } }
            icon("folder.badge.plus", "New count group", false) { doc.change(label: "New Count Group") { $0.addCountGroup() } }
            icon("trash", "Delete the count group", g == nil) { if let g { doc.change(label: "Delete Count Group") { $0.deleteCountGroup(g.id) } } }
            PSBarButton(title: "Clear", help: "Remove the group's markers", disabled: g?.markers.isEmpty != false) { edit("Clear Count") { $0.markers = [] } }
            if let g {
                FXColorWell(color: Binding(get: { g.color }, set: { c in doc.coalescedChange("Count Color") { $0.updateCountGroup(g.id) { $0.color = c } } }))
                PSValueField(title: "Marker Size", value: size(g, \.markerSize, "Marker Size"), range: CountGroup.markerSizes, unit: "")
                PSValueField(title: "Label Size", value: size(g, \.labelSize, "Label Size"), range: CountGroup.labelSizes, unit: "")
            }
        }
        .fixedSize()
    }

    private func size(_ g: CountGroup, _ k: WritableKeyPath<CountGroup, Double>, _ label: String) -> Binding<Double> {
        Binding(get: { g[keyPath: k] }, set: { v in doc.coalescedChange(label) { $0.updateCountGroup(g.id) { $0[keyPath: k] = v } } })
    }

    private func edit(_ label: String, _ body: (inout CountGroup) -> Void) {
        guard let g = doc.document.activeCountGroup else { return }
        doc.change(label: label) { $0.updateCountGroup(g.id, body) }
    }

    private func icon(_ s: String, _ help: String, _ off: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: s).frame(minWidth: 16, minHeight: 18).contentShape(Rectangle()) }
            .buttonStyle(.borderless).help(help).accessibilityLabel(help).disabled(off)
    }
}

/// Rename…: the count group's name.
@MainActor enum CountGroupName {
    static func present(_ doc: DocumentModel, _ g: CountGroup) {
        let a = NSAlert(), f = NSTextField(string: g.name)
        a.messageText = "Count Group Name"
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        f.frame = CGRect(x: 0, y: 0, width: 240, height: 24)
        a.accessoryView = f
        a.window.initialFirstResponder = f
        let done: (NSApplication.ModalResponse) -> Void = { r in
            let n = f.stringValue.trimmingCharacters(in: .whitespaces)
            guard r == .alertFirstButtonReturn, !n.isEmpty, n != g.name else { return }
            doc.change(label: "Rename Count Group") { $0.updateCountGroup(g.id) { $0.name = n } }
        }
        if let w = NSApp.mainWindow { a.beginSheetModal(for: w, completionHandler: done) } else { done(a.runModal()) }
    }
}

// MARK: - Notes panel

struct NotesPanel: View {
    @Bindable var session: DocumentSession
    var body: some View {
        PanelSection(title: "Notes") {
            if let doc = session.active { NotesBody(doc: doc).id(ObjectIdentifier(doc)) }
            else { Text("No document open.").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct NotesBody: View {
    @Bindable var doc: DocumentModel
    @FocusState private var typing: Bool
    var body: some View {
        let ui = NotesUI.shared, all = doc.document.notes
        VStack(alignment: .leading, spacing: 6) {
            if let i = ui.index(doc) {
                let n = all[i]
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(n.color.ui).frame(width: 12, height: 12)
                    Text(n.author.isEmpty ? "No author" : n.author).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                TextEditor(text: Binding(get: { doc.document.notes.first { $0.id == n.id }?.text ?? "" }, set: { t in if t != n.text { doc.editNote(n.id) { $0.text = t } } }))
                    .font(.system(size: 12)).scrollContentBackground(.hidden).padding(4)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.25)))
                    .frame(height: 110)
                    .focused($typing)
                    .task(id: ui.writing) {
                        guard ui.writing == n.id else { return }
                        try? await Task.sleep(for: .milliseconds(80))      // after the click that placed it
                        typing = true
                        ui.writing = nil
                    }
                    .id(n.id)
                    .accessibilityLabel("Note \(i + 1)")
            } else {
                Text("No notes. Click the picture with the Note tool to leave one.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 9) {
                tool("arrowtriangle.left.fill", "Previous Note", all.count < 2) { ui.step(-1, in: doc) }
                tool("arrowtriangle.right.fill", "Next Note", all.count < 2) { ui.step(1, in: doc) }
                Text(ui.index(doc).map { "\($0 + 1) of \(all.count)" } ?? "").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                tool("trash", "Delete Note", all.isEmpty) { if let n = ui.note(doc) { doc.deleteNote(n.id) } }
            }
            .buttonStyle(.borderless)
        }
    }

    private func tool(_ icon: String, _ help: String, _ off: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: icon).frame(minWidth: 16, minHeight: 18).contentShape(Rectangle()) }
            .help(help).accessibilityLabel(help).disabled(off)
    }
}
