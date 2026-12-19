import PhotonCore
import SwiftUI

/// Select Sky / Background / People / Object: like Select Subject, a fresh selection replaces the
/// mask; with an op it adds to or subtracts from it.
extension LibraryModel {
    private func select(_ shape: MaskShape, _ op: MaskOp?, layer id: UUID) {
        setMask(id) { m in
            if let op { m.items.append(MaskItem(op, shape)) } else { m = Mask(base: 0, items: [MaskItem(.add, shape)]) }
        }
    }

    func selectSky(_ op: MaskOp?, layer id: UUID) { select(.sky, op, layer: id) }
    func selectBackground(_ op: MaskOp?, layer id: UUID) {
        withSubject("Select Background") { [weak self] in self?.select(.background, op, layer: id) }
    }
    func selectPeople(_ p: PeopleSelection, _ op: MaskOp?, layer id: UUID) { select(.people(p), op, layer: id) }

    /// Asks for a box on the canvas, then selects the object inside it.
    func beginSelectObject(_ op: MaskOp?, layer id: UUID) {
        pendingPick = .rect(prompt: "Drag a box around the object") { [weak self] r in
            self?.selectObject(r, op, layer: id)
        }
    }

    /// The object inside `box` (normalised): Select Subject's BiRefNet engine on the box when the
    /// settings have one, else Apple Vision (LibraryModel+Subject's withObject).
    func selectObject(_ box: CGRect, _ op: MaskOp?, layer id: UUID) {
        withObject(box, label: "Object Selection") { [weak self] in
            self?.select(.object(x: box.minX, y: box.minY, w: box.width, h: box.height), op, layer: id)
        }
    }
}
