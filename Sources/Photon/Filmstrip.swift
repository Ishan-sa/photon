import AppKit
import PhotonCore
import SwiftUI

struct Filmstrip: View {
    @Bindable var model: LibraryModel
    var height: CGFloat = 116
    /// The thumbnails' frames and the insertion bar's spot while a photo is dragged (User Order).
    @State private var cellFrames = CellFrameBox()
    @State private var dropSpot: LibraryDropSpot?
    @State private var viewportWidth: CGFloat = 0
    static let space = "lr.filmstrip"

    /// Thumbnails follow the strip's height; below ~96 pt the names make way for the pictures.
    private var showsNames: Bool { height >= 96 }
    private var thumbHeight: CGFloat { max(30, height - (showsNames ? 38 : 22)) }

    private var docs: FolderDocuments { .shared }
    private var thumbSize: CGSize { CGSize(width: (thumbHeight * 1.513).rounded(), height: thumbHeight) }
    /// The library's folders (photos opened one by one can come from several).
    private var folders: Set<URL> { Set(model.folders) }

    /// The filmstrip's entries the Library Filter lets through (documents count as unrated, unflagged).
    private var entries: [FilmstripEntry] {
        docs.arrange(model.visibleItems, onlyMatching: model.openedPhotos != nil).filter { entry in
            if case .document(let d) = entry { return model.catalog.showsDocument(named: d.name) }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // the Grid has its own filter bar (\\) at the top
            if !(model.viewLayout == .grid && model.gridFilterBar) { LibraryFilterBar(model: model) }
            strip
        }
    }

    private var stackPositions: [URL: (index: Int, count: Int)] { model.catalog.stackPositions(model.items) }

    private var strip: some View {
        let stacks = stackPositions          // once per update, not once per thumbnail
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 6) {
                    // documents made in Photoshop mode sit beside their photo (only theirs when single photos were opened)
                    ForEach(entries) { entry in
                        switch entry {
                        case .photo(let item): photo(item, stack: stacks[item.id])
                        case .document(let d): document(d)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                // the whole strip takes the drop (past the last photo: the end)
                .frame(minWidth: viewportWidth, maxHeight: .infinity, alignment: .leading)
                .coordinateSpace(.named(Self.space))
                .userOrderDropArea(model: model, box: cellFrames, spot: $dropSpot, spacing: 6, wraps: false, place: "filmstrip")
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { viewportWidth = $0 }
            .onChange(of: model.currentID) { _, id in
                if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
        .frame(height: height)
        .frame(minWidth: 0, maxWidth: .infinity)
        .background(Color(white: 0.12))
        .onAppear { docs.installKeyMonitor(); docs.track(folders) }
        .onChange(of: folders) { _, f in docs.track(f) }
    }

    private func photo(_ item: PhotoItem, stack: (index: Int, count: Int)?) -> some View {
        Thumb(item: item, image: model.thumbnails[item.id], isCurrent: item.id == model.currentID && docs.selected == nil,
              isSelected: model.selection.contains(item.id), isEdited: model.isEdited(item.id),
              metadata: model.metadata(item.id), size: thumbSize, showsName: showsNames,
              stack: stack)
            .onAppear { model.noteThumbnailShown(item) }      // drawn thumbnails are capped (LibraryModel)
            .harnessGridFrame(item.id, filmstrip: true)
            .userOrderCell(item.id, in: cellFrames, space: Self.space)
            .draggable(item.id)          // drop on the Reference View pane, or between photos to reorder (the strip takes it)
            // Lightroom: a double-click in the Library opens the photo in Loupe
            .onTapGesture(count: 2) { if model.module == .library { model.select(item.id); model.goToLoupe() } }
            .simultaneousGesture(TapGesture().onEnded {
                let f = NSEvent.modifierFlags
                docs.selected = nil
                model.select(item.id, extend: f.contains(.command), range: f.contains(.shift))
            })
            .lrContextMenu { LRContextMenu.photo(model, item, place: .filmstrip) }
    }

    private func document(_ d: FolderDocuments.Entry) -> some View {
        DocumentThumb(entry: d, image: docs.previews[d.url], isSelected: docs.selected == d.url,
                      size: thumbSize, showsName: showsNames)
            .id(d.url)
            .onTapGesture(count: 2) { docs.open(d.url) }
            .onTapGesture { docs.selected = d.url }
            .help("\(d.name): a Compose document. Double-click or press Return to open it.")
            .contextMenu {
                Button("Open in Compose") { docs.open(d.url) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([d.url]) }
            }
    }
}

/// A Photoshop-mode document in the filmstrip: its flattened preview with a "PS" badge.
private struct DocumentThumb: View {
    let entry: FolderDocuments.Entry
    let image: NSImage?
    let isSelected: Bool
    let size: CGSize
    let showsName: Bool

    var body: some View {
        VStack(spacing: 3) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Rectangle().fill(Color(white: 0.2))
                }
            }
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .topTrailing) {
                Text("PS").font(.system(size: 8, weight: .heavy)).padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Color(red: 0.19, green: 0.47, blue: 0.95), in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.white)
                    .padding(3)
            }
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(isSelected ? Color.white : .clear, lineWidth: 2))
            if showsName {
                Text(entry.name).font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: size.width)
            }
        }
        .padding(3)
        .background(isSelected ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }
}

