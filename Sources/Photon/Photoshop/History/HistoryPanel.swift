import AppKit
import PhotonCore
import SwiftUI

// Owner: history agent. Photoshop's History panel for documents: snapshots at the top (the opening
// one first), then every History state; the brush column sets the History Brush's source; New
// Document, New Snapshot (camera) and Delete at the bottom.

/// Photoshop's History panel.
struct DocHistoryPanel: View {
    @Bindable var session: DocumentSession
    var body: some View {
        PanelSection(title: "History") {
            if let doc = session.active {
                HistoryPanelBody(doc: doc, session: session)
            } else {
                Text("No document open.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct HistoryPanelBody: View {
    @Bindable var doc: DocumentModel
    let session: DocumentSession
    /// A snapshot picked last (Delete and New Document act on it); nil = the current state.
    @State private var pickedSnapshot: UUID?

    var body: some View {
        let labels = doc.historyLabels
        let current = doc.historyPosition
        let source = HistorySource.current(doc)
        VStack(spacing: 6) {
            VStack(spacing: 0) {
                ForEach(doc.snapshots) { s in
                    snapshotRow(s, isSource: source.snapshotID == s.id)
                }
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1).padding(.vertical, 2)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(labels.enumerated()), id: \.offset) { i, label in
                                stateRow(i, label: label, current: current, isSource: source.snapshotID == nil && source.row == i)
                                    .id(i)
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                    .onChange(of: current) { _, c in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(c) } }
                }
            }
            .background(Color(white: 0.15))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            HStack(spacing: 10) {
                Text("\(labels.count - 1) of \(DocumentModel.historyLimit) states").font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                Button { newDocument() } label: { Image(systemName: "doc.badge.plus") }
                    .help("Create new document from current state")
                Button { newSnapshot(ask: NSEvent.modifierFlags.contains(.option)) } label: { Image(systemName: "camera") }
                    .help("Create new snapshot (⌥-click to name it)")
                Button { deleteSelected() } label: { Image(systemName: "trash") }
                    .help(pickedSnapshot != nil ? "Delete the snapshot" : "Delete the current state and the ones after it")
                    .disabled(pickedSnapshot == nil && current == 0)
            }
            .buttonStyle(.borderless)
        }
        .onChange(of: doc.revision) { _, _ in
            // an edit after picking a snapshot moves on from it
            if let id = pickedSnapshot, doc.snapshots.first(where: { $0.id == id })?.document != doc.document { pickedSnapshot = nil }
        }
    }

    // MARK: Rows

    private func brushColumn(_ isSource: Bool, help: String, set: @escaping () -> Void) -> some View {
        Button(action: set) {
            Image(systemName: "paintbrush.pointed.fill")
                .font(.system(size: 9))
                .foregroundStyle(isSource ? Color(white: 0.9) : Color.clear)
                .frame(width: 18, height: 22)
                .background(Color.white.opacity(0.04))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func snapshotRow(_ s: DocumentModel.Snapshot, isSource: Bool) -> some View {
        let picked = pickedSnapshot == s.id
        return HStack(spacing: 6) {
            brushColumn(isSource, help: "Set the History Brush's source to this snapshot") {
                doc.historyBrushSource = DocumentModel.BrushSource(label: s.isOpening ? doc.title : s.name, document: s.document, snapshotID: s.id)
            }
            SnapshotThumb(doc: doc, snapshot: s).frame(width: 26, height: 20)
            Text(s.isOpening ? doc.title : s.name).font(.system(size: 12)).lineLimit(1)
            Spacer()
        }
        .padding(.trailing, 8).frame(height: 26)
        .foregroundStyle(Color(white: 0.9))
        .background(picked ? DocLayerRow.selection : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            pickedSnapshot = s.id
            doc.revert(toSnapshot: s.id)
        }
        .contextMenu {
            Button("Rename Snapshot…") { rename(s) }.disabled(s.isOpening)
            Button("Set History Brush Source") {
                doc.historyBrushSource = DocumentModel.BrushSource(label: s.isOpening ? doc.title : s.name, document: s.document, snapshotID: s.id)
            }
            Button("New Document") { HistoryActions.newDocument(from: s.document, name: s.isOpening ? doc.title : s.name, doc: doc, session: session) }
            Divider()
            Button("Delete Snapshot") { doc.deleteSnapshot(s.id); if pickedSnapshot == s.id { pickedSnapshot = nil } }
        }
    }

    private func stateRow(_ i: Int, label: String, current: Int, isSource: Bool) -> some View {
        let isCurrent = i == current && pickedSnapshot == nil
        return HStack(spacing: 6) {
            brushColumn(isSource, help: "Set the History Brush's source to this state") {
                if let d = doc.historyDocument(at: i) {
                    doc.historyBrushSource = DocumentModel.BrushSource(label: i == 0 ? "Open" : label, document: d, snapshotID: nil)
                }
            }
            Image(systemName: i == 0 ? "doc" : HistoryActions.symbol(for: label))
                .font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
            Text(i == 0 ? "Open" : label).font(.system(size: 12)).lineLimit(1)
            Spacer()
        }
        .padding(.trailing, 8).frame(height: 22)
        .foregroundStyle(i > current ? Color(white: 0.45) : Color(white: 0.9))
        .background(isCurrent ? DocLayerRow.selection : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            pickedSnapshot = nil
            doc.goToHistory(i)
        }
        .contextMenu {
            Button("New Snapshot") { if let d = doc.historyDocument(at: i) { HistoryActions.snapshot(of: d, doc: doc) } }
            Button("New Document") {
                if let d = doc.historyDocument(at: i) { HistoryActions.newDocument(from: d, name: i == 0 ? doc.title : label, doc: doc, session: session) }
            }
            Divider()
            Button("Delete") { pickedSnapshot = nil; doc.deleteHistory(from: i) }.disabled(i == 0)
        }
    }

    // MARK: Buttons

    private func newSnapshot(ask: Bool) {
        if ask {
            guard let name = HistoryActions.askName(title: "New Snapshot", value: doc.nextSnapshotName()) else { return }
            doc.takeSnapshot(name: name)
        } else {
            doc.takeSnapshot()
        }
    }

    private func rename(_ s: DocumentModel.Snapshot) {
        guard let name = HistoryActions.askName(title: "Rename Snapshot", value: s.name) else { return }
        doc.renameSnapshot(s.id, to: name)
    }

    private func newDocument() {
        if let id = pickedSnapshot, let s = doc.snapshots.first(where: { $0.id == id }) {
            HistoryActions.newDocument(from: s.document, name: s.isOpening ? doc.title : s.name, doc: doc, session: session)
        } else {
            HistoryActions.newDocument(from: doc.document, name: doc.historyLabels[doc.historyPosition] == "Open" ? doc.title : doc.historyLabels[doc.historyPosition],
                                       doc: doc, session: session)
        }
    }

    private func deleteSelected() {
        if let id = pickedSnapshot {
            doc.deleteSnapshot(id)
            pickedSnapshot = nil
        } else {
            doc.deleteHistory(from: doc.historyPosition)
        }
    }
}

/// Where the History Brush source marker is: a snapshot, or a History row.
struct HistorySource {
    var snapshotID: UUID?
    var row: Int?

    @MainActor static func current(_ doc: DocumentModel) -> HistorySource {
        guard let s = doc.historyBrushSource else { return HistorySource(snapshotID: doc.snapshots.first?.id, row: nil) }
        if let id = s.snapshotID { return HistorySource(snapshotID: id, row: nil) }
        // the newest row that still holds that state
        let n = doc.historyLabels.count
        for i in stride(from: n - 1, through: 0, by: -1) where doc.historyDocument(at: i) == s.document {
            return HistorySource(snapshotID: nil, row: i)
        }
        return HistorySource(snapshotID: nil, row: nil)
    }
}

/// A snapshot's thumbnail (rendered once per snapshot, small).
private struct SnapshotThumb: View {
    let doc: DocumentModel
    let snapshot: DocumentModel.Snapshot
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color(white: 0.3))
            if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit) }
        }
        .overlay(Rectangle().stroke(Color.white.opacity(0.15), lineWidth: 1))
        .task(id: snapshot.id) { image = await HistoryActions.thumbnailOffMain(snapshot, doc: doc) }
    }
}

