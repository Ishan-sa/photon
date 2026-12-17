import AppKit
import CoreImage
import PhotonCore
import SwiftUI

// MARK: - Screen modes (F / ⇧F)

/// Photoshop's three screen modes: Standard, Full Screen with Menu Bar (the window fills the
/// screen, panels stay), Full Screen (panels and bars hidden). Tab still shows/hides the panels.
@MainActor enum PSScreenMode: Int, CaseIterable {
    case standard, fullWithMenuBar, full

    static var current: PSScreenMode = .standard
    private static var savedFrame: NSRect?

    static func cycle(forward: Bool) {
        let all = PSScreenMode.allCases
        let next = all[(current.rawValue + (forward ? 1 : all.count - 1)) % all.count]
        set(next)
    }

    static func set(_ m: PSScreenMode) {
        let ws = WorkspaceController.shared
        let window = NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.contentView?.className.contains("Hosting") == true }
        if current == .standard, m != .standard { savedFrame = window?.frame }
        current = m
        switch m {
        case .standard:
            ws.chrome = .normal
            if let w = window, let f = savedFrame { w.setFrame(f, display: true, animate: false) }
            savedFrame = nil
        case .fullWithMenuBar:
            ws.chrome = .normal
            if let w = window, let s = w.screen { w.setFrame(s.visibleFrame, display: true, animate: false) }
        case .full:
            ws.chrome = .allHidden
            if let w = window, let s = w.screen { w.setFrame(s.visibleFrame, display: true, animate: false) }
        }
        FloatingPanels.shared.sync()
    }

    var label: String {
        switch self {
        case .standard: "Standard Screen Mode"
        case .fullWithMenuBar: "Full Screen Mode With Menu Bar"
        case .full: "Full Screen Mode"
        }
    }
}

// MARK: - Print (⌘P)

/// File ▸ Print: the flattened composite at the document's resolution through the macOS print panel.
@MainActor enum PSPrint {
    /// The last image prepared for printing (the harness checks it without opening the panel).
    private(set) static var lastPrepared: CGSize?

    static func image(_ doc: DocumentModel) -> CGImage? {
        let c = doc.document.canvas
        let img = doc.renderer.render(doc.document, scale: 1)
        let ext = CGRect(x: 0, y: 0, width: c.width, height: c.height)
        // on white, like paper
        let flat = img.composited(over: CIImage(color: .white).cropped(to: ext)).cropped(to: ext)
        return DocCanvasNSView.context.createCGImage(flat, from: ext, format: .RGBA8, colorSpace: c.colorSpace.cgSpace)
    }

    static func run(_ doc: DocumentModel) {
        guard let cg = image(doc) else { NSSound.beep(); return }
        let c = doc.document.canvas
        // printed size in points from the document's ppi
        let size = NSSize(width: Double(c.width) / max(c.ppi, 1) * 72, height: Double(c.height) / max(c.ppi, 1) * 72)
        lastPrepared = CGSize(width: cg.width, height: cg.height)
        if CommandLine.arguments.contains("--harness") { print("ps-print: prepared \(cg.width)x\(cg.height) at \(Int(size.width))x\(Int(size.height)) pt"); return }
        let view = NSImageView(frame: NSRect(origin: .zero, size: size))
        view.image = NSImage(cgImage: cg, size: size)
        view.imageScaling = .scaleProportionallyUpOrDown
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        info.orientation = size.width > size.height ? .landscape : .portrait
        let op = NSPrintOperation(view: view, printInfo: info)
        op.jobTitle = doc.title
        if let w = NSApp.mainWindow ?? NSApp.keyWindow {
            op.runModal(for: w, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            op.run()
        }
    }
}

// MARK: - Brush Settings (F5) and brush presets (, .)

/// Photoshop's General Brushes, stepped through with , and . (and listed in Brush Settings).
@MainActor enum PSBrushPresets {
    struct Preset: Equatable, Identifiable {
        let name: String
        let size: Double
        let hardness: Double
        let pressureSize: Bool
        var id: String { name }
    }

