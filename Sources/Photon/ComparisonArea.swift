import AppKit
import PhotonCore
import SwiftUI

/// Before/After, Reference, Compare and Survey views (`model.viewLayout` ≠ .single).
struct ComparisonArea: View {
    @Bindable var model: LibraryModel
    @State private var cache = PaneSourceCache()
    /// Before/After: one photo split by a divider instead of two side by side.
    @AppStorage("beforeAfterSplit") private var baSplit = false
    /// Before/After: left/right (true) or top/bottom.
    @AppStorage("beforeAfterLeftRight") private var baLeftRight = true
    @State private var splitFraction: CGFloat = 0.5
    @State private var referenceTargeted = false

    static let backdrop = Color(red: 0.09, green: 0.09, blue: 0.1)
    static let gutter = Color(white: 0.04)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                switch model.viewLayout {
                case .single, .grid, .people: EmptyView()
                case .beforeAfter: beforeAfter
                case .reference: reference
                case .compare: compare
                case .survey: survey
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Self.backdrop)
        .onAppear(perform: fillDefaults)
        .onChange(of: model.viewLayout) { fillDefaults() }
        .onChange(of: model.currentID) {
            // the candidate can't also be the select
            if model.viewLayout == .compare, model.compareID == model.currentID { stepCandidate(1) }
        }
        .onChange(of: model.items.map(\.id)) { fillDefaults() }
    }

    private var ids: [URL] { model.items.map(\.id) }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: Self.symbol(model.viewLayout)).foregroundStyle(.secondary)
            Text(model.viewLayout.label).font(.callout.weight(.medium))
            Divider().frame(height: 16)
            switch model.viewLayout {
            case .beforeAfter: beforeAfterControls
            case .reference: referenceControls
            case .compare: compareControls
            case .survey: surveyControls
            case .single, .grid, .people: EmptyView()
            }
            Spacer(minLength: 8)
            Button { model.viewLayout = .single } label: { Label("Loupe", systemImage: "rectangle") }
                .controlSize(.small)
                .help("Back to the single photo (E or Esc)")
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Color(white: 0.13))
    }

    static func symbol(_ l: ViewLayout) -> String {
        switch l {
        case .single: "rectangle"
        case .beforeAfter: "rectangle.split.2x1"
        case .reference: "pin"
        case .compare: "rectangle.split.2x1.fill"
        case .survey: "square.grid.2x2"
        case .grid: "square.grid.3x3"
        case .people: "person.2.crop.square.stack"
        }
    }

    private var beforeAfterControls: some View {
        HStack(spacing: 10) {
            Picker("", selection: $baSplit) {
                Text("Side by Side").tag(false)
                Text("Split").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            .help("Two copies side by side, or one photo with a divider you can drag")
            Picker("", selection: $baLeftRight) {
                Image(systemName: "rectangle.split.2x1").help("Left / Right").tag(true)
                Image(systemName: "rectangle.split.1x2").help("Top / Bottom").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            .help("Left / Right or Top / Bottom")
            hint("Before = default settings.  Y left/right, ⌥Y top/bottom, ⇧Y split, \\ or Esc to leave")
        }
    }

    private var referenceControls: some View {
        HStack(spacing: 10) {
            Button { model.referenceID = model.currentID } label: { Label("Set Active as Reference", systemImage: "pin") }
                .controlSize(.small)
                .disabled(model.currentID == nil || model.referenceID == model.currentID)
                .help("Lock the photo you're editing on the left")
            hint("Edits apply to the active photo")
        }
    }

    private var compareControls: some View {
        let pool = CompareCycle.pool(items: ids, selection: model.selection, select: model.currentID)
        let at = model.compareID.flatMap { pool.firstIndex(of: $0) }
        return HStack(spacing: 8) {
            ControlGroup {
                Button { stepCandidate(-1) } label: { Image(systemName: "chevron.left") }
                    .keyboardShortcut(.leftArrow, modifiers: .option)
                    .help("Previous candidate (⌥←)")
                Button { stepCandidate(1) } label: { Image(systemName: "chevron.right") }
                    .keyboardShortcut(.rightArrow, modifiers: .option)
                    .help("Next candidate (⌥→)")
            }
            .controlSize(.small).fixedSize()
            .disabled(pool.count < 1)
            if let at { Text("\(at + 1) of \(pool.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            Button { swapSelectAndCandidate() } label: { Label("Swap", systemImage: "arrow.left.arrow.right") }
                .controlSize(.small).disabled(model.compareID == nil)
                .help("Swap the select and the candidate")
            Button { makeCandidateSelect() } label: { Label("Make Select", systemImage: "checkmark.circle") }
                .controlSize(.small).disabled(model.compareID == nil)
                .help("The candidate becomes the select; the next photo becomes the candidate")
        }
    }

    private var surveyControls: some View {
        let n = surveyIDs.count
        return hint(n > 1 ? "\(n) photos.  Click one to edit it, × to drop it from the survey"
                          : "Select several photos in the filmstrip (⌘-click, ⇧-click) to survey them")
    }

    private func hint(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
    }

    // MARK: Pane chrome

    /// A pane with a slim bar on top naming its role and photo.
    private func labeled<Accessory: View, Pane: View>(_ role: String, _ id: URL?, highlight: Bool = false,
                                                      @ViewBuilder accessory: () -> Accessory = { EmptyView() },
                                                      @ViewBuilder pane: () -> Pane) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(role).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(highlight ? Color.accentColor : .primary)
                Text(name(id)).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                accessory()
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Color(white: 0.115))
            pane()
        }
    }

    private func name(_ id: URL?) -> String {
        guard let id else { return "" }
        return model.items.first { $0.id == id }?.master.lastPathComponent ?? id.lastPathComponent
    }

    private func pill(_ s: String) -> some View {
        Text(s).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
            .background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white)
            .padding(12)
            .allowsHitTesting(false)
    }

    private func emptyPane(_ title: String, _ detail: String, symbol: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light))
            Text(title).font(.callout.weight(.medium))
            Text(detail).font(.caption).multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Self.backdrop)
    }

    private func pair<A: View, B: View>(leftRight: Bool = true, @ViewBuilder _ a: () -> A, @ViewBuilder _ b: () -> B) -> some View {
        let layout = leftRight ? AnyLayout(HStackLayout(spacing: 1)) : AnyLayout(VStackLayout(spacing: 1))
        return layout { a(); b() }.background(Self.gutter)
    }

    // MARK: Before / After

    @ViewBuilder private var beforeAfter: some View {
        let id = model.currentID
        if id == nil {
            emptyPane("No photo", "Pick a photo in the filmstrip.", symbol: "photo")
        } else if baSplit {
            labeled("Before / After", id) {
                PhotoPane(model: model, cache: cache, id: id, look: .split(fraction: splitFraction, leftRight: baLeftRight), drivesCanvas: true)
                    .overlay { SplitDivider(fraction: $splitFraction, leftRight: baLeftRight) }
                    .overlay(alignment: .topLeading) { pill("Before") }
                    .overlay(alignment: baLeftRight ? .topTrailing : .bottomLeading) { pill("After") }
            }
        } else {
            pair(leftRight: baLeftRight) {
                labeled("Before", id) { PhotoPane(model: model, cache: cache, id: id, look: .before) }
            } _: {
                labeled("After", id) { PhotoPane(model: model, cache: cache, id: id, drivesCanvas: true) }
            }
        }
    }

    // MARK: Reference

    private var reference: some View {
        pair {
            labeled("Reference", model.referenceID) {
                referenceMenu
            } pane: {
                Group {
                    if let ref = model.referenceID {
                        PhotoPane(model: model, cache: cache, id: ref)
                    } else {
                        emptyPane("No reference photo", "Drag a photo here, or choose one with Set as Reference.", symbol: "pin")
                    }
                }
                .overlay {
                    if referenceTargeted {
                        Rectangle().strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false)
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    let wanted = Set(urls.map { $0.standardizedFileURL.path })
                    guard let item = model.items.first(where: { wanted.contains($0.master.standardizedFileURL.path)
                        || ($0.companion.map { wanted.contains($0.standardizedFileURL.path) } ?? false) }) else { return false }
                    model.referenceID = item.id
                    return true
                } isTargeted: { referenceTargeted = $0 }
            }
        } _: {
            labeled("Active", model.currentID, highlight: true) {
                if let id = model.currentID { PhotoPane(model: model, cache: cache, id: id, drivesCanvas: true) }
                else { emptyPane("No photo", "Pick a photo in the filmstrip.", symbol: "photo") }
            }
        }
    }

    private var referenceMenu: some View {
        Menu {
            Button("Set Active Photo as Reference") { model.referenceID = model.currentID }
                .disabled(model.currentID == nil)
            Divider()
            Section("Photos") {
                ForEach(model.items) { item in
                    Button {
                        model.referenceID = item.id
                    } label: {
                        if item.id == model.referenceID { Label(item.master.lastPathComponent, systemImage: "checkmark") }
                        else { Text(item.master.lastPathComponent) }
                    }
                }
            }
        } label: {
            Text("Set as Reference").font(.system(size: 11))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Choose the reference photo (or drag one here from the filmstrip)")
    }

    // MARK: Compare

    private var compare: some View {
        pair {
            labeled("Select", model.currentID, highlight: true) {
                if let id = model.currentID { PhotoPane(model: model, cache: cache, id: id, drivesCanvas: true) }
                else { emptyPane("No photo", "Pick a photo in the filmstrip.", symbol: "photo") }
            }
        } _: {
            labeled("Candidate", model.compareID) {
                if let c = model.compareID { PhotoPane(model: model, cache: cache, id: c) }
                else { emptyPane("No candidate", "Open more than one photo to compare.", symbol: "photo.on.rectangle") }
            }
        }
    }

    private func stepCandidate(_ d: Int) {
        model.compareID = CompareCycle.step(model.compareID, by: d, items: ids, selection: model.selection, select: model.currentID)
    }

    private func swapSelectAndCandidate() {
        guard let c = model.compareID, let s = model.currentID else { return }
        makeCurrent(c)
        model.compareID = s
    }

    /// Lightroom's Make Select: the candidate becomes the select and the next photo the candidate.
    private func makeCandidateSelect() {
        guard let c = model.compareID else { return }
        makeCurrent(c)
        model.compareID = CompareCycle.step(c, by: 1, items: ids, selection: model.selection, select: c)
    }

    // MARK: Survey

    /// The selected photos in filmstrip order, or just the current one.
    private var surveyIDs: [URL] {
        let picked = ids.filter { model.selection.contains($0) }
        if picked.count > 1 { return picked }
        return model.currentID.map { [$0] } ?? []
    }

    private var survey: some View {
        let list = surveyIDs
        let aspects = list.map(aspect)
        let typical = aspects.isEmpty ? 1.5 : aspects.sorted()[aspects.count / 2]
        return GeometryReader { geo in
            let inner = CGSize(width: geo.size.width - 28, height: geo.size.height - 28)
            let grid = SurveyGrid.fit(count: list.count, in: inner, aspect: typical, spacing: 12, caption: 22)
            VStack(spacing: 12) {
                ForEach(grid.rowRanges(count: list.count), id: \.lowerBound) { row in
                    HStack(spacing: 12) {
                        ForEach(row, id: \.self) { i in
                            SurveyTile(model: model, cache: cache, id: list[i], aspect: aspects[i],
                                       isCurrent: list[i] == model.currentID, canRemove: list.count > 1,
                                       select: { makeCurrent(list[i]) }, remove: { dropFromSurvey(list[i]) })
                                .frame(width: grid.cell.width, height: grid.cell.height)
                        }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .overlay {
            if list.isEmpty { emptyPane("Nothing to survey", "Select photos in the filmstrip.", symbol: "square.grid.2x2") }
        }
        .onChange(of: list.count, initial: true) { _, n in cache.capacity = max(10, n + 2) }
    }

    /// Width / height of a photo as it will show (after turns and crop), as best known right now.
    private func aspect(_ id: URL) -> CGFloat {
        if let item = model.items.first(where: { $0.id == id }),
           let src = (id == model.currentID && model.source?.url == item.master) ? model.source : cache.sources[item.master] {
            let e = model.settings(for: id)
            let full = e.crop.isFull ? e.workingSize(src.size) : Pipeline.outputSize(src, e)
            if full.width > 0, full.height > 0 { return full.width / full.height }
        }
        if let t = model.thumbnail(id), t.size.height > 0 { return t.size.width / t.size.height }
        return 1.5
    }

    private func dropFromSurvey(_ id: URL) {
        let remaining = surveyIDs.filter { $0 != id }
        var keep = model.selection.subtracting([id])
        if id == model.currentID, let next = remaining.first {
            makeCurrent(next)
            keep.insert(next)
        }
        model.selection = keep
    }

    // MARK: Model helpers

    /// Makes `id` the photo being edited without dropping the rest of the selection.
    private func makeCurrent(_ id: URL) {
        guard id != model.currentID else { return }
        let keep = model.selection
        model.select(id)
        model.selection = keep.union([id])
    }

    /// Reference and candidate photos when the layout needs one and none (or a stale one) is set.
    private func fillDefaults() {
        let all = ids
        switch model.viewLayout {
        case .reference:
            if model.referenceID.map({ !all.contains($0) }) ?? true { model.referenceID = defaultReference() }
        case .compare:
            if model.compareID.map({ !all.contains($0) || $0 == model.currentID }) ?? true {
                model.compareID = CompareCycle.defaultCandidate(items: all, selection: model.selection, select: model.currentID)
            }
        default: break
        }
    }

    /// Another selected photo if there is one, else the photo before the current one in the filmstrip.
    private func defaultReference() -> URL? {
        let all = ids
        if let other = all.first(where: { model.selection.contains($0) && $0 != model.currentID }) { return other }
        guard let cur = model.currentID, let i = all.firstIndex(of: cur) else { return all.first }
        if i > 0 { return all[i - 1] }
        return all.count > 1 ? all[1] : nil
    }
}

// MARK: - Split divider

/// The draggable line of the split Before/After view.
private struct SplitDivider: View {
    @Binding var fraction: CGFloat
    let leftRight: Bool
    @State private var hovering = false

    var body: some View {
        GeometryReader { g in
            let length = leftRight ? g.size.width : g.size.height
            let at = fraction * length
            ZStack {
                Rectangle().fill(.white.opacity(0.92))
                    .frame(width: leftRight ? 1.5 : nil, height: leftRight ? nil : 1.5)
                    .shadow(color: .black.opacity(0.6), radius: 1.5)
                Circle().fill(.black.opacity(hovering ? 0.75 : 0.55))
                    .overlay(Circle().strokeBorder(.white.opacity(0.92), lineWidth: 1.5))
                    .overlay(Image(systemName: leftRight ? "arrow.left.and.right" : "arrow.up.and.down")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(.white))
                    .frame(width: 28, height: 28)
                    .shadow(color: .black.opacity(0.4), radius: 3)
            }
            .frame(width: leftRight ? 28 : g.size.width, height: leftRight ? g.size.height : 28)
            .contentShape(Rectangle())
            .position(x: leftRight ? at : g.size.width / 2, y: leftRight ? g.size.height / 2 : at)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("split")).onChanged { v in
                guard length > 0 else { return }
                fraction = min(0.98, max(0.02, (leftRight ? v.location.x : v.location.y) / length))
            })
            .onHover { inside in
                hovering = inside
                if inside { (leftRight ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
            }
        }
        .coordinateSpace(.named("split"))
    }
}

// MARK: - Survey tile

private struct SurveyTile: View {
    @Bindable var model: LibraryModel
    var cache: PaneSourceCache
    let id: URL
    let aspect: CGFloat
    let isCurrent: Bool
    let canRemove: Bool
    let select: () -> Void
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        GeometryReader { g in
            let area = CGSize(width: g.size.width, height: max(1, g.size.height - 22))
            let w = min(area.width, area.height * aspect), h = w / max(0.01, aspect)
            VStack(spacing: 6) {
                PhotoPane(model: model, cache: cache, id: id, syncsView: false, fitPadding: 0, onClick: select)
                    .frame(width: w, height: h)
                    .overlay(RoundedRectangle(cornerRadius: 1.5)
                        .strokeBorder(isCurrent ? Color.white : Color.white.opacity(hovering ? 0.35 : 0.1), lineWidth: isCurrent ? 2 : 1)
                        .allowsHitTesting(false))
                    .overlay(alignment: .topTrailing) {
                        if canRemove {
                            Button(action: remove) {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                    .frame(width: 18, height: 18)
                                    .background(.black.opacity(hovering ? 0.75 : 0.45), in: Circle())
                                    .overlay(Circle().strokeBorder(.white.opacity(hovering ? 0.6 : 0.25), lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                            .padding(6)
                            .opacity(hovering || isCurrent ? 1 : 0.7)
                            .help("Drop from the survey (deselects it)")
                        }
                    }
                HStack(spacing: 5) {
                    if model.isEdited(id) { Circle().fill(Color.orange).frame(width: 5, height: 5) }
                    Text(model.items.first { $0.id == id }?.master.lastPathComponent ?? id.lastPathComponent)
                        .font(.system(size: 11, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? .primary : .secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: w)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .onHover { hovering = $0 }
    }
}
