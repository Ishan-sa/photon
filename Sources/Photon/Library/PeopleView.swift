import PhotonCore
import SwiftUI

/// Library ▸ People: Named People over Unnamed People, or one person's faces with the ones that look like them.
struct PeopleView: View {
    @Bindable var model: LibraryModel
    private var people: PeopleModel { model.people }
    @AppStorage("people.size") private var size = 120.0

    var body: some View {
        VStack(spacing: 0) {
            bar
            if people.finding == .off, people.named.isEmpty, people.unnamed.isEmpty { welcome } else { faces }
        }
        .background(Color(white: 0.16))
        .onAppear { people.photosChanged(model) }
        .onChange(of: model.catalog.marksChanged) { people.sort(model) }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Button { model.goToGrid() } label: { Label("Grid", systemImage: "square.grid.3x3") }.controlSize(.small)
            Text("People").font(.callout.weight(.medium))
            if let p = people.person {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                Text(p).font(.callout)
                Button("All People") { people.person = nil }.controlSize(.small)
            }
            Spacer(minLength: 8)
            if let p = people.progress {
                ProgressView(value: Double(p.done), total: Double(max(p.of, 1))).frame(width: 90).controlSize(.small)
                Text("Finding faces: \(p.done) of \(p.of)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            Image(systemName: "person.crop.square").font(.caption).foregroundStyle(.secondary)
            Slider(value: $size, in: 70...220).controlSize(.mini).frame(width: 90).accessibilityLabel("Face size")
            Menu {
                Picker("Find Faces", selection: Binding(get: { people.finding }, set: { people.finding = $0; people.photosChanged(model) })) {
                    Text("Off").tag(PeopleModel.Finding.off)
                    Text("Only in People View").tag(PeopleModel.Finding.asNeeded)
                    Text("In Every Folder I Open").tag(PeopleModel.Finding.always)
                }.pickerStyle(.inline)
                Divider()
                Button("Forget Found Faces") { people.forget(model) }
            } label: { Image(systemName: "gearshape") }
                .menuStyle(.borderlessButton).fixedSize().help("When Photon looks for faces").accessibilityLabel("Finding faces")
        }
        .padding(.horizontal, 12).frame(height: 32).background(Color(white: 0.13))
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            Image(systemName: "person.2.crop.square.stack").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Find the people in your photos").font(.title3.weight(.medium))
            Text("Photon can look for faces and stack the ones that look alike, so you can name them. It happens on this Mac, in the background, and nothing leaves it. Names become keywords.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            HStack(spacing: 10) {
                Button("Find Faces in Every Folder I Open") { people.finding = .always; people.photosChanged(model) }
                Button("Only Find Faces in People View") { people.finding = .asNeeded; people.photosChanged(model) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: size, maximum: size * 1.35), spacing: 14, alignment: .top)] }

    private func title(_ t: String, _ n: Int) -> some View {
        HStack { Text(t).font(.headline); Text("\(n)").font(.callout.monospacedDigit()).foregroundStyle(.secondary); Spacer() }.padding(.top, 6)
    }

    @ViewBuilder private var faces: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let p = people.person, let who = people.named.first(where: { $0.name == p }) {
                    let like = people.unnamed.filter { $0.suggestion == p }
                    title("Confirmed", who.faces.count)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) { ForEach(who.faces) { FaceCell(model: model, stack: .init(faces: [$0], suggestion: nil), size: size, single: true) } }
                    title("Similar", like.reduce(0) { $0 + $1.faces.count })
                    if like.isEmpty { Text("No other faces look like \(p).").font(.callout).foregroundStyle(.secondary) }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) { ForEach(like) { s in ForEach(s.faces) { FaceCell(model: model, stack: .init(faces: [$0], suggestion: p), size: size) } } }
                } else {
                    title("Named People", people.named.count)
                    if people.named.isEmpty { Text("Type a name under a face below, or drag it onto a named person.").font(.callout).foregroundStyle(.secondary) }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) { ForEach(people.named, id: \.name) { p in PersonCell(model: model, name: p.name, faces: p.faces, size: size) } }
                    title("Unnamed People", people.unnamed.reduce(0) { $0 + $1.faces.count })
                    if people.unnamed.isEmpty { Text(people.progress == nil ? "No unnamed faces." : "Looking…").font(.callout).foregroundStyle(.secondary) }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                        ForEach(people.unnamed) { s in
                            if s.faces.count > 1, people.open.contains(s.id) {
                                ForEach(s.faces) { FaceCell(model: model, stack: .init(faces: [$0], suggestion: s.suggestion), size: size, parent: $0.id == s.id ? s : nil) }
                            } else { FaceCell(model: model, stack: s, size: size) }
                        }
                    }
                }
            }
            .padding(16)
        }
        .contentShape(Rectangle())
        .onTapGesture { people.selected = [] }
    }
}

