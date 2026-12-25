import PhotonCore
import SwiftUI

/// The document windows side by side, each pane with its tabs. The active one is the canvas the tools work
/// on; the others show their pictures as they change, and a click makes one of them active.
struct DocPanesView: View {
    @Bindable var session: DocumentSession
    /// The floating window it fills; nil in the main one.
    var group: UUID?
    static let space = "doc.panes"

    var body: some View {
        GeometryReader { g in
            let panes = session.windows[group], frames = panes.frames(in: g.size), active = session.activeView
            ZStack(alignment: .topLeading) {
                ForEach(panes.panes) { p in
                    if let f = frames[p.id], f.width > 0, f.height > 0 {
                        pane(p, active, frames).frame(width: f.width, height: f.height).clipped().offset(x: f.minX, y: f.minY)
                    }
                }
                ForEach(panes.dividers(in: g.size), id: \.divider) { d in
                    DocPaneDivider(session: session, group: group, divider: d.divider, area: g.size)
                        .frame(width: d.frame.width, height: d.frame.height).offset(x: d.frame.minX, y: d.frame.minY)
                }
            }
            .background { DocPaneAnchor(group: group, frames: frames) }
        }
        .coordinateSpace(.named(Self.space))
    }

    private func pane(_ p: DocPanes.Pane, _ active: DocView?, _ frames: [UUID: CGRect]) -> some View {
        VStack(spacing: 0) {
            PSTabBar(session: session, pane: p, group: group)
            if let v = session.view(p.front) {
                Group {
                    if v === active { DocCanvasView(doc: v.doc, session: session) } else { DocPassiveCanvas(view: v, session: session) }
                }
                .id(v.id)
                .suiteSpot("Window \(session.title(v))")
                .dropDestination(for: URL.self) { urls, loc in
                    let urls = PresetFiles.take(urls)
                    guard !urls.isEmpty else { return true }
                    if session.activeView !== v { session.activate(v) }
                    session.place(urls, into: v.doc, at: v.doc.mapping.toCanvas(loc))
                    return true
                }
            }
        }
        .overlay { if session.tabDrag?.over == p.id { Rectangle().strokeBorder(PSLook.accent, lineWidth: 2).allowsHitTesting(false) } }
    }
}

/// A tab on its way to another pane.
struct DocTabDrag: Equatable { var view: UUID, over: UUID? }

private struct DocPaneDivider: View {
    let session: DocumentSession
    let group: UUID?
    let divider: DocPanes.Divider
    let area: CGSize
    @State private var start: DocPanes?
    @State private var hovering = false

    var body: some View {
        let upright = divider.row == nil
        ZStack {
            Color(white: 0.15)
            Rectangle().fill(hovering || start != nil ? Color.accentColor.opacity(0.8) : Color.black.opacity(0.55))
                .frame(width: upright ? 1 : nil, height: upright ? nil : 1)
        }
        .overlay {
            MouseTracker(cursor: upright ? .resizeLeftRight : .resizeUpDown, threshold: 1, onHover: { hovering = $0 },
                         onDrag: { m in
                             if start == nil { start = session.windows[group] }
                             if let s = start { session.windows[group].drag(divider, by: upright ? m.translation.width : m.translation.height, from: s, in: area) }
                         },
                         onEnd: { _ in start = nil })
        }
        .suiteSpot("Pane divider \(divider.column)\(divider.row.map { ".\($0)" } ?? "")")
    }
}

/// A window that isn't the active one.
private struct DocPassiveCanvas: View {
    @Bindable var view: DocView
    let session: DocumentSession

    var body: some View {
        GeometryReader { g in
            let doc = view.doc
            let _ = doc.followLive()
            let s = view.state, m = view.mapping(in: g.size)
            ZStack(alignment: .topLeading) {
                DocCanvasRepresentable(doc: doc, session: session, passive: view, state: CanvasViewState(
                    revision: doc.revision, zoom: s.zoom, pan: s.pan, rotation: s.rotation, flipped: s.flipped, pattern: s.pattern, crop: view.leads ? doc.cropState.placement : nil,
                    tool: .hand, spaceHand: false, transforming: false, proof: PSViewOptions.shared.proof(for: doc),
                    channels: doc.shownColorChannels, spots: doc.shownSpots, spotTick: doc.liveSpots?.tick ?? 0, light: FloatLooks.shared[doc]))
                ChannelsOverlay(doc: doc, mapping: m).allowsHitTesting(false)
                if PSViewOptions.shared.showsSelectionEdges || doc.quickMask { SelectionOverlay(doc: doc, mapping: m).allowsHitTesting(false) }
            }
        }
        .clipped()
    }
}

/// Window ▸ Arrange.
struct ArrangeMenuItems: View {
    let session: DocumentSession
    var body: some View {
        ForEach(DocPanes.Arrangement.allCases.dropLast(), id: \.self) { a in PSMenuItem(id: "arrange.\(a.rawValue)") }
        PSMenuItem(id: "arrange.tabs")
        Divider()
        PSMenuItems(["arrange.cascade", "arrange.float", "arrange.floatAll"])
        Divider()
        PSMenuItems(["arrange.matchZoom", "arrange.matchLocation", "arrange.matchRotation", "arrange.matchAll"])
        Divider()
        PSMenuItem(id: "arrange.newWindow", title: session.active.map { "New Window for “\($0.title)”" } ?? "New Window")
    }
}
