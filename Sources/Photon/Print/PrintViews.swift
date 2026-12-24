import AppKit
import PhotonCore
import SwiftUI

/// The middle of the module: a page with its guides and, in a package, its cells to move and size.
struct PrintCentre: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = PrintSession.shared
    @Environment(\.displayScale) private var scale
    @State private var picture: CGImage?
    @State private var problem: String?
    @State private var cache = PrintRenderer.Cache()
    /// Drawings begun, and the newest one showing.
    @State private var begun = 0
    @State private var showing = 0

    private struct Key: Equatable { var layout: PrintLayout; var ids: [URL]; var edits: [EditSettings]; var size: CGSize; var page: Int; var count: Int }

    var body: some View {
        let items = s.items(model), count = items.count, pages = s.layout.pages(for: count), page = min(s.page, pages - 1)
        let places = s.layout.places(page: page, count: count)
        let used = places.compactMap { p -> Int? in if case .photo(let i) = p.source { i } else { nil } }
        VStack(spacing: 0) {
            GeometryReader { g in
                let z = stage(g.size), k = z.width / (s.layout.paperWidth * 72)
                ZStack {
                    Color(white: 0.2).contentShape(Rectangle()).onTapGesture { s.cell = nil }
                    ZStack(alignment: .topLeading) {
                        Color.white.shadow(color: .black.opacity(0.5), radius: 8, y: 3)
                        if let picture { Image(decorative: picture, scale: scale).resizable() }             // stretched while the window is sized
                        if s.guides { PrintGuides(places: places, k: k, size: z).allowsHitTesting(false) }
                        if s.layout.style == .grid { PrintPageMouse(places: places, k: k, size: z) }
                        else { ForEach(places, id: \.cell) { PrintCellView(model: model, place: $0, k: k) } }
                        if let problem { Text(problem).foregroundStyle(.black.opacity(0.6)).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity) }
                        else if s.layout.style != .grid, s.layout.cells.isEmpty {
                            Text(s.layout.style == .picture ? "Add cells under Cells, at the right" : "Drag photos here from the filmstrip, or add cells at the right")
                                .foregroundStyle(.black.opacity(0.5)).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(width: z.width, height: z.height)
                    .coordinateSpace(name: "page")
                    .dropDestination(for: URL.self) { urls, at in drop(urls, at, k) }
                    .overlay { if s.rulers { PrintRulers(k: k, size: z).allowsHitTesting(false) } }
                    if s.layout.style == .picture, s.layout.overlaps {
                        Label("Cells overlap", systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.yellow)
                            .padding(6).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(8)
                    }
                }
                .task(id: Key(layout: s.layout, ids: used.map { items[$0].id }, edits: used.map { i in items[i].id == model.currentID ? model.edit : model.settings(for: items[i].id) }, size: z, page: page, count: count)) {
                    await draw(items, Set(used), page, z)
                }
            }
            toolbar(items.isEmpty && s.layout.style != .custom, page, pages)
        }
        .task { await s.findProfiles() }
    }

    /// The paper, as big as fits.
    private func stage(_ g: CGSize) -> CGSize {
        let room: CGFloat = s.rulers ? 76 : 48
        let w = max(40, g.width - room), h = max(40, g.height - room), k = min(w / s.layout.paperWidth, h / s.layout.paperHeight)
        return CGSize(width: (s.layout.paperWidth * k).rounded(.down), height: (s.layout.paperHeight * k).rounded(.down))
    }

    private func draw(_ items: [PhotoItem], _ used: Set<Int>, _ page: Int, _ z: CGSize) async {
        // a photo dragged in its cell is ready to draw, so every step of the drag shows
        let sliding = s.sliding
        if !sliding { try? await Task.sleep(for: .milliseconds(picture == nil ? 0 : 40)) }     // a slider is still moving
        guard !Task.isCancelled else { return }
        begun += 1
        let turn = begun, cache = cache
        let l = s.layout, photos = s.photos(items, model, only: used), own = s.pinned(model), ppi = z.width * scale / l.paperWidth
        let r = await Task.detached(priority: .userInitiated) { () -> Result<(CGImage, [Int: PrintRenderer.Placed]), Error> in
            Result { try autoreleasepool { let r = try PrintRenderer(l, photos, preview: ppi, cache: cache) { own[$0] }; return (try r.image(page: page), r.placed) } }
        }.value
        guard !Task.isCancelled || sliding, turn > showing else { return }
        showing = turn
        switch r {
        case .success(let v):
            picture = v.0; problem = nil
            if s.placed != v.1 { s.placed = v.1 }
            if LRSystem.harness { s.drawn = (v.0, (s.drawn?.times ?? 0) + 1) }
        case .failure(let e): problem = e.localizedDescription
        }
    }

    private func drop(_ urls: [URL], _ at: CGPoint, _ k: CGFloat) -> Bool {
        guard s.layout.style == .custom, let u = urls.first, let it = model.items.first(where: { $0.id == u }) else { return false }
        let photo = SlidePhoto(it, u == model.currentID ? model.edit : model.settings(for: u))
        s.drop(u, at: CGPoint(x: at.x / k / 72, y: at.y / k / 72), aspect: photo.aspect ?? 1.5, model)
        return true
    }

    private func toolbar(_ empty: Bool, _ page: Int, _ pages: Int) -> some View {
        HStack(spacing: 14) {
            button("backward.end.fill", "First page (⇧⌘←)", off: page == 0) { s.turn(to: 0, model) }
            button("chevron.left", "Previous page (⌘←)", off: page == 0) { s.turn(to: page - 1, model) }
            button("chevron.right", "Next page (⌘→)", off: page >= pages - 1) { s.turn(to: page + 1, model) }
            Picker("Use:", selection: $s.use) { ForEach(ModuleUse.allCases, id: \.self) { Text($0.label).tag($0) } }.fixedSize().controlSize(.small)
            Spacer(minLength: 0)
            Text(empty ? "No photos" : "Page \(page + 1) of \(pages)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 14).frame(height: 34).background(Color(white: 0.15))
    }

    private func button(_ symbol: String, _ help: String, off: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 13)).frame(width: 18, height: 18).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(off).opacity(off ? 0.35 : 1).help(help).accessibilityLabel(help)
    }
}

