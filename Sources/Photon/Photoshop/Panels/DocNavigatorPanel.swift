import AppKit
import PhotonCore
import SwiftUI

// Window ▸ Navigator in Compose: the whole picture with a box round what the window shows, and the zoom.

extension DocumentModel {
    /// The canvas points under the window's corners (its outline on the picture, turned with the view).
    var navigatorBox: [CGPoint] {
        let v = viewSize, m = mapping
        guard v.width > 0, m.scale > 0 else { return [] }
        return [CGPoint(x: 0, y: 0), CGPoint(x: v.width, y: 0), CGPoint(x: v.width, y: v.height), CGPoint(x: 0, y: v.height)].map(m.toCanvas)
    }
    /// The canvas point in the middle of the window.
    var navigatorCentre: CGPoint { mapping.toCanvas(CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)) }

    /// Moves the view so `p` (canvas px) is in its middle.
    func navigatorCentre(on p: CGPoint) {
        let s = mapping.scale, c = canvasSize
        let q = CanvasMapping.turned(CGPoint(x: (min(max(p.x, 0), c.width) - c.width / 2) * s, y: (min(max(p.y, 0), c.height) - c.height / 2) * s), viewRotation, viewFlipped)
        setPan(CGSize(width: -q.x, height: -q.y))
    }

    /// The zooms the slider goes between.
    var navigatorZooms: ClosedRange<CGFloat> { min(fitScale() * PSView.backing, 1) / 4...Self.maxZoom }
}

/// The box's colour (Panel Options).
enum NavigatorColor: String, CaseIterable {
    case red, blue, green, yellow, magenta, cyan, white, black
    var label: String { rawValue.capitalized }
    var color: Color {
        switch self {
        case .red: Color(red: 1, green: 0.2, blue: 0.2)
        case .blue: Color(red: 0.25, green: 0.5, blue: 1)
        case .green: Color(red: 0.2, green: 0.85, blue: 0.3)
        case .yellow: Color(red: 1, green: 0.9, blue: 0.2)
        case .magenta: Color(red: 1, green: 0.3, blue: 0.9)
        case .cyan: Color(red: 0.2, green: 0.9, blue: 0.95)
        case .white: .white
        case .black: .black
        }
    }
}

struct DocNavigatorPanel: View {
    let session: DocumentSession
    @AppStorage("ps.navigator.color") private var colour = NavigatorColor.red.rawValue

    var body: some View {
        PanelSection(title: "Navigator", accessory: AnyView(menu)) {
            if let doc = session.active {
                VStack(spacing: 8) {
                    DocNavigatorPicture(doc: doc, colour: (NavigatorColor(rawValue: colour) ?? .red).color)
                    DocNavigatorZoom(doc: doc)
                }
                .id(doc.id)
            } else {
                Text("No document").font(.caption).foregroundStyle(.tertiary).frame(maxWidth: .infinity, minHeight: 90)
            }
        }
    }

