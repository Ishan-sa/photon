import AppKit
import PhotonCore
import SwiftUI

/// The middle of the module: the book's pages.
struct BookCentre: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = BookSession.shared

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { g in
                ZStack {
                    Color(white: 0.2)
                    if s.book.pages.isEmpty {
                        VStack(spacing: 12) {
                            Text("The book has no pages yet").font(.title3)
                            Text("Auto Layout fills it with the photos in the filmstrip. Add Page starts an empty one.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                            HStack { Button("Auto Layout") { Task { await s.autoLayout(model) } }.disabled(model.items(s.use).isEmpty); Button("Add Page") { s.addPage() } }
                        }
                        .padding(30)
                    } else if s.looks == .multi { multi } else { large(g.size) }
                }
            }
            toolbar
        }
    }

    private var shape: CGFloat { s.book.pageSize.height / s.book.pageSize.width }

    private var multi: some View {
        ScrollViewReader { r in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: s.thumb * 2 + 2), spacing: 28)], spacing: 24) {
                    ForEach(Array(s.book.spreads.enumerated()), id: \.offset) { _, two in spread(two, CGSize(width: s.thumb, height: s.thumb * shape)).zIndex(two.left == s.page || two.right == s.page ? 1 : 0) }
                }
                .padding(24)
            }
            .onChange(of: s.page) { _, p in r.scrollTo(p) }
        }
    }

    private func large(_ g: CGSize) -> some View {
        let across: CGFloat = s.looks == .spread ? 2 : 1, w = max(60, min((g.width - 60) / across, (g.height - 76) / shape)).rounded(.down), size = CGSize(width: w, height: w * shape)
        return Group {
            if s.looks == .spread, let two = s.book.spreads.first(where: { $0.left == s.page || $0.right == s.page }) { spread(two, size) } else { page(s.page, size) }
        }
    }

    private func spread(_ two: (left: Int?, right: Int?), _ z: CGSize) -> some View {
        HStack(spacing: 1) {
            ForEach([two.left, two.right].indices, id: \.self) { i in
                if let p = i == 0 ? two.left : two.right { page(p, z) } else { Color.clear.frame(width: z.width, height: z.height + 20) }
            }
        }
    }

    private func page(_ i: Int, _ z: CGSize) -> some View {
        VStack(spacing: 4) {
            BookPageView(model: model, index: i, size: z)
            Text(s.book.name(i)).font(.caption).foregroundStyle(i == s.page ? .primary : .secondary).frame(height: 16)
        }
        .id(i)
        .zIndex(i == s.page ? 1 : 0)            // the photo carried off it goes over the others
    }

    private var toolbar: some View {
        HStack(spacing: 14) {
            Picker("View", selection: $s.looks) { ForEach(BookSession.Looks.allCases, id: \.self) { Image(systemName: $0.symbol).help($0.label).accessibilityLabel($0.label).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
            button("chevron.left", "Previous page (⌘←)", off: s.page == 0) { s.turn(by: -1) }
            button("chevron.right", "Next page (⌘→)", off: s.page >= s.book.pages.count - 1) { s.turn(by: 1) }
            Picker("Use:", selection: $s.use) { ForEach(ModuleUse.allCases, id: \.self) { Text($0.label).tag($0) } }.fixedSize().controlSize(.small).help("The photos Auto Layout takes")
            if s.looks == .multi { Slider(value: $s.thumb, in: 90...420).frame(width: 110).controlSize(.mini).accessibilityLabel("Page size") }
            Spacer(minLength: 0)
            if let p = s.problem { Text(p).font(.callout).foregroundStyle(.yellow).lineLimit(1).help(p) }
            Text("\(s.name.map { $0 + "  ·  " } ?? "")\(s.book.pages.count) page\(s.book.pages.count == 1 ? "" : "s")").font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 14).frame(height: 34).background(Color(white: 0.15))
    }
    private func button(_ symbol: String, _ help: String, off: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 13)).frame(width: 18, height: 18).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(off).opacity(off ? 0.35 : 1).help(help).accessibilityLabel(help)
    }
}

