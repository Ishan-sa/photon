import AppKit
import PhotonCore
import SwiftUI

// The View menu's Proof Setup and Show submenus, and what Show adds to the canvas: layer edges and
// the pixel grid.

/// View ▸ Proof Setup: what Proof Colors and Gamut Warning go by.
enum ProofSetup: Hashable {
    /// Lightroom mode's Soft Proofing profile.
    case photo
    /// Custom…
    case custom
    case profile(ProofProfile)

    @MainActor static var cmyk: ProofSetup { .profile(.cmyk(id: InkProfile.working.id)) }
}

struct ProofSetupMenuItems: View {
    @Bindable var view = PSViewOptions.shared

    var body: some View {
        PSMenuItem(id: "proof.custom", title: (view.proofSetup == .custom ? "✓ " : "") + "Custom…")
        Divider()
        item("proof.cmyk", .cmyk, "Working CMYK")
        ForEach(ProofPlates.allCases, id: \.self) { p in item("proof.\(p.rawValue)", .profile(.plates(id: InkProfile.working.id, p)), p.label) }
        Divider()
        ForEach(ProofScreen.allCases, id: \.self) { s in item("proof.\(s.rawValue)", .profile(.screen(s)), s.label) }
        Divider()
        ForEach(ColorBlindness.allCases, id: \.self) { c in item("proof.\(c.rawValue)", .profile(.colorBlind(c)), c.label) }
        Divider()
        item("proof.photo", .photo, "Photo's Proof Profile")
    }

    private func item(_ id: String, _ setup: ProofSetup, _ title: String) -> some View {
        PSMenuItem(id: id, title: (view.proofSetup == setup ? "✓ " : "") + title)
    }

    /// The setup a menu command stands for.
    @MainActor static func setup(_ id: String) -> ProofSetup? {
        guard id.hasPrefix("proof.") else { return nil }
        let w = String(id.dropFirst(6))
        if w == "photo" { return .photo }
        if w == "cmyk" { return .cmyk }
        if let p = ProofPlates(rawValue: w) { return .profile(.plates(id: InkProfile.working.id, p)) }
        if let s = ProofScreen(rawValue: w) { return .profile(.screen(s)) }
        if let c = ColorBlindness(rawValue: w) { return .profile(.colorBlind(c)) }
        return nil
    }
}

/// View ▸ Show, in Photoshop's order.
struct ShowMenuItems: View {
    let doc: DocumentModel?
    @Bindable var v = PSViewOptions.shared

    var body: some View {
        item("view.layerEdges", v.layerEdges, "Layer Edges")
        item("view.selectionEdges", v.selectionEdges, "Selection Edges")
        item("view.grid", v.grid, "Grid")
        item("view.guides", v.guides, "Guides")
        item("view.smartGuides", v.smartGuides, "Smart Guides")
        ArtboardSliceShowMenuItems()                                             // artboards & slices (Artboards/)
        item("view.pixelGrid", v.pixelGrid, "Pixel Grid")
        Button(doc?.maskToolState.showOverlay == true ? "Hide Mask Overlay  (\\)" : "Show Mask Overlay  (\\)") {
            PSShortcutActions.perform("view.maskOverlay")
        }
        .psCommand("view.maskOverlay")
        Divider()
        PSMenuItem(id: "show.all")
        PSMenuItem(id: "show.none")
        Divider()
        PSMenuItem(id: "show.options")
    }

    private func item(_ id: String, _ on: Bool, _ title: String) -> some View { PSMenuItem(id: id, title: (on ? "✓ " : "") + title) }
}

/// What View ▸ Show has, as All, None and Show Extras Options… change it.
@MainActor enum ShowExtras {
    static let all: [(String, Binding<Bool>)] = [
        ("Layer Edges", on(PSViewOptions.shared, \.layerEdges)), ("Selection Edges", on(PSViewOptions.shared, \.selectionEdges)),
        ("Grid", on(PSViewOptions.shared, \.grid)), ("Guides", on(PSViewOptions.shared, \.guides)), ("Smart Guides", on(PSViewOptions.shared, \.smartGuides)),
        ("Artboard Names", on(ArtboardViewOptions.shared, \.showNames)), ("Slices", on(SliceUI.shared, \.show)),
        ("Notes", on(NotesUI.shared, \.showNotes)), ("Count", on(NotesUI.shared, \.showCounts)), ("Pixel Grid", on(PSViewOptions.shared, \.pixelGrid)),
    ]
    private static func on<T: AnyObject>(_ o: T, _ k: ReferenceWritableKeyPath<T, Bool>) -> Binding<Bool> {
        Binding(get: { o[keyPath: k] }, set: { o[keyPath: k] = $0 })
    }
    static func set(_ on: Bool) {
        for (_, b) in all { b.wrappedValue = on }
        PSViewOptions.shared.extras = on
    }
}

