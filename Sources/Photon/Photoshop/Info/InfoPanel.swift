import AppKit
import Observation
import PhotonCore
import SwiftUI

// Owner: info agent. Photoshop's Info panel (F8): the composite's colour under the pointer (RGB,
// or K in a Grayscale document, HSB, Lab), the pointer's X/Y in the ruler units, the selection's or Free Transform's W/H, the
// colour samplers (Color Sampler tool, I), the document size, and the current tool's hint.

/// Where the pointer is over the canvas, and what's under it (read for the Info panel only while
/// the panel is showing).
@MainActor @Observable final class InfoPointer {
    static let shared = InfoPointer()

    private(set) var docID: UUID?
    /// Canvas px, top-left origin; nil when the pointer is off the canvas view.
    private(set) var point: CGPoint?
    private(set) var sample: DocInfo.Sample?
    /// Photoshop's Sample Size for the readout (1 = point, 3 = 3 by 3 average, 5…).
    var sampleSize = 1
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var lastSampled = Date.distantPast

    func move(_ doc: DocumentModel?, to p: CGPoint?) {
        docID = doc?.id
        point = p
        guard let doc, let p, WorkspaceController.shared.layout.isShowing(PanelID.info) else { sample = nil; return }
        // at most ~30 readings a second while painting or dragging
        pending?.cancel()
        let wait = max(0, 0.033 - Date().timeIntervalSince(lastSampled))
        pending = Task { @MainActor [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard let self, !Task.isCancelled else { return }
            self.lastSampled = Date()
            self.sample = DocInfo.sample(doc.document, renderer: doc.renderer, at: p, size: self.sampleSize)
        }
    }

    /// The harness: a reading at `p` now.
    func read(_ doc: DocumentModel, at p: CGPoint) {
        docID = doc.id
        point = p
        sample = DocInfo.sample(doc.document, renderer: doc.renderer, at: p, size: sampleSize)
    }
}

/// The colour samplers placed with the Color Sampler tool, per document (up to 10, as in Photoshop).
@MainActor @Observable final class ColorSamplers {
    static let shared = ColorSamplers()
    static let limit = 10
    private(set) var points: [UUID: [CGPoint]] = [:]

    func of(_ doc: DocumentModel) -> [CGPoint] { points[doc.id] ?? [] }

    @discardableResult
    func add(_ p: CGPoint, to doc: DocumentModel) -> Bool {
        var a = of(doc)
        guard a.count < Self.limit else { return false }
        a.append(p)
        points[doc.id] = a
        return true
    }

    func move(_ i: Int, to p: CGPoint, in doc: DocumentModel) {
        guard var a = points[doc.id], a.indices.contains(i) else { return }
        a[i] = p
        points[doc.id] = a
    }

    func remove(_ i: Int, from doc: DocumentModel) {
        guard var a = points[doc.id], a.indices.contains(i) else { return }
        a.remove(at: i)
        points[doc.id] = a
    }

    func clear(_ doc: DocumentModel) { points[doc.id] = [] }