/// A face's picture.
struct FacePicture: View {
    let model: LibraryModel, face: PersonFace, size: Double
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            Color(white: 0.22)
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
        }
        .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: "\(face.id) \(face.rect)") { image = await model.people.portrait(face) }
    }
}

private struct PersonCell: View {
    let model: LibraryModel, name: String, faces: [PersonFace], size: Double
    @State private var over = false
    var body: some View {
        VStack(spacing: 4) {
            FacePicture(model: model, face: faces[0], size: size)
                .overlay(alignment: .topTrailing) { CountBadge(n: faces.count) }
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(over ? Color.accentColor : .clear, lineWidth: 3) }
            Text(name).font(.callout).lineLimit(1).frame(width: size)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.people.person = name }
        .dropDestination(for: String.self) { ids, _ in
            let want = Set(ids.flatMap { $0.split(separator: " ") }.compactMap { UUID(uuidString: String($0)) })
            let list = model.people.unnamed.flatMap(\.faces).filter { want.contains($0.id) }
            guard !list.isEmpty else { return false }
            model.people.name(list, name, model)
            return true
        } isTargeted: { over = $0 }
        .contextMenu {
            Button("Show Faces") { model.people.person = name }
            Button("Show Photos") { model.keywords.show(name, model: model) }
        }
        .help("\(name): double-click for all \(faces.count) faces")
        .accessibilityElement(children: .ignore).accessibilityLabel("\(name), \(faces.count) faces").accessibilityAddTraits(.isButton)
        .accessibilityAction { model.people.person = name }
    }
}

private struct CountBadge: View {
    let n: Int
    var body: some View {
        if n > 1 { Text("\(n)").font(.caption2.monospacedDigit().bold()).foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 1.5).background(.black.opacity(0.65), in: Capsule()).padding(4) }
    }
}

/// One unnamed face or a stack of them, with its name to type under it.
private struct FaceCell: View {
    let model: LibraryModel, stack: FaceStack, size: Double
    var single = false
    /// The stack this is the first face of, spread out.
    var parent: FaceStack?
    @State private var typed = ""
    private var people: PeopleModel { model.people }
    private var ids: [UUID] { stack.faces.map(\.id) }
    private var isSelected: Bool { ids.allSatisfy(people.selected.contains) }
    /// What an action on this one is for: every selected face when it's one of them.
    private var targets: [PersonFace] {
        guard isSelected else { return stack.faces }
        return (people.unnamed.flatMap(\.faces) + people.named.flatMap(\.faces)).filter { people.selected.contains($0.id) }
    }

