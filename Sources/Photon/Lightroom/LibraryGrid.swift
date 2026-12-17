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
        let stacks = model.catalog.stackPositions(model.items)
        let cell = CGFloat(model.gridCellSize)
        VStack(spacing: 0) {
            if model.gridFilterBar {
                LibraryFilterBar(model: model)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    if shown.isEmpty {
                        Text(model.catalog.showingQuickCollection ? "The Quick Collection is empty. Press B to add photos, ⌘B to go back."
                                                                  : "No photos match the filter.")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.top, 80)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: cell, maximum: cell), spacing: 6)], spacing: 6) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { i, item in
                            GridCell(item: item, index: i + 1, image: model.thumbnails[item.id], metadata: model.metadata(item.id),
                                     isCurrent: item.id == model.currentID, isSelected: model.selection.contains(item.id),
                                     isEdited: model.isEdited(item.id), stack: stacks[item.id], size: cell)
                                .id(item.id)
                                .onTapGesture(count: 2) {
                                    model.select(item.id)
                                    model.goToLoupe()
                                }
                                .simultaneousGesture(TapGesture().onEnded {
                                    let f = NSEvent.modifierFlags
                                    model.select(item.id, extend: f.contains(.command), range: f.contains(.shift))
                                })
                                .contextMenu {
                                    LibraryPhotoMenus(model: model) { if !model.selection.contains(item.id) { model.select(item.id) } }
                                    Divider()
                                    Button("Open in Loupe  (E)") { model.select(item.id); model.goToLoupe() }
                                    Button("Open in Develop  (D)") { model.select(item.id); model.goToDevelop() }
                                    Divider()
                                    Button("Add to Quick Collection  (B)") {
                                        if !model.selection.contains(item.id) { model.select(item.id) }
                                        model.applyLibrary(.toggleQuickCollection)
                                    }
                                    Button("Group into Stack  (⌘G)") { model.groupIntoStack() }
                                        .disabled(model.selection.count < 2)
                                    if stacks[item.id] != nil {
                                        Button("Collapse/Expand Stack  (S)") { model.select(item.id); model.toggleStackCollapsed() }
                                        Button("Unstack  (⇧⌘G)") { model.select(item.id); model.unstack() }
                                    }
                                    Divider()
                                    Button("Show in Finder  (⌘R)") { model.select(item.id); model.showInFinder() }
                                    Button("Remove Photo…  (Delete)") {
                                        if !model.selection.contains(item.id) { model.select(item.id) }
                                        model.confirmRemovePhotos()
                                    }
                                }
                        }
                    }
                    .padding(10)
                }
                .onChange(of: model.currentID) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                }
                .onAppear { if let id = model.currentID { proxy.scrollTo(id) } }
            }
            if ws.layout.optionsBarVisible && ws.chrome != .allHidden {
                Divider()
                GridToolbar(model: model, shown: shown.count)
            }
        }
        .background(Color(white: 0.2))
    }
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

    var body: some View {
        let photo = size - 26
        VStack(spacing: 3) {
            ZStack {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxWidth: photo - 8, maxHeight: photo - 22)
                        .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                        .opacity(metadata.flag == .reject ? 0.35 : 1)
                } else {
                    Rectangle().fill(Color(white: 0.28)).frame(width: photo * 0.7, height: photo * 0.5)
                }
            }
            .frame(width: photo, height: photo - 14)
            HStack(spacing: 4) {
                if metadata.rating > 0 { StarsView(rating: metadata.rating, size: 8) } else {
                    HStack(spacing: 1) { ForEach(0..<5, id: \.self) { _ in Circle().fill(Color.white.opacity(0.25)).frame(width: 2.5, height: 2.5) } }
                }
                Spacer(minLength: 0)
                if isEdited { Image(systemName: "slider.horizontal.3").font(.system(size: 8)).foregroundStyle(.secondary).help("Edited") }
                if metadata.quick { Circle().fill(Color.white.opacity(0.8)).frame(width: 6, height: 6).help("In the Quick Collection") }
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
            if metadata.flag != .none {
                Image(systemName: metadata.flag == .pick ? "flag.fill" : "flag.slash.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(metadata.flag == .pick ? Color.white : Color(red: 1, green: 0.45, blue: 0.4))
                    .padding(5).padding(.leading, size > 150 ? 22 : 14)
                    .help(metadata.flag.label)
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
        .help(item.editingNote)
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
            }
            .fixedSize()
            if model.catalog.showingQuickCollection {
                Label("Quick Collection", systemImage: "circle.fill").font(.caption).foregroundStyle(.secondary)
                    .help("⌘B goes back to every photo")
            }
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
