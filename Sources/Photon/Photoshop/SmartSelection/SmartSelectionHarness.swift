import AppKit
import PhotonCore
import SwiftUI

extension PSHarness {
    /// Smart selection flags, run in the order given (coordinates in canvas px):
    ///   --ps-wand x,y[,tolerance][,global][,add|subtract|intersect]
    ///   --ps-quick-select x1,y1,x2,y2[,…][,size=N][,subtract]   a Quick Selection stroke through the points
    ///   --ps-quick-preview x1,y1,x2,y2[,…][,size=N]              the same stroke left mid-drag (live region shows)
    ///   --ps-modify expand:10|contract:10|feather:8|smooth:4|border:6
    ///   --ps-select-subject  --ps-select-sky  --ps-object-select x,y,w,h
    ///   --ps-color-range #hex[,fuzziness][,invert][,mask]   (mask: into the active layer's mask, as from Properties)  or  highlights|midtones|shadows|skin[,fuzziness]
    ///   --ps-color-range-sheet  --ps-modify-sheet <kind>      open the sheets
    ///   --ps-color-range-cancel     opens Color Range, changes its settings as the dialog would, closes it without OK
    ///                               and prints whether the shared settings went back (Photoshop's Cancel)
    ///   --ps-smart-sheets-png <file> both sheets drawn side by side in a dark panel (to check their layout)
    ///   --ps-selection-png <file>    the selection as a grey PNG (≤ 2048 px)
    ///   --ps-selection-debug <file>  the composite with everything unselected tinted red
    static func smartSelections(_ a: [String], session: DocumentSession) async {
        SmartSelectionOptions.install()
        var i = 0
        while i < a.count {
            let flag = a[i], arg = i + 1 < a.count ? a[i + 1] : ""
            i += 1
            guard flag.hasPrefix("--ps-"), let doc = session.active else { continue }
            let parts = arg.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            let nums = parts.compactMap { Double($0) }
            func op() -> SelectionOp {
                parts.contains("add") ? .add : parts.contains("subtract") ? .subtract : parts.contains("intersect") ? .intersect : .replace
            }
            switch flag {
            case "--ps-wand":
                guard nums.count >= 2 else { continue }
                let st = SmartSelectionState.shared
                if nums.count > 2 { st.tolerance = nums[2] }
                st.contiguous = !parts.contains("global")
                let t0 = Date()
                await doc.magicWand(at: CGPoint(x: nums[0], y: nums[1]), op: op())
                await report("wand \(arg) in \(ms(t0))", doc)
            case "--ps-quick-select", "--ps-quick-preview":
                let pts = stride(from: 0, to: nums.count - 1, by: 2).map { CGPoint(x: nums[$0], y: nums[$0 + 1]) }
                if let s = parts.first(where: { $0.hasPrefix("size=") }), let v = Double(s.dropFirst(5)) { session.brushSize = v }
                session.tool = .quickSelection
                let h = QuickSelectionToolHandler.shared
                let t0 = Date()
                if flag == "--ps-quick-preview" {
                    await h.preview(pts, doc: doc, session: session)
                    print("ps-smart: quick preview \(arg) in \(ms(t0))")
                } else {
                    await h.stroke(pts, doc: doc, session: session, modifiers: parts.contains("subtract") ? .option : [])
                    await report("quick \(arg) in \(ms(t0))", doc)
                }
            case "--ps-modify":
                let kv = arg.split(separator: ":")
                guard kv.count == 2, let v = Double(kv[1]), let m = SelectionModify(kind: String(kv[0]), amount: v) else { continue }
                let t0 = Date()
                await doc.modifySelectionNow(m)
                await report("modify \(arg) in \(ms(t0))", doc)
            case "--ps-select-subject", "--ps-select-sky":
                let t0 = Date()
                await doc.aiSelection(flag == "--ps-select-sky" ? .sky : .subject, label: flag == "--ps-select-sky" ? "Select Sky" : "Select Subject")
                await report("\(flag.dropFirst(5)) in \(ms(t0))", doc)
            case "--ps-object-select":
                guard nums.count == 4 else { continue }
                let c = doc.document.canvas
                let t0 = Date()
                await doc.aiSelection(.object(x: nums[0] / Double(c.width), y: nums[1] / Double(c.height),
                                              w: nums[2] / Double(c.width), h: nums[3] / Double(c.height)), label: "Object Selection", op: op())
                await report("object \(arg) in \(ms(t0))", doc)
            case "--ps-color-range":
                guard let first = parts.first else { continue }
                let st = SmartSelectionState.shared
                let presets: [String: ColorRangeSelect.Mode] = ["highlights": .highlights, "midtones": .midtones, "shadows": .shadows, "skin": .skinTones]
                var add: [RGB] = []
                let mode = presets[first.lowercased()] ?? .sampled
                if mode == .sampled { guard let c = hexColor(first) else { continue }; add = [c] }
                let fuzz = nums.first ?? st.fuzziness
                let t0 = Date()
                await doc.colorRangeSelect(mode: mode, add: add, subtract: [], fuzziness: fuzz, invert: parts.contains("invert"),
                                           intoMask: parts.contains("mask"))
                await report("color range \(arg) in \(ms(t0))", doc)
            case "--ps-color-range-sheet":
                session.sheet = .colorRange
                try? await Task.sleep(for: .milliseconds(600))
            case "--ps-color-range-cancel":
                let st = SmartSelectionState.shared
                session.sheet = .colorRange
                try? await Task.sleep(for: .milliseconds(600))
                guard let opening = st.colorRangeDialog.opening else { print("ps-smart: color range cancel → the dialog didn't open"); continue }
                st.fuzziness = opening.fuzziness == 175 ? 20 : 175
                st.colorRangeInvert.toggle()
                st.colorRangeMode = opening.mode == .highlights ? .shadows : .highlights
                st.colorSubtract.append(RGB(0.1, 0.2, 0.3))
                let reset = st.colorRangeDialog.reset() == opening
                session.sheet = nil
                try? await Task.sleep(for: .milliseconds(400))
                print("ps-smart: color range cancel → settings restored:", st.colorRange == opening, "dialog closed:", !st.colorRangeDialog.isOpen,
                      "reset target is the opening:", reset, "fuzziness", st.fuzziness, "mode", st.colorRangeMode.rawValue, "invert", st.colorRangeInvert)
            case "--ps-modify-sheet":
                session.sheet = .modifySelection(arg)
                try? await Task.sleep(for: .milliseconds(300))
            case "--ps-smart-sheets-png":
                await sheetsImage(doc, to: URL(fileURLWithPath: arg))
            case "--ps-selection-png":
                guard let sel = doc.selection else { print("ps-smart: no selection to write"); continue }
                let d = doc.document, r = doc.renderer
                let s = SmartSelectionEngine.size(d.canvas, maxEdge: 2048)
                let bmp = await Task.detached { SmartSelectionEngine.bitmap(sel, doc: d, renderer: r, width: s.w, height: s.h) }.value
                if let cg = bmp.cgImage() { try? DocumentPackage.writePNG(cg, to: URL(fileURLWithPath: arg)) }
            case "--ps-selection-debug":
                if let cg = await debugImage(doc) { try? DocumentPackage.writePNG(cg, to: URL(fileURLWithPath: arg)) }
            default: break
            }
        }
    }

