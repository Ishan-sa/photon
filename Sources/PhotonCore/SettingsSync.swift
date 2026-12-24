import Foundation

/// What a change to one photo changed, to make the same change to others: Auto Sync, and
/// photon-cli's sync with `set`. Only the settings that changed go (a slider moved, not the panel
/// it's in), each to the same value; everything else on the other photos stays as it is.
///
/// Crop, healing and masks go when they're what changed, as in Lightroom. What belongs to one photo
/// doesn't: 90° turns, guides, Remove's fills (pictures made from that photo), and Upright's
/// correction (its mode goes, and is worked out for each photo from its own lines).
public struct SettingsChange: Sendable {
    private let before: EditSettings
    private let after: EditSettings
    private let groups: [any Group]
    /// Something of it stays on the photo it was made on.
    public let leavesFills: Bool
    /// The photo was turned: its crop, Transform and masks changed only to follow that.
    private let turned: Bool

    public init(from before: EditSettings, to after: EditSettings) {
        self.before = before
        self.after = after
        turned = before.quarterTurns != after.quarterTurns
        let all: [(any Group)?] = [
            Part(\.light, before, after), Part(\.hsl, before, after), Part(\.detail, before, after), Part(\.toneCurve, before, after),
            Part(\.pointColor, before, after), Part(\.colorGrading, before, after), Part(\.calibration, before, after),
            Part(\.lens, before, after), Part(\.effects, before, after),
            Part(\.lensBlur, Self.unpainted(before), Self.unpainted(after)), Part(\.hdr, before, after),
        ]
        groups = all.compactMap { $0 }
        func fills(_ e: EditSettings) -> Int { e.layers.reduce(0) { n, l in if case .retouch(let r) = l.adjustment { return n + r.fills.count }; return n } }
        leavesFills = fills(after) > fills(before)
    }

    /// Without Lens Blur's Focus and Blur strokes: they were painted on one photo's content.
    private static func unpainted(_ e: EditSettings) -> EditSettings { var e = e; e.lensBlur.strokes = []; return e }

    /// Nothing in it is for other photos.
    public var isEmpty: Bool {
        groups.isEmpty && (turned || (before.transform == after.transform && before.crop == after.crop && before.layers == after.layers))
    }

    /// The same change on another photo.
    public func apply(to target: EditSettings) -> EditSettings {
        var t = target
        for g in groups { g.put(on: &t) }
        guard !turned else { return t }
        if before.transform != after.transform {
            var (b, a) = (before.transform, after.transform)
            let mode = a.upright.mode, again = a.upright != b.upright
            b.upright = UprightCorrection(); a.upright = UprightCorrection()
            let own = t.transform.upright
            if let p = Part(\.transform, before.with(b), after.with(a)) { p.put(on: &t) }
            t.transform.upright = again && mode != .guided ? UprightCorrection(mode: mode) : own
        }
        if before.crop != after.crop { t.crop = after.crop }
        if before.layers != after.layers { t.layers = layers(onto: t.layers) }
        return t
    }

