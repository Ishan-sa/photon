import AppKit
import PhotonCore
import SwiftUI

// Owner: track 3. Split Warp in Free Transform's Warp mode (Photoshop 2020+): the options bar's
// Split Crosswise / Split Vertically / Split Horizontally buttons (arm one, then click on the warp
// to split there), ⌥-click to split at a point (crosswise, or across the split line it's on), the
// Grid menu (Default, 3 x 3, 4 x 4, 5 x 5, Custom…) and Remove Warp Split (the canvas menu, over a
// split line). The grid maths is PhotonCore/WarpMesh.swift; the warp stays one History step with
// the rest of Free Transform.

enum WarpSplitKind: String, CaseIterable {
    case crosswise, vertical, horizontal

    var title: String {
        switch self {
        case .crosswise: "Split Warp Crosswise"
        case .vertical: "Split Warp Vertically"
        case .horizontal: "Split Warp Horizontally"
        }
    }

    var symbol: String {
        switch self {
        case .crosswise: "plus.square"
        case .vertical: "rectangle.split.2x1"
        case .horizontal: "rectangle.split.1x2"
        }
    }
}

@MainActor enum SplitWarp {
    /// ⌥-click: across a split line when the click is on one (Photoshop picks the other way),
    /// crosswise elsewhere inside the warp; nil outside it.
    static func optionClickKind(_ M: WarpMesh, at p: CGPoint, frame f: WarpFrame, radius r: Double) -> WarpSplitKind? {
        guard let n = f.normalised(p), let uv = M.inverse(n), (0...1).contains(Double(uv.x)), (0...1).contains(Double(uv.y)) else { return nil }
        let tol = r / Double(max(min(f.size.width, f.size.height), 1))
        if let line = M.splitLine(near: n, tolerance: tol) { return line.vertical ? .horizontal : .vertical }
        return .crosswise
    }

    /// Splits the session's warp at the canvas point `p` (a preset first becomes Custom). False
    /// when the point isn't on the warp.
    @discardableResult
    static func split(_ kind: WarpSplitKind, at p: CGPoint, session s: inout FreeTransformSession, frame f: WarpFrame) -> Bool {
        let w = s.warp ?? LayerWarp(style: .custom)
        let M = w.mesh(content: f.size)
        guard let n = f.normalised(p), let uv = M.inverse(n) else { NSSound.beep(); return false }
        let u = Double(uv.x), v = Double(uv.y)
        guard (0.001...0.999).contains(u), (0.001...0.999).contains(v) else { NSSound.beep(); return false }
        let out: WarpMesh = switch kind {
        case .crosswise: M.splitting(u: u, v: v)
        case .vertical: M.splitting(u: u)
        case .horizontal: M.splitting(v: v)
        }
        s.warp = LayerWarp(custom: out)
        return true
    }

    /// The split line under the canvas point (for Remove Warp Split).
    static func line(at p: CGPoint, doc: DocumentModel) -> (vertical: Bool, index: Int)? {
        guard let s = doc.transformState.session, s.mode == .warp, let w = s.warp, w.isSplit, let f = WarpFrame(doc, s),
              let n = f.normalised(p) else { return nil }
        let tol = handleRadius(doc) / Double(max(min(f.size.width, f.size.height), 1))
        return w.mesh(content: f.size).splitLine(near: n, tolerance: tol)
    }
}

extension DocumentModel {
    /// The canvas menu's Split Warp items: arm the split (entering Warp first if needed).
    func armWarpSplit(_ kind: WarpSplitKind) {
        if transformState.session?.mode != .warp { beginWarp() }
        guard var s = transformState.session, s.mode == .warp else { NSSound.beep(); return }
        s.warpSplit = s.warpSplit == kind ? nil : kind
        transformState.session = s
    }

    /// Splits the warp at a canvas point right away (the canvas menu at its click point, the harness).
    func splitWarp(_ kind: WarpSplitKind, at p: CGPoint) {
        if transformState.session?.mode != .warp { beginWarp() }
        guard var s = transformState.session, s.mode == .warp, let f = WarpFrame(self, s) else { NSSound.beep(); return }
        if SplitWarp.split(kind, at: p, session: &s, frame: f) {
            s.warpSplit = nil
            transformState.session = s
            applyTransformBox()
        }
    }

