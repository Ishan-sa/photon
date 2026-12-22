import AppKit
import PhotonCore
import SwiftUI

// Owner: patterns + linked agent. File ▸ Place Linked…, Layer ▸ Smart Objects (Convert to Smart
// Object, Embed Linked, Convert to Linked…, Relink to File…, Reveal in Finder, Edit Contents,
// Update Modified Content), the Layers panel's link / warning badges and context-menu items, and the
// watch that updates linked layers when their files change. The model is LinkedAssets.swift.

// MARK: - Watching linked files

/// Polls the open documents' smart objects (a stat per linked or nested layer) every couple of
/// seconds and when Photon comes to the front: changed files update their layers (one History
/// step, "Update Modified Content"), missing ones get a warning badge.
@MainActor @Observable final class LinkedWatch {
    static let shared = LinkedWatch()

    /// Per document: its smart objects' states (badges read this).
    private(set) var states: [UUID: [UUID: LinkedAssets.State]] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observer: NSObjectProtocol?

    /// Starts the watch (once).
    static let install: Void = {
        let w = LinkedWatch.shared
        w.timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in Task { @MainActor in LinkedWatch.shared.check() } }
        w.observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in LinkedWatch.shared.check() }
        }
    }()

    func state(_ layer: UUID, in doc: DocumentModel) -> LinkedAssets.State? { states[doc.id]?[layer] }

    /// Checks every open document now.
    func check() {
        let session = DocumentSession.shared
        var next: [UUID: [UUID: LinkedAssets.State]] = [:]
        for d in session.documents {
            var s = LinkedAssets.states(d.document, package: d.package)
            if s.values.contains(.modified), !d.transformState.isActive, !d.isInGesture {
                let pkg = d.package
                // after an Undo the older state shows the newer file too (it is the file on disk), and what
                // can be redone must stay: brought up to date without a step of its own
                if d.canRedo { d.refresh { doc in LinkedAssets.update(&doc, package: pkg) } } else {
                    d.change(label: "Update Modified Content") { doc in LinkedAssets.update(&doc, package: pkg) }
                }
                s = LinkedAssets.states(d.document, package: d.package)
            }
            if !s.isEmpty { next[d.id] = s }
        }
        if next != states { states = next }
    }
}

// MARK: - Session: placing

extension DocumentSession {
    /// File ▸ Place Linked…: each chosen file becomes an image layer that shows it from where it is.
    func placeLinked(into doc: DocumentModel) {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true           // `.photon` documents are folders until the bundle registers them
        p.treatsFilePackagesAsDirectories = false
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.image, .rawImage, DocumentPackage.contentType]
        p.prompt = "Place"
        p.message = "Choose photos or Photon documents to place as linked layers (they stay where they are)"
        p.directoryURL = defaultDirectory(for: doc)
        guard p.runModal() == .OK else { return }
        placeLinked(p.urls, into: doc)
    }

    func placeLinked(_ urls: [URL], into doc: DocumentModel, transform: Bool = true) {
        var layers: [DocLayer] = []
        var failed: [String] = []
        for u in urls {
            if u.standardizedFileURL == doc.package.directory.standardizedFileURL { failed.append(u.lastPathComponent); continue }
            do { layers.append(try LinkedAssets.linkedLayer(for: u, canvas: doc.document.canvas)) } catch { failed.append(u.lastPathComponent) }
        }
        if !failed.isEmpty { alert = "Couldn't place \(failed.joined(separator: ", "))." }
        guard let last = layers.last else { return }
        let above = doc.activeLayerID
        doc.change(label: "Place Linked") { d in
            var anchor = above.flatMap { d.layer($0) != nil ? $0 : nil }
            for l in layers { d.insert(l, above: anchor); anchor = l.id }
        }
        activate(doc)
        doc.activeLayerID = last.id
        if transform { doc.beginFreeTransform() }
        LinkedWatch.shared.check()
    }
}

// MARK: - Document: Smart Objects menu

extension DocumentModel {
    /// The active layer as a smart object (an image layer).
    var smartObject: (layer: DocLayer, image: ImageContent)? {
        guard let l = activeLayer, case .image(let i) = l.content else { return nil }
        return (l, i)
    }

    var activeIsLinked: Bool { smartObject?.image.linkedPath != nil }

    /// Convert to Smart Object works on any selection but a lone Background.
    var canConvertToSmartObject: Bool { !selectedLayerIDs.isEmpty }

    private func smartFail(_ what: String, _ e: Error) { DocumentSession.shared.alert = "Couldn't \(what): \(e.localizedDescription)" }