    static let all: [Preset] = [
        Preset(name: "Soft Round", size: 45, hardness: 0, pressureSize: false),
        Preset(name: "Hard Round", size: 30, hardness: 100, pressureSize: false),
        Preset(name: "Soft Round Pressure Size", size: 45, hardness: 0, pressureSize: true),
        Preset(name: "Hard Round Pressure Size", size: 30, hardness: 100, pressureSize: true),
        Preset(name: "Soft Round 100", size: 100, hardness: 0, pressureSize: false),
        Preset(name: "Hard Round 13", size: 13, hardness: 100, pressureSize: false),
    ]

    static var index: Int?

    static func apply(_ i: Int) {
        let p = all[(i % all.count + all.count) % all.count]
        index = all.firstIndex(of: p)
        let s = DocumentSession.shared
        s.brushSize = p.size
        s.brushHardness = p.hardness
        PaintSettings.shared.pressureSize = p.pressureSize
    }

    /// , (−1) / . (+1)
    static func step(_ d: Int) { apply((index ?? (d > 0 ? -1 : 0)) + d) }
}

/// F5: a floating Brush Settings panel.
@MainActor enum PSBrushSettingsPanel {
    private static var panel: NSPanel?

    static var isOpen: Bool { panel?.isVisible == true }

    static func toggle() {
        if let p = panel, p.isVisible { p.orderOut(nil); return }
        let p = panel ?? make()
        panel = p
        p.orderFront(nil)
    }

    private static func make() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 360), styleMask: [.titled, .closable, .utilityWindow],
                        backing: .buffered, defer: false)
        p.title = "Brush Settings"
        p.isFloatingPanel = true
        p.hidesOnDeactivate = true
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.contentViewController = NSHostingController(rootView: PSBrushSettingsView(session: .shared, settings: .shared))
        if let host = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) {
            p.setFrameTopLeftPoint(NSPoint(x: host.frame.maxX - 620, y: host.frame.maxY - 90))
        }
        return p
    }
}

struct PSBrushSettingsView: View {
    @Bindable var session: DocumentSession
    @Bindable var settings: PaintSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Brush Presets  ( , / . )").font(.caption).foregroundStyle(.secondary)
            VStack(spacing: 2) {
                ForEach(Array(PSBrushPresets.all.enumerated()), id: \.offset) { i, p in
                    Button { PSBrushPresets.apply(i) } label: {
                        HStack {
                            Circle().fill(RadialGradient(colors: [.white, .white.opacity(p.hardness / 100)], center: .center,
                                                         startRadius: 0, endRadius: 8))
                                .frame(width: 14, height: 14)
                            Text(p.name)
                            Spacer()
                            Text("\(Int(p.size))").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(PSBrushPresets.index == i ? Color.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Divider()
            row("Size", $session.brushSize, 1...5000, "px")
            row("Hardness", $session.brushHardness, 0...100, "%")
            row("Spacing", $settings.spacing, 1...100, "%")
            row("Smoothing", $settings.smoothing, 0...100, "%")
            row("Opacity", $session.brushOpacity, 1...100, "%")
            row("Flow", $session.brushFlow, 1...100, "%")
            Toggle("Pressure controls size", isOn: $settings.pressureSize).toggleStyle(.checkbox)
            Toggle("Pressure controls opacity", isOn: $settings.pressureOpacity).toggleStyle(.checkbox)   // painting agent
            Toggle("Pressure controls flow", isOn: $settings.pressureFlow).toggleStyle(.checkbox)
        }
        .font(.system(size: 11))
        .padding(12)
        .frame(width: 280)
        .background(PSLook.bar)
        .environment(\.colorScheme, .dark)
    }

    private func row(_ title: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ unit: String) -> some View {
        HStack {
            Text(title).frame(width: 64, alignment: .leading)
            Slider(value: v, in: r)
            Text("\(Int(v.wrappedValue.rounded()))\(unit)").monospacedDigit().frame(width: 52, alignment: .trailing)
        }
    }
}
