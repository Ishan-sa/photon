import AppKit
import PhotonCore
import SwiftUI

/// Photoshop mode's preferences (⌘K): units, rulers, history states, guide and grid colours.
/// Saved in user defaults (the harness starts from the defaults and never saves).
@MainActor @Observable final class PSPreferences {
    static let shared = PSPreferences()

    enum Unit: String, CaseIterable, Identifiable {
        case pixels, inches, centimeters, millimeters, points, percent
        var id: String { rawValue }
        var label: String {
            switch self {
            case .pixels: "Pixels"
            case .inches: "Inches"
            case .centimeters: "Centimeters"
            case .millimeters: "Millimeters"
            case .points: "Points"
            case .percent: "Percent"
            }
        }
        var short: String {
            switch self {
            case .pixels: "px"
            case .inches: "in"
            case .centimeters: "cm"
            case .millimeters: "mm"
            case .points: "pt"
            case .percent: "%"
            }
        }
        /// Units per canvas pixel.
        func perPixel(ppi: Double, extent: Double) -> Double {
            let ppi = max(ppi, 1)
            switch self {
            case .pixels: return 1
            case .inches: return 1 / ppi
            case .centimeters: return 2.54 / ppi
            case .millimeters: return 25.4 / ppi
            case .points: return 72 / ppi
            case .percent: return 100 / max(extent, 1)
            }
        }
    }

    enum GuideColor: String, CaseIterable, Identifiable {
        case cyan, lightBlue, magenta, green, red, yellow, gray
        var id: String { rawValue }
        var label: String {
            switch self {
            case .cyan: "Cyan"
            case .lightBlue: "Light Blue"
            case .magenta: "Magenta"
            case .green: "Green"
            case .red: "Red"
            case .yellow: "Yellow"
            case .gray: "Gray"
            }
        }
        /// Black writing reads better on it than white.
        var isLight: Bool { self == .cyan || self == .yellow || self == .green }
        var color: Color {
            switch self {
            case .cyan: Color(red: 0, green: 1, blue: 1)
            case .lightBlue: Color(red: 0.29, green: 0.6, blue: 1)
            case .magenta: Color(red: 1, green: 0, blue: 1)
            case .green: Color(red: 0, green: 0.85, blue: 0.2)
            case .red: Color(red: 1, green: 0.15, blue: 0.15)
            case .yellow: Color(red: 1, green: 0.9, blue: 0)
            case .gray: Color(white: 0.6)
            }
        }
    }

    private let persist = !CommandLine.arguments.contains("--harness")
    private let defaults = UserDefaults.standard

    var rulerUnits: Unit = .pixels { didSet { save("rulerUnits", rulerUnits.rawValue) } }
    /// Pixels in an inch of the screen, for View ▸ Print Size.
    var screenResolution: Double = 72 { didSet { save("screenResolution", screenResolution) } }
    var historyStates = 50 { didSet { save("historyStates", historyStates) } }
    var guideColor: GuideColor = .cyan { didSet { save("guideColor", guideColor.rawValue) } }
    var smartGuideColor: GuideColor = .magenta { didSet { save("smartGuideColor", smartGuideColor.rawValue) } }
    var gridColor: GuideColor = .gray { didSet { save("gridColor", gridColor.rawValue) } }
    /// Gridline every … (in the ruler units; pixels when the units are percent).
    var gridSpacing: Double = 100 { didSet { save("gridSpacing", gridSpacing) } }
    var gridSubdivisions = 4 { didSet { save("gridSubdivisions", gridSubdivisions) } }
    /// Cursors ▸ Painting Cursors (Paint/BrushTipCursor.swift): the brush tip as the pointer.
    var paintingCursors: PSPaintingCursors = .normalBrushTip { didSet { save("paintingCursors", paintingCursors.rawValue) } }
    /// Cursors ▸ Show Crosshair in Brush Tip.
    var crosshairInBrushTip = false { didSet { save("crosshairInBrushTip", crosshairInBrushTip) } }
    /// Cursors ▸ Show Only Crosshair While Painting: the crosshair instead of the tip while a stroke
    /// is painted (Photoshop: better performance with large brushes).
    var onlyCrosshairWhilePainting = false { didSet { save("onlyCrosshairWhilePainting", onlyCrosshairWhilePainting) } }