    /// Layer ▸ Smart Objects ▸ Convert to Smart Object.
    func convertToSmartObject() {
        let ids = selectedLayerIDs
        guard !ids.isEmpty else { NSSound.beep(); return }
        let pkg = package
        var made: UUID?
        var failure: Error?
        change(label: "Convert to Smart Object") { d in
            do { made = try LinkedAssets.convertToSmartObject(ids, in: &d, package: pkg) } catch { failure = error }
        }
        if let failure { smartFail("make the smart object", failure); return }
        if let made { selectedLayerIDs = [made]; targetsMask = false }
        LinkedWatch.shared.check()
    }

    /// One layer is selected and it's already a smart object (a photo is one from the start).
    var activeIsSmartObject: Bool { selectedLayerIDs.count == 1 && smartObject != nil }

    /// Filter ▸ Convert for Smart Filters: any layers Convert to Smart Object takes, but for one
    /// that is a smart object, or an adjustment or fill layer on its own.
    var canConvertForSmartFilters: Bool {
        guard canConvertToSmartObject, !activeIsSmartObject, SmartFilterDialog.current == nil else { return false }
        if selectedLayerIDs.count == 1, let l = activeLayer {
            if case .group = l.content { return true }
            return l.canHaveSmartFilters
        }
        return true
    }

    /// Asks as Photoshop does (with Don't show again), then converts. False if cancelled.
    @discardableResult
    func convertForSmartFilters() -> Bool {
        guard canConvertForSmartFilters else { NSSound.beep(); return false }
        let key = "ps.smartFilters.convertWithoutAsking"
        if !UserDefaults.standard.bool(forKey: key), !CommandLine.arguments.contains("--harness") {
            let a = NSAlert()
            a.messageText = "To enable re-editable smart filters, the selected layer will be converted into a smart object."
            a.addButton(withTitle: "OK")
            a.addButton(withTitle: "Cancel")
            a.showsSuppressionButton = true
            a.suppressionButton?.title = "Don't show again"
            guard a.runModal() == .alertFirstButtonReturn else { return false }
            if a.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: key) }
        }
        convertToSmartObject()
        return activeIsSmartObject
    }

    /// Embed Linked.
    func embedLinked(_ id: UUID? = nil) {
        guard let id = id ?? activeLayerID else { return }
        let pkg = package
        var failure: Error?
        change(label: "Embed Linked") { d in
            do { try LinkedAssets.embed(id, in: &d, package: pkg) } catch { failure = error }
        }
        if let failure { smartFail("embed the file", failure) }
        LinkedWatch.shared.check()
    }

    /// Relink to File…
    func relinkToFile(_ id: UUID? = nil) {
        guard let id = id ?? activeLayerID, let l = document.layer(id), case .image(let i) = l.content else { NSSound.beep(); return }
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true
        p.treatsFilePackagesAsDirectories = false
        p.allowedContentTypes = [.image, .rawImage, DocumentPackage.contentType]
        p.prompt = "Relink"
        p.message = "Choose the file “\(l.name)” should show"
        if let path = i.linkedPath { p.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent() }
        guard p.runModal() == .OK, let url = p.url else { return }
        relink(id, to: url)
    }

    func relink(_ id: UUID, to url: URL) {
        let pkg = package
        var failure: Error?
        change(label: "Relink to File") { d in
            do { try LinkedAssets.relink(id, to: url, in: &d, package: pkg) } catch { failure = error }
        }
        if let failure { smartFail("relink", failure) }
        LinkedWatch.shared.check()
    }

    /// Convert to Linked…: saves the embedded file next to the document (asking where) and links to it.
    func convertToLinked(_ id: UUID? = nil) {
        guard let id = id ?? activeLayerID, let l = document.layer(id), case .image(let i) = l.content, i.linkedPath == nil else { NSSound.beep(); return }
        let ext = (i.assetID as NSString).pathExtension
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(l.name).\(ext)"
        p.directoryURL = DocumentSession.shared.defaultDirectory(for: self)
        p.message = "Where should the linked file go?"
        p.prompt = "Convert"
        guard p.runModal() == .OK, let url = p.url else { return }
        let pkg = package
        var failure: Error?
        change(label: "Convert to Linked") { d in
            do { try LinkedAssets.convertToLinked(id, to: url, in: &d, package: pkg) } catch { failure = error }
        }
        if let failure { smartFail("convert to linked", failure) }
        LinkedWatch.shared.check()
    }

    /// Reveal in Finder: the linked file (or the embedded one inside the package).
    func revealSmartObject(_ id: UUID? = nil) {
        guard let id = id ?? activeLayerID, let l = document.layer(id), case .image(let i) = l.content else { return }
        let u = LinkedAssets.url(i, package: package)
        guard FileManager.default.fileExists(atPath: u.path) else { NSSound.beep(); return }
        NSWorkspace.shared.activateFileViewerSelecting([u])
    }

    /// Edit Contents: a document opens in a tab (saving it updates this one); a linked photo opens
    /// in Lightroom mode (its edits come back through the sidecar); an embedded photo opens in Camera Raw.
    func editContents(_ id: UUID? = nil) {
        guard let id = id ?? activeLayerID, let l = document.layer(id), case .image(let i) = l.content else { NSSound.beep(); return }
        let u = LinkedAssets.url(i, package: package)
        guard FileManager.default.fileExists(atPath: u.path) else {
            NSSound.beep()
            DocumentSession.shared.alert = "The file of “\(l.name)” is missing. Use Relink to File… to find it."
            return
        }
        if LinkedAssets.isDocument(u) {
            DocumentSession.shared.open(u)
        } else if i.linkedPath != nil {
            Self.openInLightroom(u)
        } else {
            CameraRawWindow.open(layer: id, in: self)
        }
    }

    /// Switches to Lightroom mode on `photo` (its folder opens if it isn't the library's).
    static func openInLightroom(_ photo: URL) {
        let session = DocumentSession.shared
        guard let lib = session.library else {
            NSWorkspace.shared.activateFileViewerSelecting([photo]); return
        }
        let target = photo.standardizedFileURL
        if !lib.items.contains(where: { $0.master.standardizedFileURL == target }) {
            lib.open(target.deletingLastPathComponent())
        }
        WorkspaceController.shared.switchMode(.lightroom)
        if let item = lib.items.first(where: { $0.master.standardizedFileURL == target }) { lib.select(item.id) }
    }

    /// Update Modified Content / Update All Modified Content.
    func updateModifiedContent() {
        let pkg = package
        change(label: "Update Modified Content") { d in LinkedAssets.update(&d, package: pkg) }
        renderer.invalidate()
        LinkedWatch.shared.check()
    }
}

