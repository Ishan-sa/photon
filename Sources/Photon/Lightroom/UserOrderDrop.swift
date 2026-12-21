import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

/// Drag-to-reorder in the Grid and the filmstrip (Lightroom's User Order): while a photo is dragged
/// over the cells an insertion bar stands in the gap nearest the pointer (a cell's left half: before
/// it, its right half: after it; past a row's last cell: after it; below the grid: the end), and the
/// drop puts the photo (with the rest of the selection) there.

/// Where the cells sit, in the reorder area's coordinate space. Not observed: the cells write it as
/// they're laid out and the drop reads it, without redrawing anything.
@MainActor final class CellFrameBox {
    var frames: [URL: CGRect] = [:]

    /// The laid-out cells by their index in `shown`.
    func indexed(_ shown: [URL]) -> [Int: CGRect] {
        guard !frames.isEmpty else { return [:] }
        var out: [Int: CGRect] = [:]
        for (i, id) in shown.enumerated() { if let f = frames[id] { out[i] = f } }
        return out
    }
}

extension View {
    /// Records the cell's frame in the reorder area `space` (and forgets it when the cell goes).
    func userOrderCell(_ id: URL, in box: CellFrameBox, space: String) -> some View {
        onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(space)) }) { box.frames[id] = $0 }
            .onDisappear { box.frames[id] = nil }
    }

    /// The reorder area: takes drops of photos, drawing the insertion bar while one is over it.
    /// Put it on the view whose coordinate space is `space`.
    func userOrderDropArea(model: LibraryModel, box: CellFrameBox, spot: Binding<LibraryDropSpot?>,
                           spacing: CGFloat, wraps: Bool, place: String) -> some View {
        let shown = model.visibleItems.map(\.id)
        return overlay(alignment: .topLeading) {
            if let s = spot.wrappedValue, let r = s.bar(cells: box.indexed(shown), spacing: spacing, width: 3) {
                InsertionBar().frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .url], delegate: UserOrderDropDelegate(model: model, box: box, spot: spot, wraps: wraps, place: place))
    }
}

/// Lightroom's insertion bar: a dark line with light edges, to read on the grid and the filmstrip.
private struct InsertionBar: View {
    var body: some View {
        Rectangle().fill(Color.black)
            .overlay(Rectangle().stroke(Color.white.opacity(0.7), lineWidth: 0.5))
    }
}

struct UserOrderDropDelegate: DropDelegate {
    let model: LibraryModel
    let box: CellFrameBox
    @Binding var spot: LibraryDropSpot?
    let wraps: Bool
    let place: String

    @MainActor private func spot(at p: CGPoint) -> LibraryDropSpot? {
        let shown = model.visibleItems.map(\.id)
        return LibraryDropSpot.at(p, cells: box.indexed(shown), count: shown.count, wraps: wraps)
    }

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL, .url]) }

    func dropEntered(info: DropInfo) { MainActor.assumeIsolated { update(info) } }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        MainActor.assumeIsolated { update(info) }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        MainActor.assumeIsolated {
            spot = nil
            if GridCellFrames.on { GridCellFrames.spot[place] = nil }
        }
    }

    @MainActor private func update(_ info: DropInfo) {
        let s = spot(at: info.location)
        if s != spot { spot = s }
        if GridCellFrames.on { GridCellFrames.spot[place] = s }
    }

    func performDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated {
            let s = spot ?? spot(at: info.location)
            spot = nil
            let providers = info.itemProviders(for: [.fileURL, .url])
            guard let s, !providers.isEmpty else { return false }
            let model = model
            // the loads start now, while the drag's pasteboard is still there
            let group = DispatchGroup()
            let found = URLBox(count: providers.count)
            for (i, p) in providers.enumerated() {
                group.enter()
                _ = p.loadObject(ofClass: NSURL.self) { obj, _ in
                    found.set(i, (obj as? NSURL).map { $0 as URL })
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                MainActor.assumeIsolated {
                    let urls = found.all
                    guard let first = urls.first else { return }
                    // a library photo: reorder; files from elsewhere (the Finder) open, as a drop on the window does
                    if model.visibleItems.contains(where: { LibrarySort.same($0.id, first) }) {
                        model.dropInUserOrder(first, gap: s.gap)
                    } else {
                        model.open(urls: urls)
                    }
                }
            }
            return true
        }
    }
}

/// The URLs a drop's item providers load (on their own queues), in the providers' order.
private final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL?]
    init(count: Int) { urls = Array(repeating: nil, count: count) }
    func set(_ i: Int, _ u: URL?) { lock.lock(); urls[i] = u; lock.unlock() }
    var all: [URL] { lock.lock(); defer { lock.unlock() }; return urls.compactMap { $0 } }
}