// MARK: - Actions

@MainActor enum HistoryActions {
    private static var thumbs: [UUID: CGImage] = [:]

    static func thumbnail(_ s: DocumentModel.Snapshot, doc: DocumentModel) -> CGImage? {
        if let t = thumbs[s.id] { return t }
        let t = render(s.document, doc.renderer)
        thumbs[s.id] = t
        return t
    }

    /// The same, rendered off the main thread (a 100 MP photo's first develop takes a second).
    static func thumbnailOffMain(_ s: DocumentModel.Snapshot, doc: DocumentModel) async -> CGImage? {
        if let t = thumbs[s.id] { return t }
        let d = s.document, r = doc.renderer
        let t = await Task.detached(priority: .userInitiated) { render(d, r) }.value
        thumbs[s.id] = t
        return t
    }

    nonisolated private static func render(_ d: PhotonDocument, _ r: DocumentRenderer) -> CGImage? {
        let scale = 48 / CGFloat(max(d.canvas.width, d.canvas.height, 1))
        let extent = CGRect(x: 0, y: 0, width: max(1, (CGFloat(d.canvas.width) * scale).rounded()), height: max(1, (CGFloat(d.canvas.height) * scale).rounded()))
        let img = r.render(d, scale: scale).cropped(to: extent)
        return r.cgImage(img, colorSpace: d.canvas.colorSpace)
    }

