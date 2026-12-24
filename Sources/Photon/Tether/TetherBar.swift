import AppKit
import PhotonCore
import SwiftUI

/// The bar's window: floats over the photo and never takes the keyboard from it.
@MainActor final class TetherBarPanel {
    private(set) var panel: NSPanel?
    private unowned let tether: TetherController
    init(_ t: TetherController) { tether = t }

    func sync() {
        guard tether.isOn, !tether.barHidden else { panel?.orderOut(nil); if !tether.isOn { panel = nil }; return }
        let p = panel ?? make()
        panel = p
        if let v = p.contentView {
            let size = v.fittingSize, top = p.frame.maxY
            p.setFrame(NSRect(x: p.frame.minX, y: top - size.height, width: size.width, height: size.height), display: true)
        }
        if !p.isVisible { if QuietRun.on { p.orderFrontRegardless() } else { p.orderFront(nil) } }
    }

    private func make() -> NSPanel {
        let v = NSHostingView(rootView: TetherBar(tether: tether))
        let size = v.fittingSize
        let main = WorkspaceController.mainWindow?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        let p = QuietPanel(contentRect: NSRect(x: main.midX - size.width / 2, y: main.minY + 90, width: size.width, height: size.height),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = !QuietRun.on
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.appearance = NSAppearance(named: .darkAqua)
        p.title = "Tethered Capture"
        p.contentView = v
        return p
    }
}

/// Lightroom's tether bar: the camera and shot, what the camera says it's set to, the look for new photos, and
/// the shutter button when this camera has one for macOS.
struct TetherBar: View {
    @Bindable var tether: TetherController
    @State private var explains = false

    private var s: TetherSession? { tether.session }