/// Margins and gutters, cells, dimensions, page bleed and the page grid. `k`: screen points per page point.
private struct PrintGuides: View {
    let places: [PrintLayout.Place]
    let k: CGFloat
    let size: CGSize
    @Bindable private var s = PrintSession.shared

    var body: some View {
        let l = s.layout
        ZStack(alignment: .topLeading) {
            if s.bleed, let b = s.unprintable {
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: size))
                    p.addRect(CGRect(x: b.left * k, y: b.top * k, width: size.width - (b.left + b.right) * k, height: size.height - (b.top + b.bottom) * k))
                }
                .fill(Color.gray.opacity(0.35), style: FillStyle(eoFill: true))
            }
            if s.pageGrid, l.style != .grid {
                Path { p in
                    let step = 72 * k / 4
                    for x in stride(from: step, to: size.width, by: step) { p.move(to: .init(x: x, y: 0)); p.addLine(to: .init(x: x, y: size.height)) }
                    for y in stride(from: step, to: size.height, by: step) { p.move(to: .init(x: 0, y: y)); p.addLine(to: .init(x: size.width, y: y)) }
                }
                .stroke(Color.blue.opacity(0.14), lineWidth: 0.5)
            }
            if s.margins, l.style == .grid {
                Path { p in
                    for x in [l.marginLeft, l.paperWidth - l.marginRight] { p.move(to: .init(x: x * 72 * k, y: 0)); p.addLine(to: .init(x: x * 72 * k, y: size.height)) }
                    for y in [l.marginTop, l.paperHeight - l.marginBottom] { p.move(to: .init(x: 0, y: y * 72 * k)); p.addLine(to: .init(x: size.width, y: y * 72 * k)) }
                    // the gutters, from margin to margin
                    for i in 0..<(l.columns - 1) {
                        for far in [false, true] {
                            let x = l.position(of: .columnSpace(i, far: far)) * 72 * k
                            p.move(to: .init(x: x, y: l.marginTop * 72 * k)); p.addLine(to: .init(x: x, y: (l.paperHeight - l.marginBottom) * 72 * k))
                        }
                    }
                    for i in 0..<(l.rows - 1) {
                        for far in [false, true] {
                            let y = l.position(of: .rowSpace(i, far: far)) * 72 * k
                            p.move(to: .init(x: l.marginLeft * 72 * k, y: y)); p.addLine(to: .init(x: (l.paperWidth - l.marginRight) * 72 * k, y: y))
                        }
                    }
                }
                .stroke(Color.gray.opacity(0.6), lineWidth: 0.5)
            }
            if s.imageCells {
                Path { p in for c in places { p.addRect(c.rect.applying(.init(scaleX: k, y: k))) } }.stroke(Color.black.opacity(0.55), lineWidth: 0.5)
            }
            if s.dimensions {
                ForEach(places, id: \.cell) { c in
                    Text("\(s.unit.text(c.rect.width / 72)) × \(s.unit.text(c.rect.height / 72)) \(s.unit.short)")
                        .font(.system(size: 10)).foregroundStyle(.white).padding(.horizontal, 4).padding(.vertical, 1).background(.black.opacity(0.6))
                        .fixedSize().offset(x: c.rect.minX * k + 3, y: c.rect.minY * k + 3)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

private struct PrintRulers: View {
    let k: CGFloat
    let size: CGSize
    @Bindable private var s = PrintSession.shared
    var body: some View {
        let u = s.unit, wide: CGFloat = 16
        // marks far enough apart to read
        let per = 72 * k / u.perInch, step = [1.0, 2, 5, 10, 20, 50, 100, 200, 500].first { per * $0 >= 28 } ?? 500
        Canvas { c, z in
            c.fill(Path(CGRect(x: 0, y: 0, width: z.width, height: wide)), with: .color(Color(white: 0.12)))
            c.fill(Path(CGRect(x: 0, y: 0, width: wide, height: z.height)), with: .color(Color(white: 0.12)))
            func marks(_ length: CGFloat, _ across: Bool) {
                for i in 0...Int(length / per / step * 4) {
                    let at = CGFloat(Double(i) * step / 4) * per, big = i % 4 == 0, n: CGFloat = big ? 9 : 4
                    let a = across ? CGPoint(x: wide + at, y: wide) : CGPoint(x: wide, y: wide + at)
                    c.stroke(Path { p in p.move(to: a); p.addLine(to: across ? .init(x: a.x, y: wide - n) : .init(x: wide - n, y: a.y)) }, with: .color(.white.opacity(0.5)), lineWidth: 0.5)
                    if big {
                        let t = Text("\(Int(Double(i) / 4 * step))").font(.system(size: 8)).foregroundStyle(.white.opacity(0.7))
                        c.draw(t, at: across ? .init(x: a.x + 2, y: 5) : .init(x: 5, y: a.y + 2), anchor: across ? .leading : .top)
                    }
                }
            }
            marks(size.width, true); marks(size.height, false)
        }
        .frame(width: size.width + wide, height: size.height + wide)
        .offset(x: -wide / 2, y: -wide / 2)
    }
}

/// The mouse on a contact sheet's page: its guides are dragged and, with Zoom to Fill, a photo inside its cell.
private struct PrintPageMouse: View {
    let places: [PrintLayout.Place]
    let k: CGFloat
    let size: CGSize
    @Bindable private var s = PrintSession.shared
    private enum Target: Equatable { case guide(PrintLayout.Guide), photo(Int) }
    @State private var over: Target?
    @State private var pressed: Target?
    /// The layout and the photo's offset when the drag began.
    @State private var start: (layout: PrintLayout, offset: CGPoint)?
    /// How far outside the page the mouse still finds a guide.
    private let edge: CGFloat = 6

    var body: some View {
        let on = pressed ?? over
        ZStack(alignment: .topLeading) {
            MouseTracker(cursor: cursor(on), threshold: 2,
                         onClick: { pressed = nil },
                         onDoubleClick: { if case .photo(let c)? = pressed { s.centre(c) } },
                         onDrag: { m in
                             guard let pressed else { return }
                             let x = m.translation.width / k, y = m.translation.height / k
                             switch pressed {
                             case .guide(let g):
                                 if start == nil { start = (s.layout, .zero) }
                                 s.drag(g, from: start!.layout, by: (g.isVertical ? x : y) / 72)
                             case .photo(let c):
                                 if start == nil { start = (s.layout, s.offset(c)); s.sliding = true }
                                 s.slide(c, from: start!.offset, by: CGSize(width: x, height: y))
                             }
                         },
                         onEnd: { _ in start = nil; pressed = nil; s.sliding = false },
                         onPress: { pressed = target(at: $0) },
                         onMove: { p in if start == nil { pressed = nil; over = p.flatMap(target) } })
                .frame(width: size.width + 2 * edge, height: size.height + 2 * edge)
                .offset(x: -edge, y: -edge)
            if case .guide(let g)? = on { line(g) }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .accessibilityHidden(true)                                  // the sliders set the same
    }

    private func cursor(_ t: Target?) -> NSCursor? {
        switch t {
        case .guide(let g): g.isVertical ? .resizeLeftRight : .resizeUpDown
        case .photo: start == nil ? .openHand : .closedHand
        case nil: nil
        }
    }

    private func target(at p: CGPoint) -> Target? {
        let at = CGPoint(x: (p.x - edge) / k, y: (p.y - edge) / k)
        if let g = s.guide(at: CGPoint(x: at.x / 72, y: at.y / 72), near: edge / k / 72) { return .guide(g) }
        return places.last { $0.rect.contains(at) }.flatMap { s.slides($0.cell) ? .photo($0.cell) : nil }
    }

    /// The guide held, with its slider's name and value.
    private func line(_ g: PrintLayout.Guide) -> some View {
        let at = s.layout.position(of: g) * 72 * k, up = g.isVertical
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.accentColor).frame(width: up ? 1 : size.width, height: up ? size.height : 1).offset(x: up ? at - 0.5 : 0, y: up ? 0 : at - 0.5)
            Text("\(g.label) \(s.unit.text(s.layout.value(of: g))) \(s.unit.short)")
                .font(.system(size: 10).monospacedDigit()).foregroundStyle(.white).padding(.horizontal, 4).padding(.vertical, 1).background(.black.opacity(0.7))
                .fixedSize()
                .alignmentGuide(.leading) { d in up ? -min(max(at + 5, 0), max(0, size.width - d.width)) : -4 }
                .alignmentGuide(.top) { d in up ? -4 : -min(max(at + 5, 0), max(0, size.height - d.height)) }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

/// A package's cell: click selects, drag moves (with ⌘ the photo inside it), the handles size it.
private struct PrintCellView: View {
    @Bindable var model: LibraryModel
    let place: PrintLayout.Place
    let k: CGFloat
    @Bindable private var s = PrintSession.shared
    @State private var start: CGRect?
    /// The photo's offset when a ⌘-drag began.
    @State private var slid: CGPoint?

    var body: some View {
        let r = place.rect.applying(.init(scaleX: k, y: k)), on = s.cell == place.cell
        // ⌘ held: the photo moves in its cell, as in Lightroom, and the cell stays
        let photo = slid != nil || ModifierState.shared.command && s.slides(place.cell)
        ZStack {
            Color.clear.contentShape(Rectangle())
            if place.source == nil { Rectangle().fill(Color.gray.opacity(0.15)) }
            if on {
                Rectangle().strokeBorder(Color.accentColor, lineWidth: 1.5)
                ForEach(0..<9, id: \.self) { i in
                    let x = i % 3 - 1, y = i / 3 - 1
                    if i != 4 {
                        Rectangle().fill(.white).overlay { Rectangle().strokeBorder(Color.accentColor) }.frame(width: 8, height: 8)
                            .contentShape(Rectangle().inset(by: -5))
                            .position(x: CGFloat(x + 1) / 2 * r.width, y: CGFloat(y + 1) / 2 * r.height)
                            .gesture(drag { s.size(place.cell, from: $0, x: x, y: y, by: $1) })
                    }
                }
            }
            if photo {
                MouseTracker(cursor: slid == nil ? .openHand : .closedHand, threshold: 2,
                             onDoubleClick: { s.centre(place.cell) },
                             onDrag: { m in
                                 if slid == nil { slid = s.offset(place.cell); s.sliding = true }
                                 s.slide(place.cell, from: slid!, by: CGSize(width: m.translation.width / k, height: m.translation.height / k))
                             },
                             onEnd: { _ in slid = nil; s.sliding = false },
                             onPress: { _ in s.cell = place.cell })
            }
        }
        .frame(width: r.width, height: r.height)
        .gesture(drag { s.move(place.cell, from: $0, by: $1) }, including: photo ? .none : .all)
        .simultaneousGesture(TapGesture().onEnded { s.cell = place.cell })
        .contextMenu { menu }
        .offset(x: r.minX, y: r.minY)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cell \(place.cell + 1), \(s.unit.text(place.rect.width / 72)) by \(s.unit.text(place.rect.height / 72)) \(s.unit.label.lowercased())")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { s.cell = place.cell }
    }

    private func drag(_ change: @escaping (CGRect, CGSize) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("page"))
            .onChanged { v in
                if start == nil { s.cell = place.cell; start = s.layout.cells.indices.contains(place.cell) ? s.layout.cells[place.cell].rect : nil }
                if let start { change(start, CGSize(width: v.translation.width / k / 72, height: v.translation.height / k / 72)) }
            }
            .onEnded { _ in start = nil }
    }

    @ViewBuilder private var menu: some View {
        Button("Rotate Cell") { s.cell = place.cell; s.rotateCell() }
        Button("Duplicate Cell") { s.cell = place.cell; s.duplicateCell() }
        Button("Delete Cell") { s.cell = place.cell; s.removeCell() }
        Divider()
        Button("Send to Front") { s.cell = place.cell; s.order(front: true) }
        Button("Send to Back") { s.cell = place.cell; s.order(front: false) }
        if s.layout.style == .custom {
            Divider()
            Button("Use the Current Photo") { if let id = model.currentID { s.layout.cells[place.cell].photo = id.path } }.disabled(model.currentID == nil)
            Button("Take Photos in Turn") { s.layout.cells[place.cell].photo = nil }.disabled(s.layout.cells.indices.contains(place.cell) && s.layout.cells[place.cell].photo == nil)
        }
    }
}

// MARK: - Panels

struct PrintDock: View {
    let side: DockSide
    let width: CGFloat
    @Bindable var model: LibraryModel
    @Bindable private var s = PrintSession.shared

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if side == .left {
                        ModuleTemplateBrowser(templates: s.templates, isCurrent: { $0.name == s.template && $0.settings.forTemplate == s.layout.forTemplate }, apply: s.apply, new: { s.askTemplateName(model) },
                                              update: { s.saveTemplate($0.name, model) }, delete: { s.deleteTemplate($0, model) })
                        CollectionsPanel(model: model)
                    } else {
                        PrintStylePanel()
                        PrintImagePanel()
                        if s.layout.style == .grid { PrintLayoutPanel() }
                        PrintGuidesPanel()
                        if s.layout.style != .grid { PrintCellsPanel(model: model) }
                        PrintPagePanel(model: model)
                        PrintJobPanel(model: model)
                    }
                }
                .padding(10)
                .environment(\.panelWidth, max(0, width - 20))
            }
            Divider()
            HStack(spacing: 8) {
                if side == .left {
                    Button("Page Setup…") { s.pageSetup() }.help("The paper and which way it lies (⇧⌘P)")
                } else if s.job == .jpeg {
                    Button("Print to File…") { s.exportJPEG(model) }.help("The pages as JPEGs")
                } else {
                    Button("Print") { s.print(model, dialog: false) }.help("One copy, on the last printer used (⌥⌘P)")
                    Button("Printer…") { s.print(model) }.help("Choose the printer and its options (⌘P)")
                }
            }
            .buttonStyle(.bordered).controlSize(.regular).lineLimit(1)
            .frame(maxWidth: .infinity).padding(8)
        }
        .frame(width: width)
        .background(Color(white: 0.15))
    }
}

