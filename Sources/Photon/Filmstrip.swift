import AppKit
import PhotonCore
import SwiftUI

struct Filmstrip: View {
    @Bindable var model: LibraryModel
    var height: CGFloat = 116

    /// Thumbnails follow the strip's height; below ~96 pt the names make way for the pictures.
    private var showsNames: Bool { height >= 96 }
    private var thumbHeight: CGFloat { max(30, height - (showsNames ? 38 : 22)) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 6) {
                    ForEach(model.items) { item in
                        Thumb(item: item, image: model.thumbnails[item.id], isCurrent: item.id == model.currentID,
                              isSelected: model.selection.contains(item.id), isEdited: model.isEdited(item.id),
                              size: CGSize(width: (thumbHeight * 1.513).rounded(), height: thumbHeight), showsName: showsNames)
                            .id(item.id)
                            .draggable(item.id)          // drop on the Reference View pane
                            .onTapGesture {
                                let f = NSEvent.modifierFlags
                                model.select(item.id, extend: f.contains(.command), range: f.contains(.shift))
                            }
                            .contextMenu {
                                Button("Create Virtual Copy") {
                                    if model.currentID != item.id { model.select(item.id) }
                                    model.createVirtualCopy()
                                }
                                if item.isVirtualCopy {
                                    Divider()
                                    Button("Remove Virtual Copy…", role: .destructive) { model.confirmRemoveVirtualCopy(item.id) }
                                }
                            }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .onChange(of: model.currentID) { _, id in
                if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
        .frame(height: height)
        .frame(minWidth: 0, maxWidth: .infinity)
        .background(Color(white: 0.12))
    }
}

private struct Thumb: View {
    let item: PhotoItem
    let image: NSImage?
    let isCurrent: Bool
    let isSelected: Bool
    let isEdited: Bool
    let size: CGSize
    let showsName: Bool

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
                if let badge = item.badge {
                    Text(badge).font(.system(size: 8, weight: .bold)).padding(.horizontal, 4).padding(.vertical, 1)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(.white)
                        .padding(3)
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
