import AppKit
import PhotonCore
import SwiftUI

// Owner: paths agent. Window ▸ Paths: the Work Path, saved paths and the active layer's vector
// mask, with thumbnails; the bottom row fills, strokes, loads as a selection, makes a work path
// from the selection, adds a vector mask, makes a new path and deletes.

struct DocPathsPanel: View {
    @Bindable var session: DocumentSession
    var body: some View {
        PanelSection(title: "Paths") {
            if let doc = session.active {
                PathsPanelBody(doc: doc, session: session)
            } else {
                Text("No document open.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct PathsPanelBody: View {
    @Bindable var doc: DocumentModel
    @Bindable var session: DocumentSession
    @State private var renaming: UUID?
    @State private var draft = ""

    private var rows: [PathTarget] {
        var r: [PathTarget] = []
        if let w = doc.document.workPath, !w.isEmpty { r.append(.work) }
        r += doc.document.paths.map { .saved($0.id) }
        if let l = doc.activeLayer, case .shape = l.content { r.append(.shape(l.id)) }
        if let l = doc.activeLayer, case .text(let t) = l.content, t.path != nil { r.append(.type(l.id)) }
        if let l = doc.activeLayer, l.vectorMask != nil { r.append(.vectorMask(l.id)) }
        return r
    }

    private func isActive(_ t: PathTarget) -> Bool {
        let st = doc.pathState
        if case .shape = t { return doc.pathTarget == t }
        if case .type = t { return doc.pathTarget == t }
        if st.deselected, !st.vectorMaskTargeted { return false }
        return doc.pathTarget == t
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 0) {
                ForEach(rows, id: \.key) { t in row(t) }
                // the empty part of the list deselects, as in Photoshop
                Color.clear.frame(height: rows.isEmpty ? 44 : 14).contentShape(Rectangle())
                    .onTapGesture { doc.selectPath(nil) }
                    .overlay {
                        if rows.isEmpty {
                            Text("Draw with the Pen\(psKeyHint("tool:pen")) to make a Work Path.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
            }
            .background(Color(white: 0.15))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            buttons
        }
    }

    @ViewBuilder private func row(_ t: PathTarget) -> some View {
        let active = isActive(t)
        HStack(spacing: 8) {
            PathThumbnail(path: DocumentModel.path(t, in: doc.document) ?? VectorPath(), canvas: doc.canvasSize)
            if case .saved(let id) = t, renaming == id {
                TextField("", text: $draft)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .onSubmit { doc.renamePath(id, to: draft); renaming = nil }
                    .onExitCommand { renaming = nil }
            } else {
                Text(doc.pathName(t)).font(.system(size: 12)).italic(!isSaved(t)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).frame(height: 34)
        .foregroundStyle(Color(white: 0.9))
        .background(active ? DocLayerRow.selection : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            switch t {
            case .saved(let id): draft = doc.pathName(t); renaming = id
            case .work: doc.saveWorkPath(name: doc.nextPathName); if case .saved(let id) = doc.pathTarget { draft = doc.pathName(.saved(id)); renaming = id }
            case .vectorMask, .shape, .type: break
            }
        }
        .simultaneousGesture(TapGesture().modifiers(.command).onEnded { doc.selectPath(t); doc.selectionFromPath(op: .replace) })
        .onTapGesture { doc.selectPath(t) }
        .contextMenu {
            if t == .work { Button("Save Path…") { doc.saveWorkPath(name: doc.nextPathName) } }
            if case .saved(let id) = t {
                Button("Rename…") { draft = doc.pathName(t); renaming = id }
                Button("Duplicate Path") { doc.duplicatePath(id) }
            }
            Button("Delete Path") { doc.selectPath(t); doc.deleteTargetPath() }
            Divider()
            Button("Make Selection") { doc.selectPath(t); doc.selectionFromPath(op: .replace) }
            Button("Fill Path") { doc.selectPath(t); doc.fillPath(color: session.foreground) }
            Button("Stroke Path") { doc.selectPath(t); doc.strokePath(session: session) }
            if !isVectorMask(t) {
                Button("Make Vector Mask") { doc.selectPath(t); doc.vectorMaskFromCurrentPath() }
            }
        }
        .help(helpText(t))
    }

    private func isSaved(_ t: PathTarget) -> Bool { if case .saved = t { return true }; return false }
    private func isVectorMask(_ t: PathTarget) -> Bool { if case .vectorMask = t { return true }; return false }

    private func helpText(_ t: PathTarget) -> String {
        switch t {
        case .work: "The Work Path: double-click to save it. ⌘-click loads it as a selection."
        case .saved: "Double-click to rename. ⌘-click loads it as a selection."
        case .vectorMask: "The layer's vector mask: the Pen tools edit it while it's selected."
        case .shape: "The shape layer's path: Path Selection, Direct Selection and the Pen edit it."
        case .type: "The path the text runs along or fills: Path Selection and Direct Selection edit it, and the text follows."
        }
    }

    private var buttons: some View {
        let has = doc.hasCurrentPath
        return HStack(spacing: 2) {
            button("circle.fill", "Fill path with foreground color", disabled: !has) { doc.fillPath(color: session.foreground) }
            button("circle", "Stroke path with brush", disabled: !has) { doc.strokePath(session: session) }
            button("circle.dashed", "Load path as a selection", disabled: !has) { doc.selectionFromPath(op: .replace) }
            button("scribble.variable", "Make work path from selection", disabled: doc.selection == nil) { doc.workPathFromSelection() }
            button("square.on.circle", "Add vector mask", disabled: doc.activeLayer == nil) {
                if has { doc.vectorMaskFromCurrentPath() } else { doc.addVectorMask(revealAll: true) }
            }
            Spacer(minLength: 0)
            button("plus.square", "Create new path") { doc.newPath() }
            button("trash", "Delete current path", disabled: rows.isEmpty || (doc.pathState.deselected && !doc.pathState.vectorMaskTargeted)) {
                doc.deleteTargetPath()
            }
        }
    }

    private func button(_ symbol: String, _ help: String, disabled: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 24, height: 20)
        }
        .buttonStyle(.borderless)
        .disabled(disabled)
        .help(help)
    }
}

private extension PathTarget {
    var key: String {
        switch self {
        case .work: "work"
        case .saved(let id): "saved-\(id)"
        case .vectorMask(let id): "vm-\(id)"
        case .shape(let id): "shape-\(id)"
        case .type(let id): "type-\(id)"
        }
    }
}

/// A path drawn small: filled grey inside, as Photoshop's Paths thumbnails.
struct PathThumbnail: View {
    let path: VectorPath
    let canvas: CGSize
    var size: CGFloat = 28

    var body: some View {
        let aspect = canvas.height > 0 ? canvas.width / canvas.height : 1
        let w = aspect >= 1 ? size : size * aspect, h = aspect >= 1 ? size / aspect : size
        Canvas { ctx, s in
            ctx.fill(Path(CGRect(origin: .zero, size: s)), with: .color(.white))
            guard canvas.width > 0, !path.isEmpty else { return }
            let t = CGAffineTransform(scaleX: s.width / canvas.width, y: s.height / canvas.height)
            let p = Path(PathEditing.closedForFill(path).applying(t).cgPath)
            ctx.fill(p, with: .color(Color(white: 0.45)))
            ctx.stroke(p, with: .color(Color(white: 0.2)), lineWidth: 0.5)
        }
        .frame(width: w, height: h)
        .overlay(Rectangle().stroke(Color.black.opacity(0.5), lineWidth: 0.5))
        .frame(width: size, height: size)
    }
}