/// A length, shown in the rulers' unit and kept in inches.
private struct Length: View {
    let title: String
    @Binding var inches: Double
    let range: ClosedRange<Double>
    let normal: Double
    @Bindable private var s = PrintSession.shared
    var body: some View {
        let k = s.unit.perInch
        ShowSlider(title: title, value: Binding(get: { inches * k }, set: { inches = min(max($0 / k, range.lowerBound), range.upperBound) }),
                   range: range.lowerBound * k...max(range.upperBound, range.lowerBound + 0.01) * k, normal: normal * k, suffix: s.unit.short, decimals: s.unit.decimals)
    }
}

private struct PrintStylePanel: View {
    @Bindable private var s = PrintSession.shared
    private static let papers: [(String, Double, Double)] = [("US Letter", 8.5, 11), ("US Legal", 8.5, 14), ("Tabloid", 11, 17), ("A3", 11.693, 16.535), ("A4", 8.268, 11.693), ("A5", 5.827, 8.268),
                                                             ("4 × 6 in", 4, 6), ("5 × 7 in", 5, 7), ("8 × 10 in", 8, 10), ("13 × 19 in", 13, 19)]
    var body: some View {
        let l = s.layout, turned = l.paperWidth > l.paperHeight
        let short = min(l.paperWidth, l.paperHeight), long = max(l.paperWidth, l.paperHeight)
        let at = Self.papers.firstIndex { abs($0.1 - short) < 0.02 && abs($0.2 - long) < 0.02 } ?? -1
        PanelSection(title: "Layout Style") {
            Picker("Layout Style", selection: $s.layout.style) { ForEach(PrintLayout.Style.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.radioGroup).labelsHidden()
            Picker("Paper", selection: Binding(get: { at }, set: { i in if i >= 0 { let p = Self.papers[i]; turned ? s.setPaper(p.2, p.1) : s.setPaper(p.1, p.2) } })) {
                ForEach(Self.papers.indices, id: \.self) { Text(Self.papers[$0].0).tag($0) }
                if at < 0 { Text("\(s.unit.text(l.paperWidth)) × \(s.unit.text(l.paperHeight)) \(s.unit.short)").tag(-1) }
            }
            .font(.callout)
            Picker("Orientation", selection: Binding(get: { turned }, set: { if $0 != turned { s.setPaper(l.paperHeight, l.paperWidth) } })) { Text("Portrait").tag(false); Text("Landscape").tag(true) }
                .pickerStyle(.segmented).labelsHidden()
        }
    }
}

private struct PrintImagePanel: View {
    @Bindable private var s = PrintSession.shared
    var body: some View {
        PanelSection(title: "Image Settings") {
            Toggle("Zoom to Fill", isOn: $s.layout.zoomToFill)
                .help(s.layout.style == .grid ? "Drag a photo on the page to move it inside its cell. Double-click centres it." : "⌘-drag a photo on the page to move it inside its cell. ⌘-double-click centres it.")
            Toggle("Rotate to Fit", isOn: $s.layout.rotateToFit)
            if s.layout.style == .grid { Toggle("Repeat One Photo per Page", isOn: $s.layout.repeatOne) } else {
                ShowSlider(title: "Photo Border", value: $s.layout.photoBorder, range: 0...36, normal: 0, suffix: "pt", decimals: 1)
            }
            Toggle(s.layout.style == .grid ? "Stroke Border" : "Inner Stroke", isOn: $s.layout.stroke)
            if s.layout.stroke {
                ShowColor(title: "Color", color: $s.layout.strokeColor)
                ShowSlider(title: "Width", value: $s.layout.strokeWidth, range: 0.1...20, normal: 1, suffix: "pt", decimals: 1)
            }
        }
    }
}

private struct PrintLayoutPanel: View {
    @Bindable private var s = PrintSession.shared
    var body: some View {
        let l = s.layout, w = l.paperWidth, h = l.paperHeight, cell = l.cellSize, gap = l.gaps
        PanelSection(title: "Layout") {
            Picker("Ruler Units", selection: $s.unit) { ForEach(PrintSession.Unit.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
            head("Margins")
            Length(title: "Left", inches: $s.layout.marginLeft, range: 0...w / 2, normal: 0.5)
            Length(title: "Right", inches: $s.layout.marginRight, range: 0...w / 2, normal: 0.5)
            Length(title: "Top", inches: $s.layout.marginTop, range: 0...h / 2, normal: 0.5)
            Length(title: "Bottom", inches: $s.layout.marginBottom, range: 0...h / 2, normal: 0.5)
            head("Page Grid")
            count("Rows", $s.layout.rows)
            count("Columns", $s.layout.columns)
            // spacing given: the cells take what's left; a cell size given: the spacing does
            head("Cell Spacing")
            Length(title: "Vertical", inches: Binding(get: { gap.height }, set: { v in edit { $0.spacingVertical = v; $0.cellHeight = nil; $0.keepSquare = false } }), range: 0...h / 4, normal: 0).disabled(l.rows == 1)
            Length(title: "Horizontal", inches: Binding(get: { gap.width }, set: { v in edit { $0.spacingHorizontal = v; $0.cellWidth = nil; $0.keepSquare = false } }), range: 0...w / 4, normal: 0).disabled(l.columns == 1)
            head("Cell Size")
            Length(title: "Height", inches: Binding(get: { cell.height }, set: { v in edit { $0.cellHeight = v; if $0.keepSquare { $0.cellWidth = v } } }),
                   range: PrintLayout.smallest...(h - l.marginTop - l.marginBottom) / Double(l.rows), normal: 60)
            Length(title: "Width", inches: Binding(get: { cell.width }, set: { v in edit { $0.cellWidth = v; if $0.keepSquare { $0.cellHeight = v } } }),
                   range: PrintLayout.smallest...(w - l.marginLeft - l.marginRight) / Double(l.columns), normal: 60)
            Toggle("Keep Square", isOn: $s.layout.keepSquare)
        }
    }
    /// Several settings in one change, so that none is refused half way.
    private func edit(_ f: (inout PrintLayout) -> Void) { var l = s.layout; f(&l); s.layout = l }
    private func head(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).padding(.top, 2) }
    private func count(_ t: String, _ v: Binding<Int>) -> some View {
        ShowSlider(title: t, value: Binding(get: { Double(v.wrappedValue) }, set: { v.wrappedValue = Int($0.rounded()) }), range: 1...15, normal: 1)
    }
}

private struct PrintGuidesPanel: View {
    @Bindable private var s = PrintSession.shared
    var body: some View {
        let package = s.layout.style != .grid
        PanelSection(title: package ? "Rulers, Grid & Guides" : "Guides") {
            Toggle("Show Guides", isOn: $s.guides)
            Group {
                Toggle("Rulers", isOn: $s.rulers)
                if package {
                    Picker("Ruler Units", selection: $s.unit) { ForEach(PrintSession.Unit.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
                    Toggle("Page Grid", isOn: $s.pageGrid)
                    Picker("Grid Snap", selection: $s.snap) { ForEach(PrintSession.Snap.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
                }
                Toggle("Page Bleed", isOn: $s.bleed)
                if !package { Toggle("Margins and Gutters", isOn: $s.margins) }
                Toggle("Image Cells", isOn: $s.imageCells)
                Toggle("Dimensions", isOn: $s.dimensions)
            }
            .disabled(!s.guides)
        }
    }
}

private struct PrintCellsPanel: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = PrintSession.shared
    @State private var width = 3.0
    @State private var height = 7.0
    var body: some View {
        PanelSection(title: "Cells") {
            Text("Add to Package, inches").font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 6) {
                ForEach(PrintLayout.packageSizes.indices, id: \.self) { i in
                    let z = PrintLayout.packageSizes[i]
                    Button { s.add(z.0, z.1, model) } label: { Text("\(z.0.formatted()) × \(z.1.formatted())").frame(maxWidth: .infinity) }
                        .accessibilityLabel("Add a cell of \(z.0.formatted()) by \(z.1.formatted()) inches")
                }
            }
            HStack(spacing: 4) {
                field($width); Text("×"); field($height); Text("in").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Add Cell") { s.add(width, height, model) }
            }
            .font(.callout)
            HStack {
                Button("Auto Layout") { var l = s.layout; l.autoLayout(); s.layout = l; s.page = 0; s.cell = nil }.help("All the cells again, on as few pages as they need")
                Button("Clear Layout") { s.layout.cells = []; s.page = 0 }
            }
            .disabled(s.layout.cells.isEmpty)
            if let i = s.cell, s.layout.cells.indices.contains(i) {
                let c = s.layout.cells[i]
                Text("Adjust Selected Cell").font(.caption).foregroundStyle(.secondary).padding(.top, 2)
                Length(title: "Height", inches: Binding(get: { c.height }, set: { s.size(i, from: c.rect, x: 0, y: 1, by: CGSize(width: 0, height: $0 - c.height)) }), range: PrintLayout.smallest...s.layout.paperHeight, normal: c.height)
                Length(title: "Width", inches: Binding(get: { c.width }, set: { s.size(i, from: c.rect, x: 1, y: 0, by: CGSize(width: $0 - c.width, height: 0)) }), range: PrintLayout.smallest...s.layout.paperWidth, normal: c.width)
                HStack {
                    Button("Rotate Cell") { s.rotateCell() }
                    Button("Delete Cell") { s.removeCell() }
                }
            }
            Toggle(s.layout.style == .custom ? "Lock to Photo Aspect Ratio" : "Lock Cell Shape", isOn: $s.lockAspect)
        }
        .controlSize(.small)
    }
    private func field(_ v: Binding<Double>) -> some View {
        TextField("", value: Binding(get: { v.wrappedValue }, set: { v.wrappedValue = min(max($0, PrintLayout.smallest), 60) }), format: .number).textFieldStyle(.roundedBorder).frame(width: 44)
    }
}

private struct PrintPagePanel: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = PrintSession.shared
    var body: some View {
        PanelSection(title: "Page") {
            Toggle("Page Background Color", isOn: $s.layout.pageColor)
            if s.layout.pageColor { ShowColor(title: "Color", color: $s.layout.background) }
            Toggle("Identity Plate", isOn: $s.layout.identityPlate.on)
            if s.layout.identityPlate.on {
                TextField("Name or studio", text: $s.layout.identityPlate.text).textFieldStyle(.roundedBorder).font(.callout)
                if !s.layout.identityPlate.everyImage {
                    Picker("Position", selection: $s.layout.identityPlate.anchor) { ForEach(Slideshow.Anchor.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
                }
                Picker("Angle", selection: $s.layout.identityPlate.angle) { ForEach([0, 90, 180, 270], id: \.self) { Text("\($0)°").tag($0) } }.font(.callout)
                ShowSlider(title: "Size", value: $s.layout.identityPlate.size, range: 6...200, normal: 24, suffix: "pt")
                ShowSlider(title: "Opacity", value: $s.layout.identityPlate.opacity, range: 0...100, normal: 100, suffix: "%")
                ShowColor(title: "Color", color: $s.layout.identityPlate.color)
                Toggle("Render Behind Image", isOn: $s.layout.identityPlate.behind).disabled(s.layout.identityPlate.everyImage)
                Toggle("Render on Every Image", isOn: $s.layout.identityPlate.everyImage)
            }
            Toggle("Watermarking", isOn: Binding(get: { s.layout.watermark != nil }, set: { on in if on { s.chooseWatermark(model) } else { s.layout.watermark = nil } }))
            if let w = s.layout.watermark {
                HStack {
                    Picker("", selection: Binding(get: { w.corner }, set: { s.layout.watermark?.corner = $0 })) { ForEach(WatermarkStyle.Corner.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden()
                    Button("Choose…") { s.chooseWatermark(model) }
                }
                .controlSize(.small)
                ShowSlider(title: "Size", value: Binding(get: { w.size * 100 }, set: { s.layout.watermark?.size = $0 / 100 }), range: 2...50, normal: 12, suffix: "%")
                ShowSlider(title: "Opacity", value: Binding(get: { w.opacity * 100 }, set: { s.layout.watermark?.opacity = $0 / 100 }), range: 10...100, normal: 100, suffix: "%")
            }
            if s.layout.style == .grid {
                Text("Page Options").font(.caption).foregroundStyle(.secondary).padding(.top, 2)
                Toggle("Page Numbers", isOn: $s.layout.pageNumbers)
                Toggle("Page Info", isOn: $s.layout.pageInfo)
                Toggle("Crop Marks", isOn: $s.layout.cropMarks)
            } else {
                Picker("Cut Guides", selection: $s.layout.cutGuides) { ForEach(PrintLayout.CutGuides.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
            }
            Picker("Photo Info", selection: $s.layout.caption) { ForEach(Slideshow.Caption.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
            if s.layout.caption != .none {
                if s.layout.caption == .custom { TextField("Custom text", text: $s.layout.customText).textFieldStyle(.roundedBorder).font(.callout) }
                ShowSlider(title: "Font Size", value: $s.layout.captionSize, range: 6...36, normal: 10, suffix: "pt")
            }
        }
    }
}

private struct PrintJobPanel: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = PrintSession.shared
    var body: some View {
        PanelSection(title: "Print Job") {
            Picker("Print to", selection: $s.job) { ForEach(PrintSession.Job.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
            Toggle("Draft Mode Printing", isOn: $s.layout.draft).help("Quick and rough: 100 ppi, no sharpening, colours left to the printer")
            Group {
                Toggle("Print Resolution", isOn: s.job == .jpeg ? .constant(true) : $s.layout.resolutionOn).disabled(s.job == .jpeg).help("Off: each photo at its own resolution, 72 to 720 ppi")
                if s.layout.resolutionOn || s.job == .jpeg { ShowSlider(title: "Resolution", value: $s.layout.resolution, range: 72...1440, normal: 240, suffix: "ppi") }
                Picker("Print Sharpening", selection: $s.layout.sharpening) { ForEach(PrintLayout.Sharpening.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
                if s.layout.sharpening != .off { Picker("Media Type", selection: $s.layout.media) { ForEach(PrintLayout.Media.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout) }
                if s.job == .jpeg {
                    ShowSlider(title: "JPEG Quality", value: Binding(get: { Double(s.jpegQuality) }, set: { s.jpegQuality = Int($0) }), range: 10...100, normal: 90)
                } else { Toggle("16 Bit Output", isOn: $s.layout.sixteenBit) }
                Text("Color Management").font(.caption).foregroundStyle(.secondary).padding(.top, 2)
                Picker("Profile", selection: Binding(get: { s.job == .jpeg && s.layout.profile == "printer" ? "sRGB" : s.layout.profile }, set: { v in
                    if v == "other" { s.chooseProfile(model) } else { s.layout.profile = v }
                })) {
                    if s.job == .printer { Text("Managed by Printer").tag("printer") }
                    Text("sRGB").tag("sRGB"); Text("Display P3").tag("displayP3"); Text("Adobe RGB (1998)").tag("adobeRGB")
                    ForEach(s.profiles) { Text($0.name).tag($0.path) }
                    if s.layout.profile.hasPrefix("/"), !s.profiles.contains(where: { $0.path == s.layout.profile }) { Text(((s.layout.profile as NSString).lastPathComponent as NSString).deletingPathExtension).tag(s.layout.profile) }
                    Divider()
                    Text("Other…").tag("other")
                }
                .font(.callout)
                if s.layout.profile != "printer" {
                    Picker("Intent", selection: $s.layout.intent) { ForEach(ProofIntent.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.segmented).font(.callout)
                    if s.job == .printer { Text("Turn off colour management in the printer's dialog when you use a profile here.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                Text("Print Adjustment").font(.caption).foregroundStyle(.secondary).padding(.top, 2)
                ShowSlider(title: "Brightness", value: $s.layout.brightness, range: -100...100, normal: 0)
                ShowSlider(title: "Contrast", value: $s.layout.contrast, range: -100...100, normal: 0)
            }
            .disabled(s.layout.draft)
        }
    }
}

/// Photos mode's Print menu.
struct PrintMenu: Commands {
    let model: LibraryModel
    var body: some Commands {
        let s = PrintSession.shared, here = model.module == .print
        CommandMenu("Print") {
            Button("Print…  (⌘P)") { if here { s.print(model) } else { model.goToPrint() } }.disabled(model.items.isEmpty)
            Button("Print One Copy  (⌥⌘P)") { s.print(model, dialog: false) }.disabled(!here)
            Button("Page Setup…  (⇧⌘P)") { s.pageSetup() }.disabled(!here)
            Divider()
            Button("New Template…") { s.askTemplateName(model) }.disabled(!here)
            Divider()
            Button("First Page  (⇧⌘←)") { s.turn(to: 0, model) }.disabled(!here)
            Button("Previous Page  (⌘←)") { s.turn(to: s.page - 1, model) }.disabled(!here)
            Button("Next Page  (⌘→)") { s.turn(to: s.page + 1, model) }.disabled(!here)
            Button("Last Page  (⇧⌘→)") { s.turn(to: .max, model) }.disabled(!here)
            Divider()
            Button("Show Guides  (⇧⌘H)") { s.guides.toggle() }.disabled(!here)
            Button("Show Rulers  (⌘R)") { s.rulers.toggle() }.disabled(!here)
            Button("Show Page Bleed  (⇧⌘J)") { s.bleed.toggle() }.disabled(!here)
            Button("Show Margins and Gutters  (⇧⌘M)") { s.margins.toggle() }.disabled(!here)
            Button("Show Image Cells  (⇧⌘K)") { s.imageCells.toggle() }.disabled(!here)
            Button("Show Dimensions  (⇧⌘U)") { s.dimensions.toggle() }.disabled(!here)
        }
    }
}
