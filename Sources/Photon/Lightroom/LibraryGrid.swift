import AppKit
import PhotonCore
import SwiftUI

/// Lightroom's Library Grid (G): the photos the filter shows as cells with their number, stars,
/// flag, colour label and stack. Click selects, ⌘-click adds, ⇧-click selects a run; a double-click
/// (or E, Return) opens the photo in Loupe, D in Develop. The toolbar under it (T) has the views
/// and the thumbnail size.
struct LibraryGrid: View {
    @Bindable var model: LibraryModel

    private var ws: WorkspaceController { .shared }

    var body: some View {
        let shown = model.visibleItems
        let cell = CGFloat(model.gridCellSize)
        VStack(spacing: 0) {
            if model.gridFilterBar {
                LibraryFilterBar(model: model)
                Divider()
            }
            if model.collections.shownPublished != nil {
                PublishBar(model: model)
                Divider()
            }
            // only the cells on screen are made, and they're reused as it scrolls (LibraryCollection);
            // each cell reads the model itself, so this view doesn't redraw for a thumbnail or a click
            LibraryCollection(model: model, place: .grid, token: LibraryListToken(items: shown),
                              entries: { shown.map { .photo($0) } },
                              itemSize: CGSize(width: cell, height: cell), cellStyle: Int(cell),
                              current: model.currentID, scrollsToCurrentOnAppear: true,
                              painter: model.painter.isActive(model) ? (ModifierState.shared.option ? .erase : .paint) : nil) { entry, i in
                guard case .photo(let item) = entry else { return AnyView(EmptyView()) }
                return AnyView(GridCellHost(model: model, item: item, index: i + 1, size: cell))
            }
            .overlay(alignment: .top) {
                if shown.isEmpty {
                    Text(model.catalog.showingQuickCollection ? "The Quick Collection is empty. Press B to add photos, ⌘B to go back."
                                                              : model.collections.shownPublished != nil && model.items.isEmpty ? "No photos in this published folder. Drop some on it in the Publish Services panel."
                                                              : "No photos match the filter.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.top, 80)
                        .allowsHitTesting(false)
                }
            }
            if ws.layout.optionsBarVisible && ws.chrome != .allHidden {
                Divider()
                GridToolbar(model: model, shown: shown.count)
            }
        }
        .background(Color(white: 0.2))
    }
}

/// One Grid cell as the collection view hosts it: reads the photo's thumbnail, marks and state
/// from the model (so it updates on its own), and takes the clicks. Click selects, ⌘-click adds,
/// ⇧-click selects a run; a double-click opens the photo in Loupe; drag it to reorder.
private struct GridCellHost: View {
    let model: LibraryModel
    let item: PhotoItem
    let index: Int
    let size: CGFloat

    var body: some View {
        GridCell(item: item, index: index, image: model.thumbnail(item.id), metadata: model.metadata(item.id),
                 isCurrent: item.id == model.currentID, isSelected: model.selection.contains(item.id),
                 isEdited: model.isEdited(item.id), stack: model.stackPositions[item.id], size: size,
                 actions: GridCellActions(model: model, item: item))
            .onTapGesture(count: 2) {
                model.select(item.id)
                model.goToLoupe()
            }
            .simultaneousGesture(TapGesture().onEnded {
                let f = LibraryCollection.clickModifiers
                model.select(item.id, extend: f.contains(.command), range: f.contains(.shift))
            })
            // drag to put photos in your own order (Lightroom's User Order): the grid takes the
            // drop where its insertion bar is; the right-click menu is the collection view's
            .draggable(item.id)
            // a reused cell is updated in place for its new photo (no new view: that's much slower
            // to make); GridCell lets go of the hover it had
    }
}

/// What a grid cell's badges do when clicked (Lightroom's grid cells are controls too): the flag
/// toggles Flagged, a star sets that rating (the same star again clears it), the arrows turn the
/// photo, the edited badge opens it in Develop, the keyword badge opens its keywords.
@MainActor
struct GridCellActions {
    let model: LibraryModel
    let item: PhotoItem

    func flag() { model.applyLibrary(.togglePick, to: item) }
    func rate(_ n: Int) { model.applyLibrary(.rating(model.metadata(item.id).rating == n ? 0 : n), to: item) }
    func rotate(clockwise: Bool) {
        model.focusForMenu(item.id)
        model.whenSourceReady { model.rotate(clockwise: clockwise) }
    }
    func develop() { model.select(item.id); if item.isVideo { model.goToLoupe() } else { model.goToDevelop() } }
    func keywords() { model.focusForMenu(item.id); model.keywordSheet = .edit }
}

/// One grid cell: Lightroom's numbered tile with the photo centred, the flag at the top left, the
/// stack count at the top right, stars and the colour label under the photo.
private struct GridCell: View {
    let item: PhotoItem
    let index: Int
    let image: NSImage?
    let metadata: LibraryMetadata
    let isCurrent: Bool
    let isSelected: Bool
    let isEdited: Bool
    let stack: (index: Int, count: Int)?
    let size: CGFloat
    let actions: GridCellActions
    @State private var hovering = false

