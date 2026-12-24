import CoreGraphics
import Foundation

// Photoshop's .grd gradients. Version 5 (Photoshop 6 and later) is a descriptor holding the list of
// gradients, followed in later Photoshops by a 'phry' block with their groups, as .abr has. Version 3
// is a plain list of stops. Adobe describes neither; both are as others have written them down.

public enum GradientFile {
    public enum Problem: LocalizedError, Equatable {
        case notGradients(String), version(String, Int), damaged(String), empty(String), nothingToWrite
        public var errorDescription: String? {
            switch self {
            case .notGradients(let n): "“\(n)” isn't a gradients file."
            case .version(let n, let v): "“\(n)” is a version \(v) gradients file, which Photon can't read (it reads 3 and 5)."
            case .damaged(let n): "“\(n)” is damaged: none of its gradients could be read."
            case .empty(let n): "“\(n)” has no gradients in it."
            case .nothingToWrite: "There are no gradients to export."
            }
        }
    }

    public struct Contents: Sendable {
        public var version = 0
        /// In the file's order, each with the group it is in there.
        public var gradients: [GradientPreset] = []
        public var skipped = 0
        public var notes: [String] = []
        public var summary: String? {
            var n = notes
            if skipped > 0 { n.insert(skipped == 1 ? "1 gradient couldn't be read." : "\(skipped) gradients couldn't be read.", at: 0) }
            return n.isEmpty ? nil : n.joined(separator: " ")
        }
    }

    public static func read(_ url: URL) throws -> Contents { try read(try Data(contentsOf: url), name: url.lastPathComponent) }

    public static func read(_ data: Data, name: String = "The file") throws -> Contents {
        var c = PSDCursor(data)
        guard (try? c.key()) == "8BGR", let v = try? c.u16() else { throw Problem.notGradients(name) }
        var out = Contents()
        out.version = Int(v)
        switch v {
        case 3: try three(&c, name, &out)
        case 5: try five(&c, name, &out)
        default: throw Problem.version(name, Int(v))
        }
        guard !out.gradients.isEmpty else { throw out.skipped > 0 ? Problem.damaged(name) : Problem.empty(name) }
        return out
    }

    // MARK: Version 5

    private static func five(_ c: inout PSDCursor, _ name: String, _ out: inout Contents) throws {
        guard (try? c.u32()) == 16, let d = try? PSDDescriptor.read(&c), case .list(let l)? = d["GrdL"] else { throw Problem.damaged(name) }
        let made: [GradientPreset?] = l.map { v in
            guard case .object(let o) = v else { return nil }
            return gradient(o.object("Grad") ?? o, &out)
        }
        out.skipped += made.filter { $0 == nil }.count
        var groups = [String?](repeating: nil, count: made.count)
        while let b = c.nextBlock(large: false) {
            guard b.key == "phry", let t = try? PSDDescriptor.read(block: c.data.subdata(in: c.data.startIndex + b.from..<c.data.startIndex + b.to)),
                  case .list(let tree)? = t["hierarchy"] else { continue }
            var open: [String] = [], i = 0
            for case .object(let o) in tree {
                switch o.classID {
                case "Grup": open.append(BrushFile.text(o["Nm  "]) ?? "Group")
                case "groupEnd": _ = open.popLast()
                default: if i < groups.count { groups[i] = open.isEmpty ? nil : open.joined(separator: " / ") }; i += 1
                }
            }
        }
        for (p, g) in zip(made, groups) { if var p { p.group = g; out.gradients.append(p) } }
    }

    private static func note(_ s: String, _ out: inout Contents) { if !out.notes.contains(s) { out.notes.append(s) } }

    private static func gradient(_ o: PSDDescriptor, _ out: inout Contents) -> GradientPreset? {
        let name = BrushFile.text(o["Nm  "]) ?? "Gradient"
        if case .enumerated(_, "ClNs")? = o["GrdF"] { note("Noise gradients can't be read.", &out); return nil }
        if let s = o.number("Intr"), s < 4095 { note("Smoothness isn't kept: every gradient is at 100%.", &out) }
        // colours in any model, and the ones that follow the foreground and background, as plain RGB
        var d = o
        d.items.removeAll { $0.0 == "Intr" }
        for i in d.items.indices where d.items[i].0 == "Clrs" {
            guard case .list(let l) = d.items[i].1 else { continue }
            d.items[i].1 = .list(l.map { v in
                guard case .object(var s) = v else { return v }
                let c: RGB
                switch s["Type"] {
                case .enumerated(_, "FrgC")?: c = .black; note("Stops that follow the foreground or background colour came in black and white.", &out)
                case .enumerated(_, "BckC")?: c = .white; note("Stops that follow the foreground or background colour came in black and white.", &out)
                default: c = s.object("Clr ").flatMap(colour) ?? .black
                }
                s.items.removeAll { $0.0 == "Clr " }
                s.items.append(("Clr ", PSDEffects.color(c)))
                return .object(s)
            })
        }
        var g = GradientFill()
        guard PSDEffects.gradient(d, into: &g) else { return nil }
        return tidy(name, g)
    }

