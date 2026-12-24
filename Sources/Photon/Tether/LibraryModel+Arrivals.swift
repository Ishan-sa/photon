import Foundation
import PhotonCore

/// Photos that come in by themselves: from a tethered camera, or a watched folder.
extension LibraryModel {
    /// Whether the photos in the window are the ones in `folder` (or in its shots' folders).
    func shows(_ folder: URL) -> Bool {
        guard self.folder != nil, !items.isEmpty, collections.active == nil else { return false }
        let p = folder.resolvingSymlinksInPath().path + "/"
        return items.allSatisfy { $0.master.resolvingSymlinksInPath().path.hasPrefix(p) }
    }

    /// Shows a photo that has arrived. The session's photos take the window with the `first` one; after
    /// that, when something else was opened, it stays as it is and a line says what came. False then.
    @discardableResult
    func arrive(_ a: ArrivedPhoto, session: String, in folder: URL, advance: Bool, first: Bool) -> Bool {
        guard Self.openableExtensions.contains(a.url.pathExtension.lowercased()) else { return false }
        let isRaw = PhotoScanner.rawExtensions.contains(a.url.pathExtension.lowercased())
        let pairs = a.partner != nil && !LibraryPreferences.separateJPEGs
        let item = pairs ? PhotoItem(master: isRaw ? a.url : a.partner!, companion: isRaw ? a.partner : a.url) : PhotoItem(master: a.url)
        let here = shows(folder)
        // nothing but the photos open at the start gives way, and never in the middle of a drag
        guard here || (first && !isChanging) || self.folder == nil || items.isEmpty else {
            if a.isNewFrame { catalog.showToast("\(a.url.lastPathComponent) arrived in “\(folder.lastPathComponent)”", seconds: 2.5) }
            return false
        }
        if !here { openArrivals(session: session, in: folder) }
        let jpeg = pairs && isRaw ? items.first { !$0.isVirtualCopy && Self.path($0.master) == Self.path(a.partner!) }?.id : nil
        let wasOn = jpeg != nil && currentID == jpeg
        add([item], besides: [:], select: false)
        if openedPhotos != nil, collections.active == nil { sessionName = session.isEmpty ? folder.lastPathComponent : session }
        if let jpeg {
            // its RAW came after it: the pair is one photo now, the RAW's
            items.removeAll { $0.id == jpeg }
            takenOut.insert(jpeg)
            selection.remove(jpeg)
        }
        let id = visibleItems.first { Self.path($0.id) == Self.path(item.id) }?.id
        if let id, wasOn || (advance && a.isNewFrame && !isChanging) || currentID == nil {
            select(id)
            if advance, a.isNewFrame, module == .library, viewLayout != .single { goToLoupe() }
        }
        return true
    }

    private static func path(_ u: URL) -> String { u.resolvingSymlinksInPath().path }

    /// Opens the session's photos: its folder, or its shots' folders together.
    func openArrivals(session: String, in folder: URL) {
        let shots = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true && $0.lastPathComponent != ArrivalDesk.asideName }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        if shots.isEmpty { open(folder) } else { open(urls: [folder] + shots, name: session.isEmpty ? folder.lastPathComponent : session) }
    }
}
