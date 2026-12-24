import AppKit
import Observation
import PhotonCore
import SwiftUI

/// Whether ⌥ is held, for views that change with it (Lightroom's "Reset Tone" labels, Copy / Sync
/// buttons that skip their dialog).
@MainActor @Observable
final class ModifierState {
    static let shared = ModifierState()
    var option = false
    /// ⌘ and no other.
    var command = false
    @ObservationIgnored private var monitors: [Any] = []

    func install() {
        guard monitors.isEmpty else { return }
        let flags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { e in
            MainActor.assumeIsolated { ModifierState.shared.update(e.modifierFlags) }
            return e
        }
        // ⌥ let go in another app: the labels come back when Photon is active again
        let active = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ModifierState.shared.update(NSEvent.modifierFlags) }
        }
        let inactive = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ModifierState.shared.update([]) }
        }
        monitors = [flags as Any, active, inactive].compactMap { $0 }
    }

    private func update(_ f: NSEvent.ModifierFlags) {
        let on = f.contains(.option) && f.intersection([.command, .control]).isEmpty
        if on != option { option = on }
        let cmd = f.intersection([.option, .command, .control, .shift]) == .command
        if cmd != command { command = cmd }
    }
}

/// A group's label inside a Develop panel (Tone, Presence, Sharpening…). Holding ⌥ turns it into
/// Lightroom's "Reset <group>" button; a double-click on the label resets the group as well.
struct GroupLabel: View {
    @Bindable var model: LibraryModel
    let group: DevelopGroup
    /// The label shown without ⌥ (default: the group's name).
    var title: String?
    var font: Font = .caption.weight(.medium)
    var primary = false

    var body: some View {
        let state = ModifierState.shared
        Group {
            if state.option {
                Button(group.resetTitle, action: reset)
                    .buttonStyle(.link).font(font)
                    .disabled(group.isDefault(model.edit))
                    .opacity(group.isDefault(model.edit) ? 0.45 : 1)
            } else {
                Text(title ?? group.label).font(font).foregroundStyle(primary ? .primary : .secondary)
            }
        }
        .lineLimit(1)
        .resetsOnDoubleClick(reset)
        .help("Double-click, or hold ⌥ and click, to reset \(group.label)")
        .onAppear { state.install() }
    }

    private func reset() {
        guard !group.isDefault(model.edit) else { return }
        model.change(label: group.resetTitle) { group.reset(&$0) }
    }
}