    /// The canvas changed: they stay on what they were placed on.
    func map(_ doc: DocumentModel, _ f: (CGPoint) -> CGPoint) { if let a = points[doc.id], !a.isEmpty { points[doc.id] = a.map(f) } }
}

struct DocInfoPanel: View {
    @Bindable var session: DocumentSession
    var body: some View {
        PanelSection(title: "Info") {
            if let doc = session.active {
                InfoPanelBody(doc: doc, session: session, pointer: .shared, samplers: .shared)
            } else {
                Text("No document open.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct InfoPanelBody: View {
    @Bindable var doc: DocumentModel
    let session: DocumentSession
    @Bindable var pointer: InfoPointer
    @Bindable var samplers: ColorSamplers
    @State private var samplerReadings: [DocInfo.Sample?] = []

    private var prefs: PSPreferences { .shared }

    var body: some View {
        let mine = pointer.docID == doc.id
        let p = mine ? pointer.point : nil
        let s = mine ? pointer.sample : nil
        let unit = prefs.rulerUnits
        let c = doc.document.canvas
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 0) {
                InfoBlock(symbol: "eyedropper", rows: rgbRows(s), footer: c.isGray ? "" : c.isCMYK ? totalInk(s) : c.isFloat ? "32-bit" : "8-bit")
                Divider().frame(height: 52).padding(.horizontal, 8)
                InfoBlock(symbol: "eyedropper.halffull", rows: hsbRows(s), footer: labLine(s))
            }
            Divider()
            HStack(alignment: .top, spacing: 0) {
                InfoBlock(symbol: "plus", rows: [
                    ("X", p.map { len($0.x, axis: Double(c.width)) } ?? ""),
                    ("Y", p.map { len($0.y, axis: Double(c.height)) } ?? ""),
                ], footer: unit.short)
                Divider().frame(height: 36).padding(.horizontal, 8)
                let wh = sizeReadout
                InfoBlock(symbol: "square.dashed", rows: [
                    ("W", wh.map { len($0.width, axis: Double(c.width)) } ?? ""),
                    ("H", wh.map { len($0.height, axis: Double(c.height)) } ?? ""),
                ], footer: sizeFooter)
            }
            let pts = samplers.of(doc)
            if !pts.isEmpty {
                Divider()
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(Array(pts.enumerated()), id: \.offset) { i, _ in
                        let r = i < samplerReadings.count ? samplerReadings[i] : nil
                        HStack(alignment: .top, spacing: 6) {
                            Text("#\(i + 1)").font(.system(size: 11, weight: .semibold)).frame(width: 24, alignment: .leading)
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(rgbRows(r), id: \.0) { row in
                                    Text("\(row.0): \(row.1)").font(.system(size: 11).monospacedDigit())
                                }
                            }
                        }
                    }
                }
                .task(id: "\(doc.revision)|\(pts)") { samplerReadings = pts.map { DocInfo.sample(doc.document, renderer: doc.renderer, at: $0, size: pointer.sampleSize) } }
            }
            Divider()
            Text("Doc: \(c.width) px × \(c.height) px (\(Int(c.ppi)) ppi), \(c.profileStatusLabel)")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Text(toolHint).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Picker("Sample Size", selection: $pointer.sampleSize) {
                    Text("Point Sample").tag(1)
                    Text("3 by 3 Average").tag(3)
                    Text("5 by 5 Average").tag(5)
                    Text("11 by 11 Average").tag(11)
                }
                .pickerStyle(.menu).controlSize(.small).fixedSize()
                Spacer()
                if !pts.isEmpty { Button("Clear") { samplers.clear(doc) }.controlSize(.small).help("Delete every colour sampler") }
            }
        }
    }

    private func len(_ v: CGFloat, axis: Double) -> String {
        let u = prefs.rulerUnits
        return DocInfo.format(Double(v), perPixel: u.perPixel(ppi: doc.document.canvas.ppi, extent: axis), unit: u.short)
    }

    /// W/H: Free Transform's box while it's open, the Ruler's line, else the selection's bounds.
    private var sizeReadout: CGSize? {
        if let t = doc.transformState.session { return CGSize(width: abs(t.box.width), height: abs(t.box.height)) }
        if session.tool == .ruler, let r = doc.ruler { return r.size }
        guard doc.selection != nil else { return nil }
        return InfoSelectionBounds.bounds(doc)?.size
    }

    private var sizeFooter: String {
        if doc.transformState.isActive { return "transform" }
        if session.tool == .ruler, let r = doc.ruler { return RulerText.angleAndLengths(r, doc) }
        return doc.selection != nil ? "selection" : ""
    }