    var body: some View {
        let photo = size - 26
        VStack(spacing: 3) {
            ZStack {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .overlay { if item.isVideo { VideoThumbScrub(model: actions.model, item: item) } }         // Video/
                        .overlay(alignment: .bottomTrailing) { if item.isVideo { VideoBadge(model: actions.model, item: item).padding(3) } }
                        .frame(maxWidth: photo - 8, maxHeight: photo - 22)
                        .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                        .opacity(metadata.flag == .reject ? 0.35 : 1)
                } else {
                    Rectangle().fill(Color(white: 0.28)).frame(width: photo * 0.7, height: photo * 0.5)
                        .overlay(alignment: .bottomTrailing) { if item.isVideo { VideoBadge(model: actions.model, item: item).padding(3) } }
                }
            }
            .frame(width: photo, height: photo - 14)
            HStack(spacing: 4) {
                if hovering, !item.isVideo { rotateArrow(clockwise: false) }
                // click a star to rate (Lightroom's cells); dots stand for the stars not given
                HStack(spacing: 1) {
                    ForEach(1...5, id: \.self) { n in
                        Group {
                            if n <= metadata.rating {
                                Image(systemName: "star.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                            } else {
                                Circle().fill(Color.white.opacity(hovering ? 0.5 : 0.25)).frame(width: 2.5, height: 2.5)
                            }
                        }
                        .frame(width: 10, height: 12)
                        .contentShape(Rectangle())
                        .onTapGesture { actions.rate(n) }
                        .help("\(n) star\(n == 1 ? "" : "s")")
                    }
                }
                Spacer(minLength: 0)
                if !metadata.keywords.isEmpty {
                    Image(systemName: "tag.fill").font(.system(size: 8)).foregroundStyle(.secondary)
                        .contentShape(Rectangle()).onTapGesture { actions.keywords() }
                        .help("Keywords: \(metadata.keywords.joined(separator: ", ")). Click to edit them.")
                }
                if isEdited {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 8)).foregroundStyle(.secondary)
                        .contentShape(Rectangle()).onTapGesture { actions.develop() }
                        .help(item.isVideo ? "Edited. Click to open it in Loupe." : "Edited. Click to open it in Develop.")
                }
                if metadata.quick { Circle().fill(Color.white.opacity(0.8)).frame(width: 6, height: 6).help("In the Quick Collection") }
                if hovering, !item.isVideo { rotateArrow(clockwise: true) }
            }
            .frame(height: 12)
            .padding(.horizontal, 8)
        }
        .padding(.top, 14)
        .padding(.bottom, 4)
        .frame(width: size, height: size)
        .background(cellFill, in: RoundedRectangle(cornerRadius: 3))
        .overlay(alignment: .topLeading) {
            Text("\(index)").font(.system(size: size > 150 ? 22 : 14, weight: .bold)).foregroundStyle(.white.opacity(0.13))
                .padding(.leading, 5).padding(.top, 1).allowsHitTesting(false)
        }
        .overlay(alignment: .topLeading) {
            // the flag: shown when set, an outline on hover; a click toggles Flagged
            if metadata.flag != .none || hovering {
                Image(systemName: metadata.flag == .pick ? "flag.fill" : metadata.flag == .reject ? "flag.slash.fill" : "flag")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(metadata.flag == .pick ? Color.white : metadata.flag == .reject ? Color(red: 1, green: 0.45, blue: 0.4)
                                                                                                    : Color.white.opacity(0.5))
                    .padding(5)
                    .contentShape(Rectangle())
                    .onTapGesture { actions.flag() }
                    .padding(.leading, size > 150 ? 22 : 14)
                    .help(metadata.flag == .none ? "Click to flag" : "\(metadata.flag.label). Click to toggle the flag.")
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 3) {
                if let badge = item.badge {
                    Text(badge).font(.system(size: 8, weight: .bold)).padding(.horizontal, 3).padding(.vertical, 1)
                        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 2)).foregroundStyle(.white)
                        .help(item.editingNote)
                }
                if let copy = item.copyLabel {
                    Text(copy).font(.system(size: 8, weight: .bold)).padding(.horizontal, 3).padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.85), in: RoundedRectangle(cornerRadius: 2)).foregroundStyle(.white)
                }
                if let stack {
                    Text("\(stack.index) of \(stack.count)").font(.system(size: 8, weight: .bold)).padding(.horizontal, 3).padding(.vertical, 1)
                        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 2)).foregroundStyle(.white)
                        .help("Stack: S collapses or expands it")
                }
            }
            .padding(5)
        }
        .overlay(alignment: .bottom) {
            if metadata.label != .none { Rectangle().fill(metadata.label.color).frame(height: 3).padding(.horizontal, 3).padding(.bottom, 2) }
        }
        .overlay(RoundedRectangle(cornerRadius: 3)
            .stroke(isCurrent ? Color.white.opacity(0.9) : (isSelected ? Color.white.opacity(0.45) : .black.opacity(0.4)), lineWidth: isCurrent ? 2 : 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onChange(of: item.id) { hovering = false }       // reused for another photo
        .help(item.editingNote)
    }

    /// Lightroom's rotate arrows at the cell's bottom corners, on hover.
    private func rotateArrow(clockwise: Bool) -> some View {
        Image(systemName: clockwise ? "arrow.clockwise" : "arrow.counterclockwise")
            .font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.75))
            .frame(width: 12, height: 12)
            .contentShape(Rectangle())
            .onTapGesture { actions.rotate(clockwise: clockwise) }
            .help(clockwise ? "Rotate right (⌘])" : "Rotate left (⌘[)")
    }

    /// Lightroom lightens a selected cell, and the current one most; a label tints it a little.
    private var cellFill: Color {
        let base = isCurrent ? 0.42 : isSelected ? 0.34 : 0.26
        if metadata.label == .none { return Color(white: base) }
        return Color(white: base).mix(with: metadata.label.color, by: 0.18)
    }
}