    /// Layers keep their ids on every photo, so a later change to the same one finds it.
    private func layers(onto target: [Layer]) -> [Layer] {
        let was = Dictionary(before.layers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = Set(after.layers.map(\.id))
        // deleted here: deleted there
        var out = target.filter { was[$0.id] == nil || now.contains($0.id) }
        for (i, l) in after.layers.enumerated() where was[l.id] != l {
            if let j = out.firstIndex(where: { $0.id == l.id }) {
                out[j] = Self.own(l, fills: Self.fills(out[j])).movedSpots(onto: [out[j]])
            } else if was[l.id] == nil {
                let new = Self.own(l, fills: []).movedSpots(onto: target)
                if case .retouch(let r) = new.adjustment, r.strokes.isEmpty, case .retouch(let mine) = l.adjustment, !mine.fills.isEmpty { continue }
                // above the layer it's above here
                let under = after.layers[..<i].last { u in out.contains { $0.id == u.id } }
                let at = under.flatMap { u in out.firstIndex { $0.id == u.id } }.map { $0 + 1 } ?? (i == 0 && !before.layers.isEmpty ? 0 : out.count)
                out.insert(new, at: at)
            }
        }
        return out
    }

    private static func fills(_ l: Layer) -> [FillPatch] { if case .retouch(let r) = l.adjustment { return r.fills }; return [] }

    /// The layer with the photo's own Remove fills in place of the ones it came with.
    private static func own(_ l: Layer, fills: [FillPatch]) -> Layer {
        var l = l
        if case .retouch(var r) = l.adjustment { r.fills = fills; l.adjustment = .retouch(r) }
        return l
    }

    // MARK: Groups of settings

    private protocol Group: Sendable { func put(on e: inout EditSettings) }

    /// One group's changed values, by their paths in its JSON (so a new setting is included by being there).
    private struct Part<T: Codable & Equatable & Sendable>: Group {
        let key: WritableKeyPath<EditSettings, T> & Sendable
        let before: T, after: T
        let changes: [Change]

        init?(_ key: WritableKeyPath<EditSettings, T> & Sendable, _ before: EditSettings, _ after: EditSettings) {
            guard before[keyPath: key] != after[keyPath: key] else { return nil }
            self.key = key
            self.before = before[keyPath: key]; self.after = after[keyPath: key]
            var list: [Change] = []
            Change.find(Tree.of(self.before), Tree.of(self.after), [], &list)
            changes = list
        }

        func put(on e: inout EditSettings) {
            let own = e[keyPath: key]
            // most photos of a batch had the same values as this one
            if own == before { e[keyPath: key] = after; return }
            guard var tree = Tree.of(own) as? [String: Any] else { return }
            for c in changes { tree = c.put(on: tree, 0) as? [String: Any] ?? tree }
            guard let d = try? JSONSerialization.data(withJSONObject: tree), let v = try? JSONDecoder().decode(T.self, from: d) else { return }
            e[keyPath: key] = v
        }
    }

    private enum Tree {
        static func of<T: Encodable>(_ v: T) -> Any {
            (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(v))) ?? [String: Any]()
        }
    }

    /// A value at a path (names, and places in lists of numbers); nil takes it out.
    private struct Change: @unchecked Sendable {
        enum Step { case key(String), index(Int) }
        var path: [Step]
        var value: Any?

        static func find(_ a: Any?, _ b: Any?, _ path: [Step], _ out: inout [Change]) {
            if let x = a as? [String: Any], let y = b as? [String: Any] {
                for k in Set(x.keys).union(y.keys) { find(x[k], y[k], path + [.key(k)], &out) }
            } else if let x = a as? [NSNumber], let y = b as? [NSNumber], x.count == y.count, !x.isEmpty {
                for i in x.indices where x[i] != y[i] { out.append(Change(path: path + [.index(i)], value: y[i])) }     // HSL's eight colours
            } else if !same(a, b) {
                out.append(Change(path: path, value: b))
            }
        }

        private static func same(_ a: Any?, _ b: Any?) -> Bool {
            switch (a, b) {
            case (nil, nil): true
            case let (x?, y?): (x as? NSObject)?.isEqual(y) ?? false
            default: false
            }
        }

        func put(on node: Any?, _ depth: Int) -> Any? {
            guard depth < path.count else { return value }
            switch path[depth] {
            case .key(let k):
                var o = node as? [String: Any] ?? [:]
                o[k] = put(on: o[k], depth + 1)
                return o
            case .index(let i):
                guard var a = node as? [Any], i < a.count, let v = value else { return node }
                a[i] = v
                return a
            }
        }
    }
}

private extension EditSettings {
    func with(_ t: TransformParams) -> EditSettings { var e = self; e.transform = t; return e }
}

extension EditSettings {
    /// Exposure within what the photo's slider can show: a merged HDR's goes to ±10, every other
    /// photo's to ±5, so settings pasted from one onto the other stop there, as in Lightroom.
    public func fitting(_ photo: URL) -> EditSettings {
        // a clip takes the settings Lightroom allows on video
        if PhotoScanner.isVideo(VirtualCopy.master(of: photo)) { return forVideo.exposureWithin5 }
        guard abs(light.exposure) > 5, !LinearDNG.isMerged(photo) else { return self }
        return exposureWithin5
    }

    private var exposureWithin5: EditSettings {
        guard abs(light.exposure) > 5 else { return self }
        var e = self
        e.light.exposure = min(5, max(-5, light.exposure))
        return e
    }
}