    private func rgbRows(_ s: DocInfo.Sample?) -> [(String, String)] {
        if doc.document.canvas.isFloat {
            let l = s.flatMap { $0.alpha > 0 ? $0.light : nil }
            func n(_ v: Double?) -> String { v.map { String(format: abs($0) >= 100 ? "%.1f" : "%.3f", $0) } ?? "" }
            return doc.document.canvas.isGray ? [("K", n(l?.r))] : [("R", n(l?.r)), ("G", n(l?.g)), ("B", n(l?.b))]
        }
        if doc.document.canvas.isGray { return [("K", s.flatMap { $0.alpha > 0 ? "\(DocumentPixels.inkPercent(number: $0.r))%" : nil } ?? "")] }
        if doc.document.canvas.isLab {
            let l = s?.ink?.lab
            return [("L", l.map { "\(Int($0.l.rounded()))" } ?? ""), ("a", l.map { "\(Int($0.a.rounded()))" } ?? ""), ("b", l.map { "\(Int($0.b.rounded()))" } ?? "")]
        }
        if doc.document.canvas.isCMYK {
            let v = s?.ink?.values.map { "\(Int(($0 * 100).rounded()))%" } ?? ["", "", "", ""]
            return Array(zip(["C", "M", "Y", "K"], v))
        }
        guard let s, s.alpha > 0 else { return [("R", ""), ("G", ""), ("B", "")] }
        let e = s.eightBit
        return [("R", "\(e.r)"), ("G", "\(e.g)"), ("B", "\(e.b)")]
    }

    /// How much ink lies there in all (a press takes about 300 %).
    private func totalInk(_ s: DocInfo.Sample?) -> String {
        s?.ink.map { "Total Ink \(Int(($0.values.reduce(0, +) * 100).rounded()))%" } ?? "Total Ink"
    }

    private func hsbRows(_ s: DocInfo.Sample?) -> [(String, String)] {
        guard let s, s.alpha > 0 else { return [("H", ""), ("S", ""), ("B", "")] }
        let h = DocInfo.hsb(s.rgb)
        return [("H", "\(h.h)°"), ("S", "\(h.s)%"), ("B", "\(h.b)%")]
    }

    private func labLine(_ s: DocInfo.Sample?) -> String {
        guard let s, s.alpha > 0 else { return "Lab" }
        let l = s.ink?.lab.map { (l: Int($0.l.rounded()), a: Int($0.a.rounded()), b: Int($0.b.rounded())) } ?? DocInfo.lab(s.rgb)
        return "L \(l.l)  a \(l.a)  b \(l.b)"
    }

    private var toolHint: String {
        let t = session.tool
        switch t {
        case .colorSampler: return "Click to place a colour sampler (\(samplers.of(doc).count) of \(ColorSamplers.limit)). Drag one to move it, ⌥-click to delete it."
        case .historyBrush: return "History Brush: paints “\(HistoryBrushToolHandler.sourceLabel(doc))” back."
        default: return t.blurb
        }
    }
}

/// The selection's bounds, cached per selection (they're slow to measure on big pixel selections).
@MainActor enum InfoSelectionBounds {
    private static var cache: (key: String, rect: CGRect?)?
    static func bounds(_ doc: DocumentModel) -> CGRect? {
        let key = "\(doc.id)|\(doc.selectionRevision)|\(doc.document.canvas.width)x\(doc.document.canvas.height)"
        if let c = cache, c.key == key { return c.rect }
        let r = doc.selectionBounds
        cache = (key, r)
        return r
    }
}

/// One of the Info panel's readout blocks: a symbol, label/value rows, a footer.
private struct InfoBlock: View {
    let symbol: String
    let rows: [(String, String)]
    var footer = ""

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                ForEach(rows, id: \.0) { r in
                    HStack(spacing: 4) {
                        Text(r.0 + ":").foregroundStyle(.secondary).frame(width: 16, alignment: .leading)
                        Text(r.1).monospacedDigit().frame(minWidth: 44, alignment: .trailing)
                    }
                    .font(.system(size: 11))
                }
                if !footer.isEmpty { Text(footer).font(.system(size: 10)).foregroundStyle(.tertiary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