/// One page: its picture, and the mouse on its cells.
private struct BookPageView: View {
    @Bindable var model: LibraryModel
    let index: Int
    let size: CGSize
    @Bindable private var s = BookSession.shared
    @Environment(\.displayScale) private var scale
    @State private var picture: CGImage?
    @State private var missing: Set<String> = []
    /// This view of the page: another may have taken over by the time it goes.
    @State private var me = UUID()
    /// What the mouse is on: a cell, or the yellow square that carries its photo.
    private enum Target: Equatable { case cell(Int), square(Int), page }
    @State private var over: Target?
    /// What was pressed and where, and the photo's place then.
    @State private var held: (on: Target, at: CGPoint, was: Book.Cell?)?
    /// How far the selected photo has been carried towards another cell.
    @State private var carried: CGSize?

    /// All that the picture depends on.
    private struct Key: Equatable { var frame: Book; var page: Book.Page; var index: Int, count: Int; var edits: [String: EditSettings]; var width: CGFloat }

    var body: some View {
        if s.book.pages.indices.contains(index) { content(s.book.pages[index]) }
    }

    @ViewBuilder private func content(_ page: Book.Page) -> some View {
        let have = s.photos(page.cells.compactMap(\.photo), model), k = size.width / s.book.pageSize.width, boxes = page.layout.boxes(s.book.pageSize), on = s.page == index
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.white).shadow(color: .black.opacity(0.45), radius: 5, y: 2)
            if let picture { Image(decorative: picture, scale: scale).resizable() }
            ForEach(page.cells.indices, id: \.self) { i in
                if boxes.photos.indices.contains(i) { cell(page, i, boxes.photos[i].applying(.init(scaleX: k, y: k)), on && s.cell == i, k) }
            }
            if s.guides, let t = boxes.text, page.text.isEmpty, page.layout != .title {
                Text("Text").font(.caption).foregroundStyle(.gray).frame(width: t.width * k, height: t.height * k).border(Color.gray.opacity(0.5)).offset(x: t.minX * k, y: t.minY * k).allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay { if on { Rectangle().stroke(Color.accentColor, lineWidth: 2).allowsHitTesting(false) } }
        .overlay { mouse(boxes.photos, k) }
        .dropDestination(for: URL.self) { urls, at in
            guard let u = urls.first, model.items.contains(where: { $0.id == u }) else { return false }
            return s.drop(u, page: index, cell: boxes.photos.firstIndex { $0.contains(CGPoint(x: at.x / k, y: at.y / k)) })
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { s.frames[index] = (me, $0) }
        .onDisappear { if s.frames[index]?.view == me { s.frames[index] = nil } }
        .task(id: Key(frame: { var b = s.book; b.pages = []; return b }(), page: page, index: index, count: s.book.pages.count, edits: have.mapValues(\.settings), width: size.width)) { await draw(have) }
        .accessibilityElement(children: .combine).accessibilityLabel(s.book.name(index)).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func draw(_ have: [String: SlidePhoto]) async {
        let b = s.book, i = index, ppi = size.width * scale / (b.pageSize.width / 72), cache = s.cache
        let r = await Task.detached(priority: .userInitiated) { () -> (CGImage, Set<String>)? in
            autoreleasepool { () -> (CGImage, Set<String>)? in
                guard let r = try? BookRenderer(b, preview: ppi, cache: cache, find: { have[$0] }), let cg = try? r.image(i) else { return nil }
                return (cg, Set(r.failed.map(\.photo.path)))
            }
        }.value
        guard !Task.isCancelled, let r else { return }
        picture = r.0; missing = r.1
    }

    @ViewBuilder private func cell(_ page: Book.Page, _ i: Int, _ r: CGRect, _ on: Bool, _ k: CGFloat) -> some View {
        let c = page.cells[i], place = Book.Place(index, i)
        ZStack {
            Color.clear.contentShape(Rectangle())
            if c.photo == nil, s.guides { Rectangle().fill(Color.gray.opacity(0.18)); Image(systemName: "photo").foregroundStyle(.gray) }
            if let p = c.photo, missing.contains(p) { Rectangle().fill(Color.gray.opacity(0.18)); Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help("\((p as NSString).lastPathComponent) can't be read or isn't there") }
            if on { Rectangle().stroke(Color.yellow, lineWidth: 2) }
        }
        .frame(width: r.width, height: r.height)
        .overlay {
            if on, c.photo != nil {
                RoundedRectangle(cornerRadius: 3).fill(Color.yellow).frame(width: 14, height: 14).overlay { RoundedRectangle(cornerRadius: 3).stroke(.black.opacity(0.6)) }.offset(carried ?? .zero)
            }
        }
        .offset(x: r.minX, y: r.minY)
        .zIndex(on ? 1 : 0)
    }

    private func mouse(_ boxes: [CGRect], _ k: CGFloat) -> some View {
        func target(_ p: CGPoint) -> Target {
            let at = CGPoint(x: p.x / k, y: p.y / k)
            if s.page == index, let c = s.cell, boxes.indices.contains(c), s.book[.init(index, c)]?.photo != nil, abs(at.x - boxes[c].midX) * k < 11, abs(at.y - boxes[c].midY) * k < 11 { return .square(c) }
            return boxes.firstIndex { $0.contains(at) }.map { .cell($0) } ?? .page
        }
        func press(_ p: CGPoint) {
            let t = target(p)
            s.page = index
            if case .cell(let c) = t { s.cell = c; held = (t, p, s.book[.init(index, c)]) } else { if t == .page { s.cell = nil }; held = (t, p, nil) }
        }
        return MouseTracker(cursor: cursor,
                            onClick: { held = nil },
                            onDoubleClick: { held = nil; s.looks = s.looks == .multi ? .spread : s.looks == .spread ? .single : .multi },
                            onDrag: { m in
                                switch held?.on {
                                case .cell(let c)?: if let was = held?.was, was.photo != nil { s.pan(.init(index, c), from: was, by: CGSize(width: m.translation.width / k, height: m.translation.height / k), model) }
                                case .square?: carried = m.translation
                                default: break
                                }
                            },
                            onEnd: { m in
                                if case .square(let c)? = held?.on, let at = held?.at, let f = s.frames[index]?.at {
                                    carry(.init(index, c), to: CGPoint(x: f.minX + at.x + m.translation.width, y: f.minY + at.y + m.translation.height))
                                }
                                held = nil; carried = nil
                            },
                            menu: { if s.page != index { s.page = index; s.cell = nil }; return menu() },
                            onPress: press,
                            onMove: { over = $0.map(target) })
            .accessibilityHidden(true)
    }
    private var cursor: NSCursor? {
        switch held?.on ?? over {
        case .cell(let c)?: s.book[.init(index, c)]?.photo == nil ? nil : held == nil ? .openHand : .closedHand
        case .square?: held == nil ? .pointingHand : .closedHand
        default: nil
        }
    }

    private func carry(_ from: Book.Place, to at: CGPoint) {
        guard let (p, f) = s.frames.first(where: { $0.value.at.contains(at) }).map({ ($0.key, $0.value.at) }), s.book.pages.indices.contains(p) else { return }
        let k = size.width / s.book.pageSize.width, x = CGPoint(x: (at.x - f.minX) / k, y: (at.y - f.minY) / k)
        guard let c = s.book.pages[p].layout.boxes(s.book.pageSize).photos.firstIndex(where: { $0.contains(x) }) else { return }
        s.change("Swap") { $0.swap(from, .init(p, c)) }
        s.page = p; s.cell = c
    }

    /// The right-click menu, for the page it was opened on.
    private func menu() -> [LRMenuItem] {
        let now = s.book.pages[index].layout
        return [.menu("Page Layout", Book.Layout.allCases.map { l in .action(l.label, checked: l == now) { s.setLayout(l) } }),
                .action("Add Page") { s.addPage() }, .action("Add Blank Page") { s.addPage(.blank) }, .divider,
                .action("Move Page Back", enabled: s.book.canMove(index, by: -1)) { s.movePage(-1) }, .action("Move Page Forward", enabled: s.book.canMove(index, by: 1)) { s.movePage(1) }, .divider,
                .action("Remove Photo from Page", enabled: s.selected.flatMap { s.book[$0]?.photo } != nil) { s.removePhoto() }, .action("Remove Page") { s.removePage() }]
    }
}

// MARK: - Panels

struct BookDock: View {
    let side: DockSide
    let width: CGFloat
    @Bindable var model: LibraryModel
    @Bindable private var s = BookSession.shared

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if side == .left { BookListPanel(model: model); CollectionsPanel(model: model) } else {
                        BookSettingsPanel()
                        BookAutoPanel(model: model)
                        BookPagePanel()
                        BookCellPanel()
                        BookTextPanel()
                        BookBackgroundPanel()
                        BookOutputPanel()
                    }
                }
                .padding(10)
                .environment(\.panelWidth, max(0, width - 20))
            }
            Divider()
            HStack(spacing: 8) {
                if side == .left { Button("Export JPEG…") { s.export(pdf: false, model) }.help("Every page as a JPEG, in a new folder") } else {
                    Button("Export Book to PDF…") { s.export(pdf: true, model) }.help("The whole book as a PDF, with its bleed, for a printer")
                }
            }
            .buttonStyle(.bordered).controlSize(.regular).lineLimit(1).disabled(s.book.pages.isEmpty)
            .frame(maxWidth: .infinity).padding(8)
        }
        .frame(width: width)
        .background(Color(white: 0.15))
    }
}

