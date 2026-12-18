import AppKit
import PhotonCore
import SwiftUI

/// Layer ▸ Layer Style ▸ Global Light…: the angle and altitude every style with Use Global Light
/// shares. A small sheet on the document window; changes show live, OK makes one History step.
@MainActor enum GlobalLightPanel {
    static var panel: NSPanel?

    static func present(_ doc: DocumentModel) {
        guard panel == nil else { return }
        let start = (doc.document.globalLightAngle, doc.document.globalLightAltitude)
        doc.beginGesture(label: "Global Light")
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 150), styleMask: [.titled], backing: .buffered, defer: false)
        p.title = "Global Light"
        func close(_ ok: Bool) {
            if !ok { doc.live { $0.globalLightAngle = start.0; $0.globalLightAltitude = start.1 } }
            doc.endGesture(label: "Global Light")
            if let parent = p.sheetParent { parent.endSheet(p) } else { p.orderOut(nil) }
            panel = nil
        }
        p.contentView = NSHostingView(rootView: GlobalLightView(doc: doc, done: close).environment(\.colorScheme, .dark))
        panel = p
        if let w = NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) {
            w.beginSheet(p)
        } else {
            p.center(); p.makeKeyAndOrderFront(nil)
        }
    }
}

struct GlobalLightView: View {
    @Bindable var doc: DocumentModel
    let done: (Bool) -> Void
    /// Angle and altitude as the dialog opened (⌥ Reset).
    @State private var opening: (angle: Double, altitude: Double)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            FXAngle(label: "Angle:", angle: Binding(get: { doc.document.globalLightAngle },
                                                    set: { v in doc.live { $0.globalLightAngle = LayerStyleEditor.wrap(v) } }))
            FXSlider(label: "Altitude:", value: Binding(get: { doc.document.globalLightAltitude },
                                                        set: { v in doc.live { $0.globalLightAltitude = min(max(v, 0), 90) } }),
                     range: 0...90, unit: "°")
            HStack {
                Spacer()
                PSCancelButton(cancel: { done(false) }, reset: {
                    guard let o = opening else { return }
                    doc.live { $0.globalLightAngle = o.angle; $0.globalLightAltitude = o.altitude }
                })
                Button("OK") { done(true) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 330)
        .onAppear { if opening == nil { opening = (doc.document.globalLightAngle, doc.document.globalLightAltitude) } }
    }
}
