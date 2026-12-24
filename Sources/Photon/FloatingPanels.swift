import AppKit
import PhotonCore
import SwiftUI

/// Floating panels: each in its own utility window above the main window, showing the same
/// live panel on the same photo. Kept in step with the workspace's `floating` list; closing a
/// window closes the panel (reopen it from the Window menu).
@MainActor
final class FloatingPanels: NSObject, NSWindowDelegate {
    static let shared = FloatingPanels()

    /// The photos the panels edit; set by the main window.
    weak var model: LibraryModel? { didSet { sync() } }
    private(set) var windows: [String: NSPanel] = [:]
    private var closingByCode = false

    /// Automated runs keep their windows up even though the app isn't active.
    private var quiet: Bool { CommandLine.arguments.contains("--harness") || AppDelegate.targetScreen != nil }

    func sync() {
        guard let model else { return }
        let ws = WorkspaceController.shared
        let wanted = ws.layout.floating
        for (id, w) in windows where !wanted.contains(where: { $0.id == id }) {
            closingByCode = true
            w.close()
            closingByCode = false
            windows[id] = nil
        }
        for f in wanted {
            let w = windows[f.id] ?? make(f, model: model)
            if ws.showsFloating {
                if !w.isVisible { if quiet { w.orderFrontRegardless() } else { w.orderFront(nil) } }
            } else if w.isVisible {
                w.orderOut(nil)
            }
        }
    }

    private func make(_ f: FloatingPanel, model: LibraryModel) -> NSPanel {
        // a saved frame on a display that's gone falls back to a spot on the main screen
        let saved = f.frame.map { NSRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
            .flatMap { r in NSScreen.screens.contains { $0.visibleFrame.intersects(r) } ? r : nil }
        let main = (WorkspaceController.mainWindow?.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let frame = saved ?? NSRect(x: main.maxX - 720, y: main.maxY - 560, width: WorkspaceLayout.defaultDockWidth, height: 440)
        let p = NSPanel(contentRect: frame, styleMask: NSWindow.StyleMask([.titled, .closable, .resizable, .utilityWindow]).union(QuietRun.floating),
                        backing: .buffered, defer: false)
        p.setFrame(frame, display: false)
        p.title = PanelRegistry.title(f.id)
        p.identifier = NSUserInterfaceItemIdentifier("photon.panel.\(f.id)")
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = !quiet
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.backgroundColor = NSColor(white: 0.15, alpha: 1)
        p.minSize = NSSize(width: WorkspaceLayout.minDockWidth, height: 120)
        p.maxSize = NSSize(width: WorkspaceLayout.maxDockWidth * 1.5, height: 4000)
        p.contentView = NSHostingView(rootView: FloatingPanelView(id: f.id, model: model))
        p.delegate = self
        windows[f.id] = p
        return p
    }

    private func id(of n: Notification) -> String? {
        guard let w = n.object as? NSPanel else { return nil }
        return windows.first { $0.value === w }?.key
    }

    private func remember(_ n: Notification) {
        guard let id = id(of: n), let w = windows[id] else { return }
        let r = w.frame
        WorkspaceController.shared.update(animated: false) {
            $0.setFloatingFrame(id, PanelFrame(x: r.minX, y: r.minY, width: r.width, height: r.height))
        }
    }

    func windowDidMove(_ n: Notification) { remember(n) }
    func windowDidResize(_ n: Notification) { remember(n) }

    func windowWillClose(_ n: Notification) {
        guard !closingByCode, let id = id(of: n) else { return }
        windows[id] = nil
        WorkspaceController.shared.update { $0.close(id) }
    }
}

/// A floating panel's contents: the panel at the window's width, scrolling if it's tall.
struct FloatingPanelView: View {
    let id: String
    @Bindable var model: LibraryModel
    @State private var contentWidth: CGFloat = 0

    var body: some View {
        GeometryReader { g in
            let width = contentWidth > 0 ? min(contentWidth, g.size.width) : g.size.width
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    if !model.hasCurrent, WorkspaceController.shared.mode == .lightroom {
                        note("No photo selected")
                    } else if !PanelRegistry.applies(id, model) {
                        note(PanelRegistry.unavailableNote(id, model))
                        Button("Dock") { WorkspaceController.shared.update { $0.dockPanel(id) } }
                            .controlSize(.small).frame(maxWidth: .infinity)
                    } else {
                        PanelContent(id: id, model: model)
                            .environment(\.panelHost, PanelHost(id: id, floating: true))
                            .environment(\.panelWidth, width)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { contentWidth = $0 }
            }
            .disabled((model.panelsDisabled || (model.module == .develop && model.isOnVideo)) && WorkspaceController.shared.mode == .lightroom)
        }
        .frame(minWidth: WorkspaceLayout.minDockWidth, minHeight: 100)
        .background(Color(white: 0.15))
        .preferredColorScheme(.dark)
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).padding(.top, 24)
    }
}