    private static func sheetsImage(_ doc: DocumentModel, to url: URL) async {
        let size = NSSize(width: 900, height: 470)
        let w = QuietPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: NSWindow.StyleMask([.titled]).union(.nonactivatingPanel), backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = NSHostingView(rootView: HStack(alignment: .top, spacing: 20) {
            ColorRangeSheet(doc: doc).background(Color(white: 0.17))
            ModifySelectionSheet(doc: doc, kind: "feather").background(Color(white: 0.17))
        }.padding(10).frame(width: size.width, height: size.height, alignment: .topLeading).background(Color(white: 0.1)))
        if let screen = AppDelegate.targetScreen { w.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.minY + 40)) }
        w.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(1500))
        if let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        w.close()
    }

    private static func ms(_ t0: Date) -> String { "\(Int(Date().timeIntervalSince(t0) * 1000)) ms" }

    /// Prints the selection's bounds (canvas px, > 50%) and how much of the canvas it covers.
    private static func report(_ what: String, _ doc: DocumentModel) async {
        guard let sel = doc.selection else { print("ps-smart:", what, "→ no selection"); return }
        let d = doc.document, r = doc.renderer
        let s = SmartSelectionEngine.size(d.canvas, maxEdge: 1024)
        let bmp = await Task.detached { SmartSelectionEngine.bitmap(sel, doc: d, renderer: r, width: s.w, height: s.h) }.value
        let cover = Double(bmp.selectedCount) / Double(max(1, bmp.width * bmp.height)) * 100
        if let b = bmp.bounds(threshold: 0.5) {
            let k = 1 / s.k
            print("ps-smart:", what, "→ bounds", Int(b.minX * k), Int(b.minY * k), Int(b.width * k), Int(b.height * k),
                  String(format: "cover %.1f%%", cover), "items", sel.items.count)
        } else {
            print("ps-smart:", what, "→ empty selection")
        }
    }

    /// The composite with unselected areas tinted red (Quick Mask style), ≤ 1600 px.
    private static func debugImage(_ doc: DocumentModel) async -> CGImage? {
        let d = doc.document, r = doc.renderer, sel = doc.selection
        return await Task.detached { () -> CGImage? in
            let s = SmartSelectionEngine.size(d.canvas, maxEdge: 1600)
            let src = SmartSelectionEngine.source(doc: d, renderer: r, layer: nil, maxEdge: 1600)
            let m = sel.map { SmartSelectionEngine.bitmap($0, doc: d, renderer: r, width: s.w, height: s.h) } ?? SelectionMatte(width: s.w, height: s.h, fill: 1)
            var px = src.pixels
            for i in 0..<(min(src.width * src.height, m.width * m.height)) {
                let v = m.values[i], t = (1 - v) * 0.6
                px[i * 4] = UInt8(Float(px[i * 4]) * (1 - t) + 255 * t)
                px[i * 4 + 1] = UInt8(Float(px[i * 4 + 1]) * (1 - t))
                px[i * 4 + 2] = UInt8(Float(px[i * 4 + 2]) * (1 - t))
                px[i * 4 + 3] = 255
            }
            return ColorRangeSheet.image(RGBABitmap(width: src.width, height: src.height, pixels: px))
        }.value
    }
}