    /// A symbol for a History row, by what the step was.
    static func symbol(for label: String) -> String {
        let l = label.lowercased()
        if l.contains("brush") || l.contains("pencil") || l.contains("paint") { return "paintbrush" }
        if l.contains("eraser") { return "eraser" }
        if l.contains("layer") { return "square.3.layers.3d" }
        if l.contains("select") || l.contains("marquee") || l.contains("lasso") { return "rectangle.dashed" }
        if l.contains("transform") || l.contains("move") { return "arrow.up.and.down.and.arrow.left.and.right" }
        if l.contains("size") || l.contains("crop") || l.contains("canvas") { return "crop" }
        if l.contains("type") || l.contains("text") { return "textformat" }
        if l.contains("mask") { return "circle.lefthalf.filled" }
        if l.contains("snapshot") { return "camera" }
        return "square.stack.3d.up"
    }

    /// History ▸ New Snapshot of a state other than the current one.
    static func snapshot(of d: PhotonDocument, doc: DocumentModel) {
        doc.takeSnapshot(of: d)
    }

    /// Create New Document from Current State: an untitled document holding `d`, named after the
    /// state, with a copy of the package's files it uses.
    @discardableResult
    static func newDocument(from d: PhotonDocument, name: String, doc: DocumentModel, session: DocumentSession) -> DocumentModel? {
        do {
            let target = try DocumentPackage.newUntitled()
            let p = try doc.package.saveAs(to: target.directory, d)
            DocumentFileState.shared.noteCreatedUntitled(p)
            let m = DocumentModel(document: d, package: p, fileURL: nil)
            m.untitledName = name
            m.markDirty()
            session.add(m)
            DocumentFileState.shared.didOpen(m, session: session)
            return m
        } catch {
            session.alert = "Couldn't make a new document: \(error.localizedDescription)"
            return nil
        }
    }

    /// A one-field name prompt (nil = cancelled).
    static func askName(title: String, value: String) -> String? {
        let a = NSAlert()
        a.messageText = title
        let f = NSTextField(string: value)
        f.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        a.accessoryView = f
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let s = f.stringValue.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }
}