struct ShowExtrasView: View {
    let close: () -> Void
    @State private var was = ShowExtras.all.map(\.1.wrappedValue)
    @State private var now = ShowExtras.all.map(\.1.wrappedValue)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Show Extras Options").font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(now.indices, id: \.self) { i in Toggle(ShowExtras.all[i].0, isOn: $now[i]).toggleStyle(.checkbox) }
            }
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { now = was })
                Button("OK") {
                    for i in now.indices { ShowExtras.all[i].1.wrappedValue = now[i] }
                    if now.contains(true) { PSViewOptions.shared.extras = true }
                    close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 260)
    }
}

/// Proof Setup ▸ Custom…
struct CustomProofView: View {
    let close: () -> Void
    @State private var s = PSViewOptions.shared.customProof
    @State private var printers: [ICCProfileInfo] = []
    @State private var before = (PSViewOptions.shared.proofSetup, PSViewOptions.shared.customProof, PSViewOptions.shared.proofColors)
    @State private var preview = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Customize Proof Condition").font(.headline)
            Form {
                Picker("Device to Simulate:", selection: $s.profile) {
                    ForEach([ProofProfile.sRGB, .displayP3, .adobeRGB], id: \.self) { Text($0.label).tag($0) }
                    Divider()
                    ForEach(InkProfile.choices(), id: \.id) { Text($0.name).tag(ProofProfile.cmyk(id: $0.id)) }
                    if !printers.isEmpty { Divider(); ForEach(printers) { Text($0.name).tag(ProofProfile.icc(path: $0.path)) } }
                }
                Picker("Rendering Intent:", selection: $s.intent) {
                    Text("Relative Colorimetric").tag(ProofIntent.relative)
                    Text("Perceptual").tag(ProofIntent.perceptual)
                }
                Toggle("Simulate Paper Color and Black Ink", isOn: $s.simulatePaper).toggleStyle(.checkbox).disabled(!s.profile.isICC)
            }
            HStack {
                Toggle("Preview", isOn: $preview).toggleStyle(.checkbox)
                Spacer()
                PSCancelButton(cancel: { put(before); close() }, reset: { s = before.1 })
                Button("OK") { put((.custom, s, true)); close() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 420)
        .onChange(of: s) { show() }
        .onChange(of: preview) { show() }
        .onAppear { show() }
        .task { printers = await Task.detached(priority: .utility) { SoftProof.outputProfiles() }.value }
    }

    private func show() { put(preview ? (.custom, s, true) : before) }
    private func put(_ v: (ProofSetup, SoftProofSettings, Bool)) {
        let o = PSViewOptions.shared
        (o.proofSetup, o.customProof, o.proofColors) = v
    }
}

// MARK: - On the canvas

/// Layer Edges and the Pixel Grid.
struct EdgesOverlay: View {
    @Bindable var doc: DocumentModel
    let mapping: CanvasMapping
    @Bindable var v = PSViewOptions.shared

    /// Past this many screen pixels to one of the picture's the grid shows (Photoshop: past 500%).
    static let gridFrom: CGFloat = 5

    var body: some View {
        let _ = doc.followLive()
        let edges = v.extras && v.layerEdges ? boxes : []
        let grid = v.extras && v.pixelGrid && mapping.scale * PSView.backing > Self.gridFrom
        if !edges.isEmpty || grid {
            Canvas { ctx, size in
                if grid { ctx.stroke(lines(size), with: .color(Color(white: 0.75).opacity(0.45)), lineWidth: 1 / PSView.backing) }
                for b in edges {
                    var p = Path()
                    p.addLines([CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY)].map(mapping.toView))
                    p.closeSubpath()
                    ctx.stroke(p, with: .color(Color(red: 0.2, green: 0.55, blue: 1)), lineWidth: 1)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private var boxes: [CGRect] {
        doc.selectedLayerIDs.compactMap { id in
            doc.document.layer(id).flatMap { $0.isBackground ? doc.document.canvasRect : $0.artboardRect ?? doc.renderer.visibleBounds(of: $0, in: doc.document) }
        }
    }

    /// The lines between the pixels on screen.
    private func lines(_ size: CGSize) -> Path {
        let corners = [CGPoint.zero, CGPoint(x: size.width, y: 0), CGPoint(x: 0, y: size.height), CGPoint(x: size.width, y: size.height)].map(mapping.toCanvas)
        let c = mapping.canvasSize
        let x0 = max(0, corners.map(\.x).min()!.rounded(.down)), x1 = min(c.width, corners.map(\.x).max()!.rounded(.up))
        let y0 = max(0, corners.map(\.y).min()!.rounded(.down)), y1 = min(c.height, corners.map(\.y).max()!.rounded(.up))
        var p = Path()
        guard x0 < x1, y0 < y1 else { return p }
        for x in stride(from: x0, through: x1, by: 1) { p.move(to: mapping.toView(CGPoint(x: x, y: y0))); p.addLine(to: mapping.toView(CGPoint(x: x, y: y1))) }
        for y in stride(from: y0, through: y1, by: 1) { p.move(to: mapping.toView(CGPoint(x: x0, y: y))); p.addLine(to: mapping.toView(CGPoint(x: x1, y: y))) }
        return p
    }
}