private struct Thumb: View {
    let item: PhotoItem
    let image: NSImage?
    let isCurrent: Bool
    let isSelected: Bool
    let isEdited: Bool
    /// Rating, flag and colour label (Library/LibraryViews.swift draws them).
    let metadata: LibraryMetadata
    let size: CGSize
    let showsName: Bool
    /// "1 of 3" in a stack (S folds it).
    var stack: (index: Int, count: Int)?

    var body: some View {
        VStack(spacing: 3) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Rectangle().fill(Color(white: 0.2))
                    }
                }
                .frame(width: size.width, height: size.height)
                .modifier(LibraryBadges(metadata: metadata, compact: !showsName, starsTrailing: item.isVirtualCopy))
                if let badge = item.badge {
                    Text(badge).font(.system(size: 8, weight: .bold)).padding(.horizontal, 4).padding(.vertical, 1)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.white)
                        .padding(3)
                        .help(item.editingNote)
                }
            }
            .overlay(alignment: .bottomLeading) {
                // Virtual copy: Lightroom's turned-page corner, with the copy's number.
                if let copy = item.copyLabel {
                    HStack(spacing: 2) {
                        Image(systemName: "square.on.square").font(.system(size: 7, weight: .bold))
                        Text(copy).font(.system(size: 8, weight: .bold))
                    }
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.85), in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.white)
                    .padding(3)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !showsName && isEdited { Circle().fill(Color.orange).frame(width: 6, height: 6).padding(4) }
            }
            .overlay(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: 2) {
                    if let stack {
                        Text("\(stack.index)/\(stack.count)").font(.system(size: 8, weight: .bold)).padding(.horizontal, 3).padding(.vertical, 1)
                            .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 2)).foregroundStyle(.white)
                            .help("Stack of \(stack.count): S collapses or expands it")
                    }
                    if metadata.quick { Circle().fill(Color.white.opacity(0.85)).frame(width: 6, height: 6).help("In the Quick Collection") }
                }
                .padding(.top, item.badge == nil ? 3 : 18).padding(.trailing, 3)
            }
            .overlay(RoundedRectangle(cornerRadius: 3)
                .stroke(isCurrent ? Color.white : (isSelected ? Color.accentColor : .clear), lineWidth: isCurrent ? 2 : 1.5))
            if showsName {
                HStack(spacing: 4) {
                    if isEdited { Circle().fill(Color.orange).frame(width: 5, height: 5) }
                    Text(item.displayName).font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(isCurrent ? .white : .secondary)
                }
                .frame(width: size.width)
            }
        }
        .padding(3)
        .background(isSelected ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }
}
