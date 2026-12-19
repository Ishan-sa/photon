import CoreGraphics
import CoreImage
import CryptoKit
import Foundation

// Object Selection (Photos mode's Select Object: a box drawn around an object) with Select
// Subject's engines. BiRefNet finds the main object in whatever it's shown, so it runs on the
// box's crop (the box plus the same margin Apple Vision's path uses) and the result is kept to the
// box the same way. Only the BiRefNet engines fit: the downloaded model (Device) and fal.ai's
// BiRefNet v2 (Cloud). The other cloud services are background removers tuned for whole photos,
// so with them (and with Apple Vision chosen) Object Selection stays on Apple Vision's instance
// masks, as before. A BiRefNet engine that fails falls back along Select Subject's chain, then to
// Apple Vision, with a notice. Results are kept per photo and box (memory and disk), so renders,
// slider drags and later launches never run the engine again.

/// Object Selection results from an engine, kept per photo key and box.
public enum ObjectMaskStore {
    /// Next to the kept subjects (tests point that folder at a temporary one).
    public static var folder: URL { SubjectMaskStore.folder.appendingPathComponent("Objects", isDirectory: true) }

    /// A stable name for a box (rounded like the render cache's).
    static func boxID(_ box: CGRect) -> String {
        let s = AIMasks.objectWhat(box)
        return SHA256.hash(data: Data(s.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func files(_ key: String, _ box: CGRect) -> [URL] {
        let prefix = "\(key)--\(boxID(box))--"
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "png" }
    }

    /// Which engine made the kept result for this photo and box, if any.
    public static func engine(for key: String, box: CGRect) -> String? {
        guard !key.isEmpty, let f = files(key, box).first else { return nil }
        return String(f.deletingPathExtension().lastPathComponent.dropFirst(key.count + boxID(box).count + 4))
    }

    /// The kept crop mask (grey, the crop's aspect) for this photo and box.
    public static func load(_ key: String, box: CGRect) -> CGImage? {
        guard !key.isEmpty, let f = files(key, box).first, let cg = CloudEngine.decode((try? Data(contentsOf: f)) ?? Data()) else { return nil }
        return SubjectEngines.greyImage(cg.greyBytes(), cg.width, cg.height)
    }

    public static func save(_ mask: CGImage, key: String, box: CGRect, engine: String) throws {
        guard !key.isEmpty else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        remove(key, box: box)
        try CloudEngine.png(mask).write(to: folder.appendingPathComponent("\(key)--\(boxID(box))--\(engine).png"), options: .atomic)
    }

    public static func remove(_ key: String, box: CGRect) {
        for f in files(key, box) { try? FileManager.default.removeItem(at: f) }
    }

    /// The kept result placed for a photo of `aspect` (nil: Apple Vision's path runs).
    static func piece(_ key: String, box: CGRect, aspect: CGSize) -> ObjectPiece? {
        guard let cg = load(key, box: box), let (_, crop, _) = AIMasks.objectCrop(box, size: aspect) else { return nil }
        return ObjectPiece(mask: SubjectEngines.ciImage(cg), rect: crop)
    }
}

/// What an Object Selection run did.
public struct ObjectSelectionRun: Sendable {
    /// "vision" when Apple Vision's instance masks select it (the renderer does that itself).
    public let engine: String
    public let engineName: String
    /// A fallback, or an engine that can't select in a box: say it to the user.
    public let notice: String?
}

public enum ObjectSelection {
    /// Engines that find an object in a box: the BiRefNet ones.
    public static let engineIDs: Set<String> = ["model", "fal"]

    /// Longest edge of the crop an engine is shown.
    static let cropEdge: CGFloat = 1024

    /// The engines to try for `choice`, in Select Subject's order, keeping those that fit, and a
    /// note when the choice can't be honoured.
    public static func plan(_ choice: SubjectEngineChoice = .auto) -> (engines: [SubjectEngine], note: String?) {
        let p = SubjectEngines.plan(choice)
        let fits = p.engines.filter { engineIDs.contains($0.id) }
        var note = p.note?.replacingOccurrences(of: "Select Subject", with: "Object Selection")
        // an engine asked for by name that can't do boxes: say so (Photon's setting: quietly Vision)
        if case .engine(let id) = choice, !engineIDs.contains(id), id != "vision", note == nil {
            let name = SubjectEngines.statuses().first { $0.id == id }?.name ?? id
            note = "\(name) can't select an object in a box, so Object Selection used \(fits.first?.name ?? VisionSubjectEngine().name)."
        }
        return (fits, note)
    }

    /// Apple Vision selects the object in `box` from now on: drops anything kept for it.
    public static func useVision(key: String, box: CGRect) {
        ObjectMaskStore.remove(key, box: box)
        AIMasks.setCached(key, AIMasks.objectWhat(box), nil)
    }

    /// When `engine` already selected the object in `box` on this photo (as it's framed now),
    /// makes the renderers use that result and returns true: no need to run it again.
    public static func reuse(key: String, box: CGRect, engine: String) -> Bool {
        guard ObjectMaskStore.engine(for: key, box: box) == engine else { return false }
        AIMasks.setCached(key, AIMasks.objectWhat(box), nil)       // the renderer loads the kept one
        return true
    }

    /// Selects the object in `box` (normalised, top-left origin) of `base` (the developed photo the
    /// mask reads) with a BiRefNet engine when `choice` has one, and keeps the result for `key`
    /// (the photo and its geometry) so the renderers use it. With no engine that fits, anything
    /// kept for the box is dropped and Apple Vision's path selects it when the mask renders.
    @discardableResult
    public static func prepare(base: CIImage, box: CGRect, key: String, choice: SubjectEngineChoice = .auto) async -> ObjectSelectionRun {
        let (engines, note) = plan(choice)
        let vision = VisionSubjectEngine()
        let what = AIMasks.objectWhat(box)
        func useVision(_ notice: String?) -> ObjectSelectionRun {
            Self.useVision(key: key, box: box)
            return ObjectSelectionRun(engine: vision.id, engineName: vision.name, notice: notice)
        }
        guard let first = engines.first else { return useVision(note) }
        let ext = base.extent
        guard let (b, crop, mPx) = AIMasks.objectCrop(box, size: ext.size) else { return useVision(note) }
        // the same engine already worked on this photo and box: reuse it
        if ObjectMaskStore.engine(for: key, box: box) == first.id, let piece = ObjectMaskStore.piece(key, box: box, aspect: ext.size) {
            AIMasks.setCached(key, what, piece)
            return ObjectSelectionRun(engine: first.id, engineName: first.name, notice: note)
        }
        let cr = CGRect(x: ext.minX + crop.minX * ext.width, y: ext.minY + (1 - crop.maxY) * ext.height,
                        width: crop.width * ext.width, height: crop.height * ext.height)
        guard let shown = SubjectEngines.cgImage(base.cropped(to: cr), maxEdge: cropEdge) else { return useVision(note) }
        var failures: [String] = []
        for e in engines {
            do {
                let raw = try await e.mask(for: SubjectEngines.scaled(shown, maxEdge: e.maxInputEdge))
                let m = keptToBox(SubjectEngines.fit(SubjectEngines.matte(raw), to: shown), box: b, crop: crop,
                                  margin: mPx * CGFloat(shown.width) / max(cr.width, 1))
                try? ObjectMaskStore.save(m, key: key, box: box, engine: e.id)
                AIMasks.setCached(key, what, ObjectPiece(mask: SubjectEngines.ciImage(m), rect: crop))
                let notice = failures.isEmpty ? note : "Object Selection: " + failures.joined(separator: " ") + " Used \(e.name) instead."
                return ObjectSelectionRun(engine: e.id, engineName: e.name, notice: notice)
            } catch is CancellationError {
                break
            } catch {
                var why = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                while why.hasSuffix(".") { why.removeLast() }
                if case SubjectError.notConfigured = error { failures.append("\(e.name) isn't set up (\(why)).") }
                else { failures.append("\(e.name) failed (\(why)).") }
            }
        }
        return useVision(failures.isEmpty ? note : "Object Selection: " + failures.joined(separator: " ") + " Used \(vision.name) instead.")
    }

    /// An engine's crop mask kept to the box, as Apple Vision's path does (`margin`: crop-mask px).
    static func keptToBox(_ m: CGImage, box: CGRect, crop: CGRect, margin: CGFloat) -> CGImage {
        let w = m.width, h = m.height
        var v = m.greyBytes().map { Float($0) / 255 }
        AIMasks.keepToBox(&v, w: w, h: h, box: AIMasks.boxInCrop(box, crop: crop, w: w, h: h), margin: Float(max(2, margin * 0.9)))
        return SubjectEngines.greyImage(v.map { UInt8(min(max($0, 0), 1) * 255 + 0.5) }, w, h)
    }
}