private struct BookListPanel: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = BookSession.shared
    var body: some View {
        PanelSection(title: "Books", accessory: AnyView(Button { s.askName(model) } label: { Image(systemName: "plus") }.buttonStyle(.plain)
            .help("Save this book under a name (⌘S)").accessibilityLabel("Create Saved Book"))) {
            row("Unsaved Book", s.name == nil) { s.openUnsaved() }
            ForEach(s.saved) { t in
                row(t.name, s.name == t.name) { s.open(t) }.contextMenu { Button("Delete Book") { s.delete(t, model) } }
            }
        }
    }
    private func row(_ n: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(n).font(.callout).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.vertical, 3)
                .background(on ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct BookSettingsPanel: View {
    @Bindable private var s = BookSession.shared
    var body: some View {
        PanelSection(title: "Book Settings") {
            Picker("Size", selection: s.bind(\.size)) { ForEach(Book.Size.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
            Toggle("Covers", isOn: s.bind(\.cover)).help("The first page is the front cover and the last the back")
            ShowSlider(title: "Bleed", value: s.bind(\.bleed), range: Book.bleeds, normal: 0.125, suffix: "in", decimals: 3)
                .help("How far past the page's edges the PDF goes, for the printer to cut off. Ask yours; many want 0.125 in")
        }
    }
}

private struct BookAutoPanel: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = BookSession.shared
    var body: some View {
        PanelSection(title: "Auto Layout") {
            Picker("Preset", selection: $s.auto) { ForEach(Book.Auto.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
            HStack {
                Button("Auto Layout") { Task { await s.autoLayout(model) } }.disabled(model.items(s.use).isEmpty).help("Makes the book's pages anew from the photos in Use, below. Undo brings the old ones back")
                Button("Clear Layout") { s.clear() }.disabled(s.book.pages.isEmpty)
            }
            .controlSize(.small)
        }
    }
}

private struct BookPagePanel: View {
    @Bindable private var s = BookSession.shared
    var body: some View {
        PanelSection(title: "Page") {
            if let p = s.current {
                Text(s.book.name(s.page)).font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 6)], spacing: 6) {
                    ForEach(Book.Layout.allCases, id: \.self) { l in
                        Button { s.setLayout(l) } label: { BookLayoutIcon(layout: l, page: s.book.pageSize, on: p.layout == l) }.buttonStyle(.plain).help(l.label).accessibilityLabel(l.label)
                    }
                }
            }
            HStack {
                Button("Add Page") { s.addPage() }
                Button("Add Blank") { s.addPage(.blank) }
            }
            .controlSize(.small)
            HStack {
                Button { s.movePage(-1) } label: { Image(systemName: "arrow.left") }.disabled(!s.book.canMove(s.page, by: -1)).help("Move Page Back").accessibilityLabel("Move Page Back")
                Button { s.movePage(1) } label: { Image(systemName: "arrow.right") }.disabled(!s.book.canMove(s.page, by: 1)).help("Move Page Forward").accessibilityLabel("Move Page Forward")
                Button("Remove Page") { s.removePage() }.disabled(s.current == nil)
            }
            .controlSize(.small)
            Picker("Page Numbers", selection: s.bind(\.pageNumbers)) { ForEach(Book.Numbers.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
                .help("Covers, blank pages and pages filled by a photo have none")
        }
    }
}

private struct BookLayoutIcon: View {
    let layout: Book.Layout
    let page: CGSize
    let on: Bool
    var body: some View {
        let k = 36 / max(page.width, page.height), z = CGSize(width: page.width * k, height: page.height * k), b = layout.boxes(page)
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.white)
            ForEach(b.photos.indices, id: \.self) { i in let r = b.photos[i]; Rectangle().fill(Color(white: 0.6)).frame(width: r.width * k, height: r.height * k).offset(x: r.minX * k, y: r.minY * k) }
            if let t = b.text {
                let lines = layout == .oneText ? 2 : 3
                VStack(spacing: 2) { ForEach(0..<lines, id: \.self) { _ in Rectangle().fill(layout == .title ? Color.white : Color(white: 0.45)).frame(height: 1.5) } }
                    .frame(width: t.width * k * 0.7).frame(width: t.width * k, height: t.height * k).offset(x: t.minX * k, y: t.minY * k)
            }
        }
        .frame(width: z.width, height: z.height).clipped()
        .padding(3).overlay { RoundedRectangle(cornerRadius: 3).stroke(on ? Color.accentColor : .clear, lineWidth: 2) }
        .contentShape(Rectangle())
    }
}

private struct BookCellPanel: View {
    @Bindable private var s = BookSession.shared
    var body: some View {
        PanelSection(title: "Cell") {
            if let c = s.selected.flatMap({ s.book[$0] }), let path = c.photo {
                Text((path as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                ShowSlider(title: "Zoom", value: Binding { s.bind(cell: \.zoom, 1).wrappedValue * 100 } set: { s.bind(cell: \.zoom, 1).wrappedValue = $0 / 100 }, range: 10...400, normal: 100, suffix: "%")
                    .help("100% just fills the cell. Less shows more of the photo")
                HStack {
                    Button("Fill Cell") { change(1) }
                    Button("Whole Photo") { change(Book.Cell.zooms.lowerBound) }
                    Button("Remove") { s.removePhoto() }.help("Take the photo off the page (Delete)")
                }
                .controlSize(.small)
                if s.current?.layout.isFull == false {
                    TextField("Text below the photo", text: Binding { c.caption ?? "" } set: { v in s.bind(cell: \.caption, nil).wrappedValue = v.isEmpty ? nil : v }).textFieldStyle(.roundedBorder).font(.callout)
                }
            } else { Text("Click a photo on a page. Drag photos here from the filmstrip.").font(.caption).foregroundStyle(.secondary) }
        }
    }
    private func change(_ zoom: Double) { if let p = s.selected { s.change("Zoom") { $0[p]?.zoom = zoom; $0[p]?.x = 0; $0[p]?.y = 0 } } }
}

private struct BookTextPanel: View {
    @Bindable private var s = BookSession.shared
    var body: some View {
        PanelSection(title: "Text") {
            Picker("Photo Text", selection: s.bind(\.photoText)) { ForEach(Slideshow.Caption.allCases.filter { $0 != .custom }, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
            if s.book.photoText != .none { ShowSlider(title: "Photo Text Size", value: s.bind(\.photoTextSize), range: 4...36, normal: 9, suffix: "pt", decimals: 1) }
            if let p = s.current, p.layout.hasText {
                TextField("\(s.book.name(s.page)) text", text: s.bind(page: \.text, ""), axis: .vertical).textFieldStyle(.roundedBorder).font(.callout).lineLimit(2...8)
                ShowSlider(title: "Size", value: s.bind(page: \.textSize, 14), range: 6...120, normal: p.layout == .title ? 40 : 14, suffix: "pt")
                Picker("Position", selection: s.bind(page: \.anchor, .center)) { ForEach(Slideshow.Anchor.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
            } else { Text("Pages with text: \(Book.Layout.allCases.filter(\.hasText).map(\.label).joined(separator: ", ")).").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct BookBackgroundPanel: View {
    @Bindable private var s = BookSession.shared
    var body: some View {
        PanelSection(title: "Background") {
            ShowColor(title: "All Pages", color: s.bind(\.background))
            if s.current != nil {
                Toggle("This Page's Own", isOn: Binding { s.current?.background != nil } set: { on in s.bind(page: \.background, nil).wrappedValue = on ? s.book.background : nil })
                if let c = s.current?.background { ShowColor(title: "This Page", color: Binding { c } set: { s.bind(page: \.background, nil).wrappedValue = $0 }) }
            }
        }
    }
}

private struct BookOutputPanel: View {
    @Bindable private var s = BookSession.shared
    var body: some View {
        PanelSection(title: "Output") {
            ShowSlider(title: "Resolution", value: s.bind(\.resolution), range: Book.resolutions, normal: 300, suffix: "ppi")
            ShowSlider(title: "JPEG Quality", value: s.bind(\.quality), range: 1...100, normal: 90)
            Picker("Sharpening", selection: s.bind(\.sharpening)) { ForEach(PrintLayout.Sharpening.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
            Picker("Media", selection: s.bind(\.media)) { ForEach(PrintLayout.Media.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
        }
    }
}

/// Photos mode's Book menu.
struct BookMenu: Commands {
    let model: LibraryModel
    var body: some Commands {
        let s = BookSession.shared, here = model.module == .book
        CommandMenu("Book") {
            Group {
                Button("Create Saved Book…  (⌘S)") { s.askName(model) }
                Divider()
                Button("Auto Layout") { Task { await s.autoLayout(model) } }
                Button("Clear Layout") { s.clear() }
                Divider()
                Button("Add Page  (⇧⌘N)") { s.addPage() }
                Button("Add Blank Page  (⌥⇧⌘N)") { s.addPage(.blank) }
                Button("Remove Page  (⇧⌘⌫)") { s.removePage() }
                Divider()
                Button("Multi-Page  (⌘E)") { s.looks = .multi }
                Button("Spread  (⌘R)") { s.looks = .spread }
                Button("Single Page  (⌘T)") { s.looks = .single }
                Button("Show Guides  (⇧⌘H)") { s.guides.toggle() }
                Divider()
                Button("Export Book to PDF…") { s.export(pdf: true, model) }
                Button("Export Book to JPEG…") { s.export(pdf: false, model) }
            }
            .disabled(!here)
        }
    }
}