    private static func tidy(_ name: String, _ g: GradientFill) -> GradientPreset {
        var g = g
        g.midpoints = g.midpoints.map(GradientFill.clampMid)
        return GradientPreset(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Gradient" : name, g)
    }

    static func colour(_ o: PSDDescriptor) -> RGB? {
        func n(_ k: String) -> Double? { o.number(k) }
        if let h = n("H   "), let s = n("Strt"), let b = n("Brgh") { return PSColorMath.rgb(h: h / 360, s: min(max(s / 100, 0), 1), b: min(max(b / 100, 0), 1)) }
        if let c = n("Cyn "), let m = n("Mgnt"), let y = n("Ylw "), let k = n("Blck") { return SwatchFile.cmyk(share(c), share(m), share(y), share(k)) }
        if let l = n("Lmnc"), let a = n("A   "), let b = n("B   ") { return LabColor(l: min(max(l, 0), 100), a: a.within(128), b: b.within(128)).rgb.clipped }
        return PSDAdjustments.color(o)?.clipped
    }
    private static func share(_ v: Double) -> Double { min(max(v / 100, 0), 1) }

    // MARK: Version 3

    private static func three(_ c: inout PSDCursor, _ name: String, _ out: inout Contents) throws {
        guard let n = try? Int(c.u16()) else { throw Problem.damaged(name) }
        for i in 0..<n {
            do {
                let title = try c.pascal(pad: 1)
                var g = GradientFill()
                g.stops = []
                for j in 0..<Int(try c.u16()) {
                    let at = Double(try c.u32()) / 4096, mid = Double(try c.u32()) / 100, space = try c.u16()
                    let v = [try c.u16(), try c.u16(), try c.u16(), try c.u16()], kind = try c.u16()
                    let own = SwatchFile.color(space: space, v)
                    if kind == 1 || kind == 2 { note("Stops that follow the foreground or background colour came in black and white.", &out) }
                    g.stops.append(GradientStop(min(max(at, 0), 1), kind == 1 ? .black : kind == 2 ? .white : own ?? .black))
                    if j > 0 { g.midpoints.append(GradientFill.clampMid(mid)) }
                }
                var ops: [GradientOpacityStop] = []
                for _ in 0..<Int(try c.u16()) {
                    let at = Double(try c.u32()) / 4096, mid = Double(try c.u32()) / 100, v = Double(try c.u16()) / 255
                    if !ops.isEmpty { ops[ops.count - 1].midpoint = GradientFill.clampMid(mid) }
                    ops.append(GradientOpacityStop(min(max(at, 0), 1), min(v, 1)))
                }
                try c.skip(6)
                guard !g.stops.isEmpty else { out.skipped += 1; continue }
                if g.stops.count == 1 { g.stops.append(GradientStop(1, g.stops[0].color)) }
                if g.midpoints.allSatisfy({ abs($0 - 0.5) < 1e-6 }) { g.midpoints = [] }
                if ops.contains(where: { $0.opacity < 1 }) { g.opacityStops = ops }
                out.gradients.append(tidy(title, g))
            } catch { out.skipped += n - i; return }
        }
    }

    // MARK: Writing

    public static func data(_ list: [GradientPreset]) throws -> Data {
        guard !list.isEmpty else { throw Problem.nothingToWrite }
        var b = PSDBytes()
        b.key("8BGR"); b.u16(5)
        // the groups' gradients together, in the order the groups first come
        var groups: [String?] = []
        for p in list where !groups.contains(p.group) { groups.append(p.group) }
        let sorted = groups.flatMap { g in list.filter { $0.group == g } }
        b.bytes(PSDDescriptor("null", [("GrdL", .list(sorted.map { .object(PSDDescriptor("Grdn", [("Grad", PSDEffects.gradient($0.gradient, name: $0.name))])) }))]).blockData)
        if groups != [nil] {
            var tree: [PSDValue] = []
            for g in groups {
                let presets = list.filter { $0.group == g }.map { _ in PSDValue.object(PSDDescriptor("preset")) }
                if let g { tree.append(.object(PSDDescriptor("Grup", [("Nm  ", .text(g)), ("zuid", .text(UUID().uuidString.lowercased()))]))) }
                tree += presets
                if g != nil { tree.append(.object(PSDDescriptor("groupEnd"))) }
            }
            b.key("8BIM"); b.key("phry")
            b.section(pad: 4) { $0.bytes(PSDDescriptor("null", [("hierarchy", .list(tree))]).blockData) }
        }
        return b.data
    }

    public static func write(_ list: [GradientPreset], to url: URL) throws {
        let d = try data(list)
        try SafeFiles.replacing(url) { try d.write(to: $0) }
    }
}

extension GradientPresetLibrary {
    /// Import Gradients…: adds a file's gradients, the ones in no group to one named after the file. A
    /// name that's taken gets a number (a preset is known by its name).
    @discardableResult
    public func importFile(_ url: URL) throws -> GradientFile.Contents {
        var c = try GradientFile.read(url)
        let own = url.deletingPathExtension().lastPathComponent
        var taken = Set((saved.map(\.name) + GradientPreset.builtIn().map(\.name)).map { $0.lowercased() })
        for i in c.gradients.indices {
            let name = c.gradients[i].name
            var n = 2, new = name
            while taken.contains(new.lowercased()) { new = "\(name) \(n)"; n += 1 }
            taken.insert(new.lowercased())
            c.gradients[i].name = new
            c.gradients[i].group = c.gradients[i].group ?? own
        }
        for g in c.gradients.compactMap(\.group) { try addGroup(g) }
        try add(all: c.gradients)
        return c
    }
}