    /// Remove Warp Split: the split line under the canvas point goes.
    func removeWarpSplit(at p: CGPoint) {
        guard var s = transformState.session, let w = s.warp, let f = WarpFrame(self, s), let line = SplitWarp.line(at: p, doc: self) else {
            NSSound.beep(); return
        }
        let M = w.mesh(content: f.size)
        s.warp = LayerWarp(custom: line.vertical ? M.removingColumnSplit(line.index) : M.removingRowSplit(line.index))
        transformState.session = s
        applyTransformBox()
    }

    /// The Grid menu: Default (one patch), or `n` × `m` equal patches. The shape stays: the
    /// current warp is joined back to one patch and split evenly.
    func setWarpGrid(columns n: Int, rows m: Int) {
        if transformState.session?.mode != .warp { beginWarp() }
        guard var s = transformState.session, s.mode == .warp, let f = WarpFrame(self, s) else { NSSound.beep(); return }
        let w = s.warp ?? LayerWarp(style: .custom)
        var M = w.mesh(content: f.size).removingSplits()
        for k in 1..<max(n, 1) { M = M.splitting(u: Double(k) / Double(n)) }
        for k in 1..<max(m, 1) { M = M.splitting(v: Double(k) / Double(m)) }
        s.warp = LayerWarp(custom: M)
        s.warpSplit = nil
        transformState.session = s
        applyTransformBox()
    }

    /// The Grid menu's current choice ("Default", "3 x 3"…).
    var warpGridLabel: String {
        guard let s = transformState.session, let w = s.warp, w.isSplit else { return "Default" }
        let c = (w.columns?.count ?? 0) + 1, r = (w.rows?.count ?? 0) + 1
        let even = { (b: [Double]?, k: Int) in (b ?? []).enumerated().allSatisfy { abs($0.element - Double($0.offset + 1) / Double(k)) < 1e-6 } }
        if c == r, [3, 4, 5].contains(c), even(w.columns, c), even(w.rows, r) { return "\(c) x \(r)" }
        return "Custom"
    }
}

/// The Warp options bar's Split buttons and Grid menu (left of the Warp style picker, as in
/// Photoshop).
struct SplitWarpControls: View {
    @Bindable var doc: DocumentModel

    var body: some View {
        let armed = doc.transformState.session?.warpSplit
        HStack(spacing: 6) {
            Text("Split:").foregroundStyle(.secondary)
            ForEach(WarpSplitKind.allCases, id: \.self) { k in
                Toggle(isOn: Binding(get: { armed == k }, set: { _ in doc.armWarpSplit(k) })) { Image(systemName: k.symbol) }
                    .toggleStyle(.button)
                    .help("\(k.title): click on the warp to split it there (⌥-click splits without the button)")
            }
            Text("Grid:").foregroundStyle(.secondary).padding(.leading, 4)
            Menu(doc.warpGridLabel) {
                Button("Default") { doc.setWarpGrid(columns: 1, rows: 1) }
                Button("3 x 3") { doc.setWarpGrid(columns: 3, rows: 3) }
                Button("4 x 4") { doc.setWarpGrid(columns: 4, rows: 4) }
                Button("5 x 5") { doc.setWarpGrid(columns: 5, rows: 5) }
                Divider()
                Button("Custom…") { CustomWarpGridDialog.run(doc) }
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Warp grid size")
        }
    }
}

/// Grid ▸ Custom…: Photoshop's Custom Grid Size (Columns, Rows).
struct CustomWarpGridDialog: View {
    let doc: DocumentModel
    let close: () -> Void
    @State private var columns = 3
    @State private var rows = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Custom Grid Size").font(.headline)
            Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Columns:")
                    TextField("", value: $columns, format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                }
                GridRow {
                    Text("Rows:")
                    TextField("", value: $rows, format: .number).textFieldStyle(.roundedBorder).frame(width: 60)
                }
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { columns = 3; rows = 3 })
                Button("OK") {
                    doc.setWarpGrid(columns: min(max(columns, 1), 50), rows: min(max(rows, 1), 50))
                    close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 240)
    }

    @MainActor static func run(_ doc: DocumentModel) {
        PSDialog.present { close in CustomWarpGridDialog(doc: doc, close: close) }
    }
}
