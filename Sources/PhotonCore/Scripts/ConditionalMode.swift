import Foundation

/// File ▸ Automate ▸ Conditional Mode Change: the document goes to Target Mode when its mode is one of the
/// source modes, and stays as it is otherwise. Made for actions that run on files of every mode.
public struct ConditionalMode: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        case bitmap, grayscale, duotone, indexed, rgb, cmyk, lab, multichannel

        public var label: String {
            switch self {
            case .bitmap: "Bitmap"
            case .grayscale: "Grayscale"
            case .duotone: "Duotone"
            case .indexed: "Indexed Color"
            case .rgb: "RGB Color"
            case .cmyk: "CMYK Color"
            case .lab: "Lab Color"
            case .multichannel: "Multichannel"
            }
        }

        /// The document's mode.
        public init(_ c: DocCanvas) {
            if let k = c.special?.kind {
                self = switch k { case .bitmap: .bitmap; case .duotone: .duotone; case .indexed: .indexed; case .multichannel: .multichannel }
            } else { self = c.isGray ? .grayscale : c.isCMYK ? .cmyk : c.isLab ? .lab : .rgb }
        }

        /// The ones a document can be sent to: a Duotone needs its inks chosen (Image ▸ Mode ▸ Duotone).
        public static let targets: [Mode] = allCases.filter { $0 != .duotone }
    }

    public var sources: Set<Mode>
    public var target: Mode

    public init(sources: Set<Mode> = [], target: Mode = .rgb) { self.sources = sources; self.target = target }

    /// Whether `doc` is one it changes.
    public func applies(to c: DocCanvas) -> Bool { let m = Mode(c); return m != target && sources.contains(m) }

    /// Changes the mode when it applies, going by Grayscale or RGB where Photoshop's menu does too, with
    /// the modes' own default options. Returns whether it did.
    @discardableResult
    public func run(on doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> Bool {
        guard applies(to: doc.canvas) else { return false }
        var d = doc
        let pkg = renderer.package
        func plain(_ space: DocColorSpace) throws {
            if d.canvas.isBitmap { try BitmapMode.toGray(&d, renderer: renderer) }
            try DocumentMode.setMode(&d, to: space, renderer: renderer)
        }
        if d.canvas.isFloat, target != .rgb, target != .grayscale { try DocumentMode.setBitDepth(&d, to: 16, package: pkg) }       // only those two have 32 bits
        switch target {
        case .grayscale: try plain(.workingGray)
        case .rgb: try plain(.workingRGB)
        case .cmyk: try plain(.workingCMYK)
        case .lab: try plain(.lab)
        case .duotone: throw SpecialModeError.option("Duotone needs its inks: choose them with Image ▸ Mode ▸ Duotone.")
        case .bitmap:
            if d.canvas.duotone == nil { try plain(.workingGray) }
            try BitmapMode.convert(&d, renderer: renderer)
        case .indexed:
            if !(d.canvas.special == nil && (d.canvas.isRGB || d.canvas.isGray)) { try plain(d.canvas.isGray ? .workingGray : .workingRGB) }
            if d.canvas.bitDepth != 8 { try DocumentMode.setBitDepth(&d, to: 8, package: pkg) }
            try IndexedColor.convert(&d, renderer: renderer)
        case .multichannel:
            if !SpecialModes.available(.multichannel, for: d.canvas) { try plain(d.canvas.isGray ? .workingGray : .workingRGB) }
            try Multichannel.convert(&d, renderer: renderer)
        }
        doc = d
        return true
    }
}