    private var menu: some View {
        Menu {
            Picker("View Box Color", selection: $colour) {
                ForEach(NavigatorColor.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
            }
        } label: { Image(systemName: "line.3.horizontal") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("The colour of the box")
    }
}

private struct DocNavigatorPicture: View {
    let doc: DocumentModel
    let colour: Color
    @State private var image: CGImage?
    /// How far from the box's middle it was picked up.
    @State private var grab: CGSize?
    /// ⌘-drag: the area to zoom to.
    @State private var area: CGRect?
    @Environment(\.panelWidth) private var panelWidth
    static let edge: CGFloat = 480

    private struct Key: Equatable { var revision: Int; var size: CGSize }
    private var aspect: CGFloat { doc.canvasSize.height / max(doc.canvasSize.width, 1) }
    private var height: CGFloat { min(240, max(80, (panelWidth.flatMap { $0 > 0 ? $0 - 24 : nil } ?? 240) * aspect)) }

    var body: some View {
        GeometryReader { g in
            let k = min(g.size.width / max(doc.canvasSize.width, 1), g.size.height / max(doc.canvasSize.height, 1))
            let size = CGSize(width: doc.canvasSize.width * k, height: doc.canvasSize.height * k)
            let o = CGPoint(x: (g.size.width - size.width) / 2, y: (g.size.height - size.height) / 2)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.25)
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.high)
                        .frame(width: size.width, height: size.height).offset(x: o.x, y: o.y)
                }
                Path { p in
                    let pts = doc.navigatorBox.map { CGPoint(x: o.x + $0.x * k, y: o.y + $0.y * k) }
                    guard pts.count == 4 else { return }
                    p.addLines(pts); p.closeSubpath()
                    // what's past the picture's edge isn't part of the box
                    p = p.intersection(Path(CGRect(origin: o, size: size).insetBy(dx: 0.75, dy: 0.75)))
                }
                .stroke(colour, lineWidth: 1.5)
                if let area {
                    Rectangle().stroke(colour, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        .frame(width: area.width, height: area.height).offset(x: area.minX, y: area.minY)
                }
            }
            .contentShape(Rectangle())
            .suiteSpot("Navigator picture")
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    guard k > 0 else { return }
                    func canvas(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - o.x) / k, y: (p.y - o.y) / k) }
                    if area != nil || (grab == nil && NSEvent.modifierFlags.contains(.command)) {
                        area = CGRect(x: min(v.startLocation.x, v.location.x), y: min(v.startLocation.y, v.location.y),
                                      width: abs(v.translation.width), height: abs(v.translation.height))
                        return
                    }
                    let p = canvas(v.location)
                    if grab == nil {
                        // picked up inside the box it moves with the pointer; a click outside brings it there
                        let s = canvas(v.startLocation), c = doc.navigatorCentre
                        var box = Path(); box.addLines(doc.navigatorBox); box.closeSubpath()
                        grab = box.contains(s) ? CGSize(width: s.x - c.x, height: s.y - c.y) : .zero
                    }
                    doc.navigatorCentre(on: CGPoint(x: p.x - grab!.width, y: p.y - grab!.height))
                }
                .onEnded { _ in
                    if let a = area, a.width > 3, a.height > 3, k > 0 {
                        doc.fit(CGRect(x: (a.minX - o.x) / k, y: (a.minY - o.y) / k, width: a.width / k, height: a.height / k))
                    }
                    grab = nil; area = nil
                })
            .allowsWindowActivationEvents(SuiteSpot.on)                 // the suite's window is never in front
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .help("Drag the box to move the view; ⌘-drag to zoom to an area")
        .task(id: Key(revision: doc.revision, size: doc.canvasSize)) {
            if image != nil { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            let d = doc.document, r = doc.renderer, s = min(1, Self.edge / max(doc.canvasSize.width, doc.canvasSize.height, 1))
            let made = await Task.detached(priority: .utility) { r.cgImage(r.render(d, scale: s), colorSpace: d.canvas.colorSpace) }.value
            if !Task.isCancelled { image = made }
        }
    }
}

/// The zoom in percent, out and in, and the slider between them.
private struct DocNavigatorZoom: View {
    let doc: DocumentModel
    @State private var text = ""
    @FocusState private var focused: Bool

    private var shown: String { FieldStepping.format(Double(doc.effectiveZoom) * 100, decimals: 2, trim: true) + "%" }

    var body: some View {
        let zooms = doc.navigatorZooms
        HStack(spacing: 6) {
            TextField("", text: $text)
                .textFieldStyle(.plain).multilineTextAlignment(.trailing).monospacedDigit().font(.caption)
                .focused($focused)
                .frame(width: 52).padding(.horizontal, 4).padding(.vertical, 2)
                .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 3))
                .onSubmit { submit() }
                .onExitCommand { text = shown; focused = false }
                .onChange(of: focused) { _, f in if !f { submit() } }
                .help("Zoom")
            PresetPanelButton(icon: "minus.magnifyingglass", help: "Zoom out") { doc.zoomStep(-1) }
            Slider(value: Binding(get: { log2(Double(min(max(doc.effectiveZoom, zooms.lowerBound), zooms.upperBound))) },
                                  set: { doc.setZoom(CGFloat(pow(2, $0))) }),
                   in: log2(Double(zooms.lowerBound))...log2(Double(zooms.upperBound)))
                .controlSize(.mini)
            PresetPanelButton(icon: "plus.magnifyingglass", help: "Zoom in") { doc.zoomStep(1) }
        }
        .onAppear { text = shown }
        .onChange(of: shown) { _, s in if !focused { text = s } }
    }

    private func submit() {
        guard text != shown else { return }
        if let v = FieldStepping.parse(text.replacingOccurrences(of: "%", with: "")), v > 0 { doc.setZoom(CGFloat(v / 100)) }
        text = shown
    }
}
