import AppKit
import Observation
import PhotonCore

/// Settings and live state of the smart selection tools (Photoshop keeps these per tool, across
/// documents), plus small caches.
@MainActor @Observable
final class SmartSelectionState {
    static let shared = SmartSelectionState()

    // Options bar
    var wandMode: SelectionOp = .replace
    var quickMode: SelectionOp = .replace
    var objectMode: SelectionOp = .replace
    /// Magic Wand's Tolerance, 0…255.
    var tolerance: Double = 32
    var contiguous = true
    var antiAlias = true
    /// Sample All Layers (else the active layer only).
    var sampleAllLayers = true

    /// Set while a selection is being computed (shown on the canvas).
    var busy: String?

    // Quick Selection's live stroke
    /// The region being brushed, as a tint over the canvas (canvas-sized when drawn).
    var preview: CGImage?
    var previewDocID: UUID?
    /// Pointer over the canvas (canvas px), for the brush outline.
    var hover: CGPoint?

    // Select ▸ Modify amounts, remembered like Photoshop's dialogs
    var modifyAmounts: [String: Double] = ["expand": 5, "contract": 5, "feather": 5, "smooth": 5, "border": 10]

    // Select ▸ Color Range, remembered between openings
    var colorRangeMode: ColorRangeSelect.Mode = .sampled
    var fuzziness: Double = 40
    var colorRangeInvert = false
    var colorSamples: [RGB] = []
    var colorSubtract: [RGB] = []
    /// The dialog that's open (what Cancel puts back).
    var colorRangeDialog = ColorRangeDialogSession()

    /// The Color Range settings as one value.
    var colorRange: ColorRangeSettings {
        get { ColorRangeSettings(mode: colorRangeMode, fuzziness: fuzziness, invert: colorRangeInvert, samples: colorSamples, subtract: colorSubtract) }
        set {
            colorRangeMode = newValue.mode; fuzziness = newValue.fuzziness; colorRangeInvert = newValue.invert
            colorSamples = newValue.samples; colorSubtract = newValue.subtract
        }
    }

    /// Color Range's dialog opened: remember the settings for Cancel and ⌥ Reset.
    func openColorRangeDialog() { colorRangeDialog.open(colorRange) }

    /// OK (`keep`) or Cancel / closed: Cancel puts the settings back as they were when it opened.
    func closeColorRangeDialog(keep: Bool) {
        guard colorRangeDialog.isOpen else { return }
        let s = colorRangeDialog.close(keep: keep, current: colorRange)
        if s != colorRange { colorRange = s }
    }

    /// ⇧ adds, ⌥ subtracts, ⇧⌥ intersects; otherwise the options bar's mode.
    static func op(_ mods: NSEvent.ModifierFlags, mode: SelectionOp) -> SelectionOp {
        SelectionOp.from(shift: mods.contains(.shift), option: mods.contains(.option)) ?? mode
    }

    // MARK: Caches

    @ObservationIgnored private var sources: [(key: String, bitmap: RGBABitmap)] = []

    func cachedSource(_ key: String) -> RGBABitmap? { sources.first { $0.key == key }?.bitmap }

    func cacheSource(_ key: String, _ b: RGBABitmap) {
        sources.removeAll { $0.key == key }
        sources.insert((key, b), at: 0)
        if sources.count > 3 { sources.removeLast() }
    }
}