    var body: some View {
        VStack(spacing: 4) {
            FacePicture(model: model, face: stack.faces[0], size: size)
                .overlay(alignment: .topTrailing) { CountBadge(n: stack.faces.count) }
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 3) }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { show() }
                .simultaneousGesture(TapGesture().onEnded {
                    let add = NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.shift)
                    if !add { people.selected = Set(ids) } else if isSelected { people.selected.subtract(ids) } else { people.selected.formUnion(ids) }
                })
                .draggable(targets.map(\.id.uuidString).joined(separator: " "))
                .contextMenu { menu }
            if single { EmptyView() } else {
                HStack(spacing: 3) {
                    TextField(stack.suggestion.map { $0 + "?" } ?? "?", text: $typed)
                        .textFieldStyle(.plain).multilineTextAlignment(.center).font(.callout)
                        .onSubmit { let t = typed; typed = ""; if !t.isEmpty { people.name(targets, t, model) } }
                        .accessibilityLabel("Name")
                    if stack.suggestion != nil {
                        Button { people.confirm(.init(faces: targets, suggestion: stack.suggestion), model) } label: { Image(systemName: "checkmark.circle") }.help("Yes, it's \(stack.suggestion!)").accessibilityLabel("Confirm")
                    }
                    Button { people.remove(targets, model) } label: { Image(systemName: "xmark.circle") }.help("Remove Face").accessibilityLabel("Remove Face")
                }
                .buttonStyle(.plain).foregroundStyle(.primary).frame(width: size)
            }
        }
    }

    private func show() {
        model.select(stack.faces[0].photo); model.selection = [stack.faces[0].photo]
        people.showsRegions = true
        model.goToLoupe()
    }

    @ViewBuilder private var menu: some View {
        if let s = stack.suggestion { Button("Confirm “\(s)”") { people.confirm(.init(faces: targets, suggestion: s), model) } }
        if stack.faces.count > 1 { Button("Expand Stack") { people.open.insert(stack.id) } }
        if let parent { Button("Collapse Stack") { people.open.remove(parent.id) } }
        if single { Button("Remove Name") { people.unname(targets, model) } }
        Button("Remove Face") { people.remove(targets, model) }
        Divider()
        Button("Show in Loupe") { show() }
    }
}

/// Boxes round the faces in the Library's Loupe, each with its name to type.
struct FaceRegionsOverlay: View {
    @Bindable var model: LibraryModel
    @State private var typed = ""
    @FocusState private var focused: Bool
    private var people: PeopleModel { model.people }

    var body: some View {
        if people.showsRegions, model.module == .library, model.viewLayout == .single, !model.showOriginal, model.mode == .normal, let id = model.currentID, let src = model.source, model.canvas.full.width > 0 {
            let vt = model.currentViewTransform, full = model.canvas.full
            ZStack(alignment: .topLeading) {
                ForEach(people.faces(on: id, model)) { f in
                    if let r = FaceRects.edited(f.rect, size: src.size, model.edit) {
                        let a = vt.toView(CGPoint(x: r.minX * full.width, y: r.minY * full.height)), b = vt.toView(CGPoint(x: r.maxX * full.width, y: r.maxY * full.height))
                        box(f, CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)))
                    }
                }
                VStack { Spacer(); HStack(spacing: 8) {
                    Button("Draw Face Region") { people.draw(model) }
                    Button("Hide Face Regions") { people.showsRegions = false }
                }.controlSize(.small).padding(8).background(.black.opacity(0.55), in: Capsule()) }
                    .frame(maxWidth: .infinity).padding(.bottom, 10)
            }
            .onChange(of: people.naming, initial: true) { if people.naming != nil { typed = ""; focused = true } }
            .onChange(of: id) { people.naming = nil }
        }
    }

    private func box(_ f: PersonFace, _ r: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.85), lineWidth: 1.5)
                .shadow(color: .black, radius: 1)
                .frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY).allowsHitTesting(false)
            HStack(spacing: 4) {
                if people.naming == f.id {
                    TextField("Name", text: $typed).textFieldStyle(.plain).frame(width: 110).focused($focused)
                        .onSubmit { let t = typed; people.naming = nil; people.name([f], t, model) }
                        .onExitCommand { people.naming = nil }
                } else {
                    Button { typed = f.name ?? ""; people.naming = f.id } label: { Text(f.name ?? "?").lineLimit(1) }.buttonStyle(.plain).help("Click to type a name")
                }
                Button { people.remove([f], model) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }.buttonStyle(.plain).help("Remove Face").accessibilityLabel("Remove Face")
            }
            .font(.callout).foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 3).background(.black.opacity(0.7), in: Capsule())
            .fixedSize().position(x: r.midX, y: r.maxY + 14)
        }
    }
}
