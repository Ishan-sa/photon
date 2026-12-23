import AppKit
import PhotonCore
import SwiftUI

// What the panels of Slideshow and Print share.

/// A named value with a slider; double-click either to reset it.
struct ShowSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let normal: Double
    var suffix = ""
    var decimals = 0

    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 2) {
                Text(title).font(.callout).lineLimit(1).onTapGesture(count: 2) { value = normal }
                Spacer(minLength: 4)
                TextField("", value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }), format: .number.precision(.fractionLength(decimals)).grouping(.never))
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing).font(.callout.monospacedDigit()).frame(width: 44)
                Text(suffix).font(.callout).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { v in let p = pow(10, Double(decimals)); value = (v * p).rounded() / p }), in: range)
                .controlSize(.mini).resetsOnDoubleClick { value = normal }.accessibilityLabel(title)
        }
    }
}

struct ShowColor: View {
    let title: String
    @Binding var color: Slideshow.RGB
    var body: some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            ColorPicker("", selection: Binding(get: { Color(.sRGB, red: color.r, green: color.g, blue: color.b) }, set: { c in
                if let n = NSColor(c).usingColorSpace(.sRGB) { color = .init(n.redComponent, n.greenComponent, n.blueComponent) }
            }), supportsOpacity: false).labelsHidden().accessibilityLabel(title)
        }
    }
}

/// Photon's own templates and the user's. A click uses one.
struct ModuleTemplateBrowser<S: ModuleSettings>: View {
    let templates: [ModuleTemplate<S>]
    let isCurrent: (ModuleTemplate<S>) -> Bool
    let apply: (ModuleTemplate<S>) -> Void
    let new: () -> Void
    let update: (ModuleTemplate<S>) -> Void
    let delete: (ModuleTemplate<S>) -> Void

    var body: some View {
        PanelSection(title: "Template Browser", accessory: AnyView(Button(action: new) { Image(systemName: "plus") }.buttonStyle(.plain)
            .help("Save these settings as a template").accessibilityLabel("New Template"))) {
            Text("Photon Templates").font(.caption).foregroundStyle(.secondary)
            ForEach(S.builtIns) { row($0) }
            if !templates.isEmpty {
                Text("User Templates").font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                ForEach(templates) { t in
                    row(t).contextMenu {
                        Button("Update with Current Settings") { update(t) }
                        Button("Delete Template") { delete(t) }
                    }
                }
            }
        }
    }

    private func row(_ t: ModuleTemplate<S>) -> some View {
        Button { apply(t) } label: {
            Text(t.name).font(.callout).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(isCurrent(t) ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Which photos a slideshow or a print has: the toolbar's Use.
enum ModuleUse: String, CaseIterable {
    case all, selected, flagged
    var label: String { self == .all ? "All Filmstrip Photos" : self == .selected ? "Selected Photos" : "Flagged Photos" }
}

extension LibraryModel {
    /// Them, in the filmstrip's order.
    func items(_ use: ModuleUse) -> [PhotoItem] {
        switch use {
        case .all: visibleItems
        case .selected: visibleItems.filter { selection.contains($0.id) || $0.id == currentID }
        case .flagged: visibleItems.filter { metadata($0.id).flag == .pick }
        }
    }
}

enum ModulePanels {
    @MainActor static func askTemplateName() -> String? {
        let a = NSAlert(), f = NSTextField(string: "Untitled Template")
        a.messageText = "New Template"
        a.informativeText = "Template Name:"
        a.addButton(withTitle: "Create"); a.addButton(withTitle: "Cancel")
        f.frame = CGRect(x: 0, y: 0, width: 240, height: 24)
        a.accessoryView = f
        a.window.initialFirstResponder = f
        return a.runModal() == .alertFirstButtonReturn ? f.stringValue : nil
    }
}