// MARK: - Menus and badges

/// Layer ▸ Smart Objects.
struct SmartObjectMenuItems: View {
    let doc: DocumentModel?

    var body: some View {
        let so = doc?.smartObject
        let linked = so?.image.linkedPath != nil
        Button("Convert to Smart Object") { doc?.convertToSmartObject() }.disabled(doc?.canConvertToSmartObject != true)
        Divider()
        Button("Embed Linked") { doc?.embedLinked() }.disabled(!linked)
        Button("Convert to Linked…") { doc?.convertToLinked() }.disabled(so == nil || linked)
        Divider()
        Button("Update Modified Content") { doc?.updateModifiedContent() }.disabled(so == nil)
        Button("Edit Contents") { doc?.editContents() }.disabled(so == nil)
        Button("Relink to File…") { doc?.relinkToFile() }.disabled(so == nil)
        Button("Reveal in Finder") { doc?.revealSmartObject() }.disabled(so == nil)
    }
}

/// The Layers panel's context-menu items for a smart object row.
struct SmartObjectContextItems: View {
    let doc: DocumentModel
    let layerID: UUID

    var body: some View {
        if case .image(let i)? = doc.document.layer(layerID)?.content {
            let state = LinkedWatch.shared.state(layerID, in: doc)
            Divider()
            Button("Edit Contents") { doc.editContents(layerID) }
            if i.linkedPath != nil {
                Button("Embed Linked") { doc.embedLinked(layerID) }.disabled(state == .missing)
                Button("Relink to File…") { doc.relinkToFile(layerID) }
                Button("Reveal in Finder") { doc.revealSmartObject(layerID) }.disabled(state == .missing)
            } else {
                Button("Convert to Linked…") { doc.convertToLinked(layerID) }
            }
            if state == .modified { Button("Update Modified Content") { doc.updateModifiedContent() } }
        } else {
            Divider()
            Button("Convert to Smart Object") {
                if !doc.selectedLayerIDs.contains(layerID) { doc.select([layerID]) }
                doc.convertToSmartObject()
            }
        }
    }
}

/// A row's badge: a chain for linked layers, a warning when the file is missing, a dot when it changed.
struct LinkedBadge: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer
    @Bindable private var watch = LinkedWatch.shared

    var body: some View {
        if case .image(let i) = layer.content, i.linkedPath != nil || LinkedAssets.holdsDocument(i) {
            let state = watch.state(layer.id, in: doc) ?? (i.linkedPath != nil ? .linked : .embedded)
            switch state {
            case .missing:
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.yellow)
                    .help("The linked file is missing: \(i.linkedPath ?? ""). Right-click to relink or embed.")
            case .modified:
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10)).foregroundStyle(PSLook.accent)
                    .help("The file changed on disk; updating…")
            case .linked:
                Image(systemName: "link").font(.system(size: 10)).foregroundStyle(Color(white: 0.75))
                    .help("Linked: \(i.linkedPath ?? "")")
            case .embedded:
                Image(systemName: "doc.on.doc").font(.system(size: 9)).foregroundStyle(Color(white: 0.6))
                    .help("Smart object holding a document (Edit Contents opens it)")
            }
        }
    }
}
