import PhotonCore
import SwiftUI

/// File ▸ Tethered Capture and File ▸ Auto Import.
struct TetherMenus: View {
    let model: LibraryModel
    @Bindable private var tether = TetherController.shared
    @Bindable private var auto = AutoImportController.shared

    var body: some View {
        Menu("Tethered Capture") {
            if tether.isOn {
                Button("Stop Tethered Capture") { tether.stop() }.disabled(tether.ending)
            } else {
                Button("Start Tethered Capture…") { tether.showSettings(model) }
            }
            Divider()
            Button(tether.barHidden ? "Show Tethered Capture Window" : "Hide Tethered Capture Window") { tether.barHidden.toggle() }
                .keyboardShortcut("t").disabled(!tether.isOn)
            Button("New Shot…") { tether.newShot() }.keyboardShortcut("t", modifiers: [.command, .shift]).disabled(!tether.isOn || !tether.options.segmentByShots)
            Button("Trigger Capture") { tether.trigger() }.keyboardShortcut(KeyEquivalent("\u{F70F}"), modifiers: []).disabled(!tether.canShoot)     // F12
        }
        Menu("Auto Import") {
            Toggle("Enable Auto Import", isOn: Binding(get: { auto.isOn }, set: { _ in auto.toggle(model) }))
            Button("Auto Import Settings…") { auto.showSettings(model) }
        }
    }
}