    init() {
        guard persist else { return }
        if let s = defaults.string(forKey: "ps.pref.rulerUnits").flatMap(Unit.init(rawValue:)) { rulerUnits = s }
        if defaults.object(forKey: "ps.pref.screenResolution") != nil { screenResolution = min(9999, max(1, defaults.double(forKey: "ps.pref.screenResolution"))) }
        if defaults.object(forKey: "ps.pref.historyStates") != nil { historyStates = min(1000, max(1, defaults.integer(forKey: "ps.pref.historyStates"))) }
        if let s = defaults.string(forKey: "ps.pref.guideColor").flatMap(GuideColor.init(rawValue:)) { guideColor = s }
        if let s = defaults.string(forKey: "ps.pref.smartGuideColor").flatMap(GuideColor.init(rawValue:)) { smartGuideColor = s }
        if let s = defaults.string(forKey: "ps.pref.gridColor").flatMap(GuideColor.init(rawValue:)) { gridColor = s }
        if defaults.object(forKey: "ps.pref.gridSpacing") != nil { gridSpacing = max(1, defaults.double(forKey: "ps.pref.gridSpacing")) }
        if defaults.object(forKey: "ps.pref.gridSubdivisions") != nil { gridSubdivisions = min(32, max(1, defaults.integer(forKey: "ps.pref.gridSubdivisions"))) }
        if let s = defaults.string(forKey: "ps.pref.paintingCursors").flatMap(PSPaintingCursors.init(rawValue:)) { paintingCursors = s }
        crosshairInBrushTip = defaults.bool(forKey: "ps.pref.crosshairInBrushTip")
        onlyCrosshairWhilePainting = defaults.bool(forKey: "ps.pref.onlyCrosshairWhilePainting")
    }

    private func save(_ key: String, _ v: Any) {
        if persist { defaults.set(v, forKey: "ps.pref.\(key)") }
    }
}

/// The Preferences window (⌘K).
@MainActor enum PSPreferencesWindow {
    private static var window: NSWindow?

    static func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); return }
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 520), styleMask: [.titled, .closable, .utilityWindow],
                        backing: .buffered, defer: false)
        w.title = "Preferences"
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: PSPreferencesView(prefs: .shared))
        place(w)
        window = w
        w.orderFront(nil)
        if !CommandLine.arguments.contains("--harness") { w.makeKey() }
    }

    static var isOpen: Bool { window?.isVisible == true }
    static func close() { window?.close(); window = nil }
    static func owns(_ w: NSWindow?) -> Bool { w != nil && w === window }

    /// Centred over the main window.
    static func place(_ w: NSWindow) {
        guard let host = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else { w.center(); return }
        let f = host.frame, s = w.frame.size
        w.setFrameOrigin(NSPoint(x: f.midX - s.width / 2, y: f.midY - s.height / 2))
    }
}

struct PSPreferencesView: View {
    @Bindable var prefs: PSPreferences

    var body: some View {
        Form {
            Section("Units & Rulers") {
                Picker("Rulers", selection: $prefs.rulerUnits) {
                    ForEach(PSPreferences.Unit.allCases) { Text($0.label).tag($0) }
                }
                LabeledContent("Screen Resolution") {
                    HStack {
                        TextField("", value: Binding(get: { prefs.screenResolution }, set: { prefs.screenResolution = min(9999, max(1, $0)) }), format: .number).frame(width: 70)
                        Text("pixels/inch").foregroundStyle(.secondary)
                    }
                }
                .help("What View ▸ Print Size takes an inch of the screen to be")
            }
            Section("Performance") {
                Stepper(value: $prefs.historyStates, in: 1...1000) {
                    LabeledContent("History States", value: "\(prefs.historyStates)")
                }
            }
            Section("Cursors") {
                Picker("Painting Cursors", selection: $prefs.paintingCursors) {
                    ForEach(PSPaintingCursors.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Show Crosshair in Brush Tip", isOn: $prefs.crosshairInBrushTip)
                    .disabled(!prefs.paintingCursors.showsTip)
                Toggle("Show Only Crosshair While Painting", isOn: $prefs.onlyCrosshairWhilePainting)
                    .disabled(!prefs.paintingCursors.showsTip)
            }
            Section("Guides, Grid") {
                Picker("Guides", selection: $prefs.guideColor) { ForEach(PSPreferences.GuideColor.allCases) { Text($0.label).tag($0) } }
                Picker("Smart Guides", selection: $prefs.smartGuideColor) { ForEach(PSPreferences.GuideColor.allCases) { Text($0.label).tag($0) } }
                Picker("Grid", selection: $prefs.gridColor) { ForEach(PSPreferences.GuideColor.allCases) { Text($0.label).tag($0) } }
                LabeledContent("Gridline Every") {
                    HStack {
                        TextField("", value: $prefs.gridSpacing, format: .number).frame(width: 70)
                        Text(prefs.rulerUnits == .percent ? "px" : prefs.rulerUnits.short).foregroundStyle(.secondary)
                    }
                }
                Stepper(value: $prefs.gridSubdivisions, in: 1...32) {
                    LabeledContent("Subdivisions", value: "\(prefs.gridSubdivisions)")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440, height: 520)
    }
}
