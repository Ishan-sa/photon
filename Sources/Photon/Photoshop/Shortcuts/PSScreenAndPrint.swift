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
    private(set) static var lastAsked = true

    static func image(_ doc: DocumentModel) -> CGImage? {
        let c = doc.document.canvas
        let img = doc.renderer.picture(doc.document, scale: 1)
        let ext = CGRect(x: 0, y: 0, width: c.width, height: c.height)
        // on white, like paper
        let flat = img.composited(over: CIImage(color: .white).cropped(to: ext)).cropped(to: ext)
        return DocCanvasNSView.context.createCGImage(flat, from: ext, format: .RGBA8, colorSpace: c.lookSpace.cgSpace)
    }

    /// `asking`: false is File ▸ Print One Copy, which goes straight to the printer used last.
    static func run(_ doc: DocumentModel, asking: Bool = true) {
        guard let cg = image(doc) else { NSSound.beep(); return }
        let c = doc.document.canvas
        // printed size in points from the document's ppi
        let size = NSSize(width: Double(c.width) / max(c.ppi, 1) * 72, height: Double(c.height) / max(c.ppi, 1) * 72)
        lastPrepared = CGSize(width: cg.width, height: cg.height)
        if CommandLine.arguments.contains("--harness") { lastAsked = asking; print("ps-print: prepared \(cg.width)x\(cg.height) at \(Int(size.width))x\(Int(size.height)) pt"); return }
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
        op.showsPrintPanel = asking
        if let w = NSApp.mainWindow ?? NSApp.keyWindow {
            op.runModal(for: w, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            op.run()
        }
    }
}