    var body: some View {
        Group { if tether.barSmall { small } else { full } }
            .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.12)))
            .preferredColorScheme(.dark)
            .fixedSize()
    }

    private var small: some View {
        HStack(spacing: 8) { shutter; close }.padding(8)
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 18) {
                camera.frame(width: 190, alignment: .leading)
                settings
                look
                shutter
                VStack(spacing: 10) {
                    close
                    Button { if let m = tether.model { tether.showSettings(m) } } label: { Image(systemName: "gearshape.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Tethered Capture Settings").accessibilityLabel("Tethered Capture Settings")
                }
            }
            Divider()
            status
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(width: 760)
    }

    private var camera: some View {
        VStack(alignment: .leading, spacing: 4) {
            Menu {
                if tether.cameras.isEmpty { Text("No Camera Detected") }
                ForEach(tether.cameras, id: \.id) { c in
                    Toggle(c.name, isOn: Binding(get: { s?.cameraID == c.id }, set: { _ in tether.pick(c) }))
                }
            } label: {
                Text(s?.cameraName ?? "No Camera Detected").font(.system(size: 14, weight: .semibold)).lineLimit(1)
            }
            .menuStyle(.borderlessButton).fixedSize()
            Button { tether.newShot() } label: {
                Text(tether.options.segmentByShots ? tether.options.shot : tether.options.session).font(.system(size: 12)).lineLimit(1).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).disabled(!tether.options.segmentByShots).help(tether.options.segmentByShots ? "New Shot… (⇧⌘T)" : "The session's folder")
        }
    }

    /// Only what the camera really reports.
    @ViewBuilder private var settings: some View {
        let shown = s?.settings.shown ?? []
        HStack(spacing: 16) {
            ForEach(shown, id: \.name) { v in
                VStack(alignment: .leading, spacing: 3) {
                    Text(v.name).font(.system(size: 10)).foregroundStyle(.secondary)
                    Text(v.value).font(.system(size: 14, weight: .medium)).monospacedDigit()
                }
            }
            if shown.isEmpty, s?.state == .ready { Text("This camera doesn't report\nits settings to macOS.").font(.system(size: 11)).foregroundStyle(.tertiary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var look: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Develop Settings").font(.system(size: 10)).foregroundStyle(.secondary)
            Menu {
                Toggle("None", isOn: Binding(get: { tether.develop == nil }, set: { _ in tether.setDevelop(nil) }))
                ForEach(PresetLibrary.shared.sections().filter { !$0.presets.isEmpty }, id: \.name) { g in
                    Menu(g.name) { ForEach(g.presets) { p in Toggle(p.name, isOn: Binding(get: { tether.develop?.id == p.id }, set: { _ in tether.setDevelop(p) })) } }
                }
            } label: { Text(tether.develop?.name ?? "None").font(.system(size: 13)).lineLimit(1) }
                .menuStyle(.borderlessButton).fixedSize()
        }
        .frame(width: 130, alignment: .leading)
    }

    @ViewBuilder private var shutter: some View {
        if s == nil || s?.canTrigger == true {
            Button { tether.trigger() } label: {
                ZStack {
                    Circle().strokeBorder(.white.opacity(tether.canShoot ? 0.9 : 0.25), lineWidth: 3)
                    Circle().fill(.white.opacity(tether.canShoot ? 0.85 : 0.15)).padding(6)
                }
                .frame(width: 52, height: 52)
            }
            .buttonStyle(.plain).disabled(!tether.canShoot).help("Trigger Capture (F12)").accessibilityLabel("Trigger Capture")
        } else {
            Button { explains = true } label: {
                VStack(spacing: 2) { Image(systemName: "camera.badge.ellipsis").font(.system(size: 20)); Text("Use the camera's\nshutter button").font(.system(size: 10)).multilineTextAlignment(.center) }
                    .foregroundStyle(.secondary).frame(width: 92)
            }
            .buttonStyle(.plain).help("Why there's no shutter button here").accessibilityLabel("Use the camera's shutter button")
            .popover(isPresented: $explains) { TetherHelp().padding(16).frame(width: 380) }
        }
    }

    private var close: some View {
        Button { if NSEvent.modifierFlags.contains(.option) { tether.barSmall.toggle() } else { tether.stop() } } label: { Image(systemName: "xmark.circle.fill") }
            .buttonStyle(.plain).foregroundStyle(.secondary).help("Stop Tethered Capture (⌥-click: a small bar)").accessibilityLabel("Stop Tethered Capture")
    }

    private var status: some View {
        HStack(spacing: 8) {
            if tether.ending || s?.receiving != nil || s?.state == .connecting { ProgressView().controlSize(.small) }
            if let w = warning {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(w).fixedSize(horizontal: false, vertical: true)
            } else { Text(words).foregroundStyle(.secondary) }
            Spacer(minLength: 8)
            if s?.state == .ready, s?.missing.isEmpty == false { Button("Try Again") { tether.fetchMissing() } }
            else if tether.trouble != nil { Button("Dismiss") { tether.dismissTrouble() } }
            if s == nil || s?.state == .lost {
                Button("Connection Help") { explains = true }.popover(isPresented: $explains) { TetherHelp().padding(16).frame(width: 380) }
            }
            if tether.isElsewhere { Button("Show Session Photos") { tether.showPhotos() } }
        }
        .font(.system(size: 11)).controlSize(.small).frame(minHeight: 18)
    }

    private var warning: String? {
        if let m = s?.missingWords { return (s?.state == .lost ? "The camera isn't connected. " : "") + m }
        if s?.state == .lost { return "The camera isn't connected. Everything it took so far has arrived." }
        return tether.trouble
    }

    private var words: String {
        guard let s else { return "Connect a camera with its USB cable and turn it on." }
        if tether.ending { return "Taking in the last photos…" }
        if s.state == .connecting { return "Reading the card… Photos taken now may be counted among the ones already on it: wait a moment." }
        if let r = s.receiving { return "Receiving \(r)" + (s.waiting > 0 ? ", \(s.waiting) more to come" : "") }
        let n = "\(s.frames) photo\(s.frames == 1 ? "" : "s") in “\(tether.options.sessionFolder.lastPathComponent)”"
        return s.leftOnCard > 0 ? n + " · \(s.leftOnCard) that \(s.leftOnCard == 1 ? "was" : "were") on the card before stay\(s.leftOnCard == 1 ? "s" : "") there" : n
    }
}

/// What to check when a camera doesn't show, or can't be triggered.
struct TetherHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connecting a camera").font(.headline)
            Text("Photon can only do what a camera allows macOS to do over USB. Some can be triggered from here, others only hand over the photos you take with their own button, and some do neither until their USB mode is changed.")
            Text("• On a Sony, turn on PC Remote (in the Network menu) and set the USB connection mode to PC Remote. The menus differ a little between models.\n• Quit Photos, Image Capture and Imaging Edge: only one program can use the camera.\n• In Image Capture, set “Connecting this camera opens” to No Application.")
            Text("If it still doesn't work, use the camera maker's own program (Imaging Edge for a Sony) and have it save into a folder that File ▸ Auto Import watches. Each photo then comes in here with the same names, keywords and look.")
        }
        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
    }
}
