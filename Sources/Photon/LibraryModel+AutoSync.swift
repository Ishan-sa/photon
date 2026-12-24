import AppKit
import PhotonCore
import SwiftUI

/// Lightroom's Auto Sync: with several photos selected and the Sync button's switch on, every Develop
/// change on the photo being edited is made on all of them, as one undo step. Only what changed goes
/// (`SettingsChange`). It starts off each time Photon opens.
extension LibraryModel {
    /// The other photos a change would go to now: the selected ones the filter shows. Empty unless Auto Sync is on.
    var autoSyncOthers: Set<URL> {
        guard autoSync, isolatedPhoto == nil, let cur = currentID, selection.count > 1, selection.contains(cur) else { return [] }
        return selection.subtracting([cur])
    }

    /// On, with photos to go to: what the banner and the orange frames show.
    var autoSyncActive: Bool { !autoSyncOthers.isEmpty }

    func toggleAutoSync() {
        if isChanging { endChange() }
        autoSync.toggle()
        let n = selection.count
        catalog.showToast(!autoSync ? "Auto Sync off" : n > 1 ? "Auto Sync on: changes go to all \(n) selected photos" : "Auto Sync on: select several photos to change them together", seconds: 2.5)
        if autoSync { readSelectionAhead() }
    }

    /// Reads the selected photos' settings a few at a time, so that the first change doesn't wait for 200 files.
    func readSelectionAhead() {
        let ids = Array(autoSyncOthers.filter { settingsIfRead($0) == nil })
        guard !ids.isEmpty else { return }
        Task { @MainActor [weak self] in
            for chunk in stride(from: 0, to: ids.count, by: 10) {
                guard let self, self.autoSyncActive else { return }
                for id in ids[chunk..<min(ids.count, chunk + 10)] where self.selection.contains(id) { _ = self.settings(for: id) }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    /// A click on a preset. With Auto Sync on, every selected photo gets the whole preset, also what this
    /// one already had.
    func applyPreset(_ p: Preset) {
        if autoSyncActive { changeTargets(label: p.name) { p.apply(to: $0) } }
        else { let id = currentID; change { e in e = p.apply(to: e); if let id, !PhotoScanner.isVideo(VirtualCopy.master(of: id)) { e = e.fitting(VirtualCopy.master(of: id)) } } }
    }
}

/// Over the photo while Auto Sync is on: it's easy to change many photos without meaning to.
struct AutoSyncBanner: View {
    let model: LibraryModel

    var body: some View {
        if model.autoSyncActive, model.module == .develop {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 11, weight: .bold))
                Text("Auto Sync: changes go to all \(model.selection.count) selected photos").font(.system(size: 12, weight: .semibold))
                Button("Turn Off") { model.toggleAutoSync() }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(.black.opacity(0.25), in: Capsule())
            }
            .foregroundStyle(.white)
            .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 5)
            .background(Color(red: 0.85, green: 0.42, blue: 0.05), in: Capsule())
            .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
            .padding(.top, 10)
        }
    }
}

/// The Sync button with Lightroom's switch on its left: off, Sync… (⌥: without the dialog); on, Auto Sync.
/// ⌘-click turns Auto Sync on, as in Lightroom.
struct SyncButton: View {
    @Bindable var model: LibraryModel
    let option: Bool

    var body: some View {
        HStack(spacing: 5) {
            Toggle("", isOn: Binding(get: { model.autoSync }, set: { if $0 != model.autoSync { model.toggleAutoSync() } }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(.orange)
                .help("Auto Sync: every change goes to all selected photos (⌥⇧⌘A)")
                .accessibilityLabel("Auto Sync")
            Button {
                if model.autoSync || NSEvent.modifierFlags.contains(.command) { model.toggleAutoSync() }
                else if option { model.syncToSelected() } else { model.settingsSheet = .sync }
            } label: {
                Text(model.autoSync ? "Auto Sync" : option ? "Sync" : "Sync…").frame(maxWidth: .infinity)
                    .foregroundStyle(model.autoSync ? Color.orange : Color.primary)
            }
            .help(model.autoSync ? "Auto Sync is on: every change goes to all \(model.selection.count) selected photos. Click to turn it off (⌥⇧⌘A)"
                                 : "Sync settings to the selected photos (⇧⌘S); ⌥-click syncs without the dialog (⌥⌘S); ⌘-click turns on Auto Sync")
        }
    }
}
