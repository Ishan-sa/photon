import AppKit
import PhotonCore

// Owner: pixels & colour agent. Select ▸ Transform Selection: Free Transform's box, handles,
// modes and context menu acting on the selection outline only (no pixels move). Return commits
// (one History step, "Transform Selection"), Esc puts the outline back.
//
// It is an ordinary Free Transform session with no layers; the selection it started from is kept
// here, and the outline follows the box (path selections live; frozen rasters when it commits).

@MainActor enum SelectionTransform {
    /// The selection each document's Transform Selection started from.
    private(set) static var starts: [UUID: Mask] = [:]

    static func isActive(_ doc: DocumentModel) -> Bool { starts[doc.id] != nil && doc.transformState.isActive }

    /// Select ▸ Transform Selection.
    static func begin(_ doc: DocumentModel, mode: TransformMode = .free) {
        if doc.transformState.isActive { doc.commitTransform() }
        guard let sel = doc.selection, let b = doc.selectionBounds, b.width > 0, b.height > 0 else { NSSound.beep(); return }
        NudgeBurst.finish(doc)
        let box = TransformBox(rect: b)
        var s = FreeTransformSession(layerIDs: [], startTransforms: [:], startBox: box, box: box, before: doc.document)
        s.mode = mode == .warp ? .free : mode
        starts[doc.id] = sel
        doc.transformState.session = s
        doc.beginGesture(label: "Transform Selection")
    }

    /// The outline after the box moved (path selections follow at once).
    static func follow(_ doc: DocumentModel) {
        guard let start = starts[doc.id], let s = doc.transformState.session, let H = s.homography,
              DocumentSelection.isPathOnly(start) else { return }
        if let m = try? DocumentPixelMove.transformedSelection(start, by: H, canvas: doc.document.size, package: doc.package) {
            doc.selection = m
        }
    }

    /// Return: the outline goes through the box's map; one History step.
    static func commit(_ doc: DocumentModel, session s: FreeTransformSession) {
        guard let start = starts.removeValue(forKey: doc.id) else { return }
        if let H = s.homography, !H.normalized.isApproximatelyIdentity(1e-9) {
            do { doc.selection = try DocumentPixelMove.transformedSelection(start, by: H, canvas: doc.document.size, package: doc.package) } catch {
                DocumentSession.shared.alert = error.localizedDescription
                doc.selection = start
            }
        } else {
            doc.selection = start
        }
        doc.recordSelectionStep(label: "Transform Selection", before: start)
    }

    /// Esc: the outline as it was.
    static func cancel(_ doc: DocumentModel) {
        guard let start = starts.removeValue(forKey: doc.id) else { return }
        doc.selection = start
    }
}

extension DocumentModel {
    /// Select ▸ Transform Selection.
    func beginTransformSelection() { SelectionTransform.begin(self) }
    var canTransformSelection: Bool { selection != nil }
}