/// The Grid's toolbar: views, the thumbnail size and what's showing.
private struct GridToolbar: View {
    @Bindable var model: LibraryModel
    let shown: Int

    var body: some View {
        HStack(spacing: 12) {
            ControlGroup {
                button("square.grid.3x3", "Grid (G)", on: model.viewLayout == .grid) { model.goToGrid() }
                button("rectangle", "Loupe (E)", on: false) { model.goToLoupe() }
                button("rectangle.split.2x1.fill", "Compare (C)", on: false) { model.goToCompare() }
                button("square.grid.2x2", "Survey (N)", on: false) { model.goToSurvey() }
                button("person.2.crop.square.stack", "People (O)", on: false) { model.goToPeople() }
            }
            .fixedSize()
            PainterBar(model: model)          // Library/LibraryPainter.swift
            if model.catalog.showingQuickCollection, !model.painter.isOn {
                Label("Quick Collection", systemImage: "circle.fill").font(.caption).foregroundStyle(.secondary)
                    .help("⌘B goes back to every photo")
            }
            if !model.painter.isOn { SortMenu(model: model) }
            Spacer()
            Text(status).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 6) {
                Text("Thumbnails").font(.caption).foregroundStyle(.secondary)
                Slider(value: $model.gridCellSize, in: 80...400).controlSize(.mini).frame(width: 110)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Color(white: 0.13))
    }

    private var status: String {
        let sel = model.selection.count
        let name = model.current?.displayName ?? ""
        return "\(shown) photo\(shown == 1 ? "" : "s")" + (sel > 1 ? " / \(sel) selected" : "") + (name.isEmpty ? "" : " / \(name)")
    }

    private func button(_ symbol: String, _ help: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .help(help)
            .background(on ? Color.accentColor.opacity(0.4) : .clear, in: RoundedRectangle(cornerRadius: 4))
    }
}

/// The Grid toolbar's "Sort:" (Lightroom's View ▸ Sort), with the A–Z / Z–A direction.
struct SortMenu: View {
    @Bindable var model: LibraryModel

    var body: some View {
        HStack(spacing: 4) {
            Text("Sort:").font(.caption).foregroundStyle(.secondary)
            Menu(model.librarySort.criterion.label) { SortMenuItems(model: model) }
                .menuStyle(.borderlessButton).controlSize(.small).fixedSize()
            Button { model.setSort(ascending: !model.librarySort.ascending) } label: {
                Text(model.librarySort.ascending ? "A–Z" : "Z–A").font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Sort direction: ascending or descending")
        }
        .help("Sort the photos; drag them in the Grid or filmstrip for your own order (User Order)")
    }
}

/// View ▸ Sort's items.
struct SortMenuItems: View {
    @Bindable var model: LibraryModel

    var body: some View {
        ForEach(LibrarySortCriterion.allCases, id: \.self) { c in
            Button((model.librarySort.criterion == c ? "✓ " : "") + c.label) { model.setSort(c) }
        }
        Divider()
        Button((model.librarySort.ascending ? "✓ " : "") + "Ascending") { model.setSort(ascending: true) }
        Button((!model.librarySort.ascending ? "✓ " : "") + "Descending") { model.setSort(ascending: false) }
    }
}
