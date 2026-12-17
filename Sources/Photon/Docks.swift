import PhotonCore
import SwiftUI

/// A column of panels beside the photo. Its width is fixed by the workspace and its contents are
/// laid out to that width and clipped, so nothing in it can push it past the window's edge.
struct DockView: View {
    let side: DockSide
    let width: CGFloat
    @Bindable var model: LibraryModel

    private static let padding: CGFloat = 10
    /// The width the scroll view really gives its contents (less than the dock's when a
    /// scroll bar takes room).
    @State private var contentWidth: CGFloat = 0

    var body: some View {
        let ws = WorkspaceController.shared
        let inner = max(0, (contentWidth > 0 ? min(contentWidth, width) : width) - Self.padding * 2)
        let ids = ws.layout.dock(side).panels.filter { PanelRegistry.applies($0, model) }
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 10) {
                if side == .right { PhotoHeader(model: model) }
                if model.current == nil {
                    if side == .right {
                        Text("No photo selected").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 40)
                    }
                } else {
                    ForEach(ids, id: \.self) { id in
                        PanelContent(id: id, model: model)
                            .environment(\.panelHost, PanelHost(id: id, floating: false))
                    }
                }
                if ids.isEmpty || model.current == nil, ws.drag != nil {
                    Text("Drop panels here")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 80)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(.tertiary))
                }
            }
            .environment(\.panelWidth, inner)
            .padding(Self.padding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { contentWidth = $0 }
        }
        .scrollIndicators(.automatic)
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(Color(white: 0.15))
        .clipped()
        .disabled(model.source == nil)
        .background {
            GeometryReader { g in
                Color.clear.preference(key: DockFrameKey.self, value: [side: g.frame(in: .named(WorkspaceController.space))])
            }
        }
    }
}

/// File name, size and Reset All, at the top of the right dock.
struct PhotoHeader: View {
    @Bindable var model: LibraryModel

    var body: some View {
        if let item = model.current {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.master.lastPathComponent + (item.copyLabel.map { "  ·  " + $0 } ?? ""))
                        .font(.headline).lineLimit(1).truncationMode(.middle)
                    if let s = model.source {
                        // which file is edited: the RAW of a pair, with its JPEG only a partner
                        Text("\(Int(model.edit.workingSize(s.size).width)) × \(Int(model.edit.workingSize(s.size).height))\(item.isRAW ? "  ·  RAW" : "")\(item.partnerKind.map { " + \($0) partner" } ?? "")")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .help(item.editingNote)
                Spacer(minLength: 6)
                Button("Reset All") { model.resetAll() }.controlSize(.small).disabled(model.edit.isDefault)
            }
            .padding(.horizontal, 2)
        }
    }
}

/// The dock's inner edge: a 1-pt line with a wider grip. Drag to resize, double-click for the
/// default width.
struct DockResizeHandle: View {
    let side: DockSide
    /// The width the dock is drawn at now.
    let width: CGFloat
    @State private var start: CGFloat?
    @State private var hovering = false

    var body: some View {
        let ws = WorkspaceController.shared
        let active = hovering || start != nil
        ZStack(alignment: side == .right ? .leading : .trailing) {
            Color(white: 0.15)
            Rectangle().fill(active ? Color.accentColor.opacity(0.8) : Color.black.opacity(0.55))
                .frame(width: active ? 2 : 1)
        }
        .frame(width: 5)
        .overlay {
            MouseTracker(cursor: .resizeLeftRight, threshold: 1,
                         onHover: { h in withAnimation(.easeOut(duration: 0.1)) { hovering = h } },
                         onDoubleClick: { ws.update { $0.setWidth(side, WorkspaceLayout.defaultDockWidth) } },
                         onDrag: { m in
                             if start == nil { start = width }
                             let dx = m.translation.width
                             ws.update(animated: false) { $0.setWidth(side, Double((start ?? width) + (side == .right ? -dx : dx))) }
                         },
                         onEnd: { _ in start = nil })
        }
        .help("Drag to resize the panel. Double-click for the default width.")
    }
}

/// The filmstrip's top edge: drag to make the thumbnails bigger or smaller.
struct FilmstripResizeHandle: View {
    let height: CGFloat
    @State private var start: CGFloat?
    @State private var hovering = false

    var body: some View {
        let ws = WorkspaceController.shared
        let active = hovering || start != nil
        ZStack(alignment: .top) {
            Color(white: 0.12)
            Rectangle().fill(active ? Color.accentColor.opacity(0.8) : Color.black.opacity(0.55))
                .frame(height: active ? 2 : 1)
        }
        .frame(height: 5)
        .overlay {
            MouseTracker(cursor: .resizeUpDown, threshold: 1,
                         onHover: { h in withAnimation(.easeOut(duration: 0.1)) { hovering = h } },
                         onDoubleClick: { ws.update { $0.setFilmstripHeight(WorkspaceLayout.defaultFilmstripHeight) } },
                         onDrag: { m in
                             if start == nil { start = height }
                             ws.update(animated: false) { $0.setFilmstripHeight(Double((start ?? height) - m.translation.height)) }
                         },
                         onEnd: { _ in start = nil })
        }
        .help("Drag to resize the filmstrip. Double-click for the default size.")
    }
}

/// While a panel is dragged: the drop line in the target dock and a tag under the pointer.
struct PanelDragOverlay: View {
    var body: some View {
        let ws = WorkspaceController.shared
        if let d = ws.drag {
            ZStack(alignment: .topLeading) {
                if case .dock(let side, _, let y) = d.target, let f = ws.dockFrames[side] {
                    HStack(spacing: 0) {
                        Circle().stroke(Color.accentColor, lineWidth: 2).frame(width: 7, height: 7)
                        Rectangle().fill(Color.accentColor).frame(height: 2)
                    }
                    .frame(width: f.width - 16)
                    .position(x: f.midX, y: y)
                }
                HStack(spacing: 6) {
                    Image(systemName: d.target == .float ? "macwindow.badge.plus" : "line.3.horizontal")
                        .font(.system(size: 10, weight: .semibold))
                    Text(PanelRegistry.title(d.id).uppercased()).font(.caption.weight(.semibold)).tracking(0.8)
                    if d.target == .float { Text("Float").font(.caption).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor.opacity(0.7), lineWidth: 1))
                .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                .fixedSize()
                .position(x: d.location.x + 70, y: d.location.y + 4)
            }
            .allowsHitTesting(false)
        }
    }
}
