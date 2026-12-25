import PhotonCore
import SwiftUI

/// The tool bar's layout (Edit ▸ Toolbar…): read when the app starts, after the dialog's OK, and when
/// photon-cli or photon-mcp changed the file.
@MainActor @Observable final class ToolBarSettings {
    static let shared = ToolBarSettings()

    private(set) var layout: ToolBarLayout
    /// The bar's groups, top to bottom, and the Extra Tools.
    private(set) var groups: [[PSTool]] = []
    private(set) var extras: [[PSTool]] = []
    @ObservationIgnored private var watcher: FolderWatcher?

    private init() {
        layout = ToolBarLayout.store().current().value
        read()
        watcher = FolderWatcher { [weak self] in self?.reload() }
        watcher?.watch([ToolBarLayout.store().folder])
    }

    private func read() {
        groups = layout.toolbar.map { $0.compactMap(PSTool.init) }.filter { !$0.isEmpty }
        extras = layout.extras.map { $0.compactMap(PSTool.init) }.filter { !$0.isEmpty }
    }

    func reload() {
        let l = ToolBarLayout.store().current().value
        if l != layout {
            layout = l
            read()
            DocumentSession.shared.groupChoice = [:]
        }
        watcher?.watch([ToolBarLayout.store().folder])
    }

    func shows(_ w: ToolBarWidget) -> Bool { layout.widgets.contains(w) }
    /// Its place in `groupChoice`; the Extra Tools are one group there, -1.
    func group(of t: PSTool) -> Int { groups.firstIndex { $0.contains(t) } ?? -1 }
    func isExtra(_ t: PSTool) -> Bool { extras.contains { $0.contains(t) } }
    /// Its letter picks it: not when it's an extra and those have theirs turned off.
    func answersToKey(_ t: PSTool) -> Bool { !(layout.disablesExtraShortcuts && isExtra(t)) }
    /// Every tool as laid out, the extras last.
    var order: [PSTool] { (groups + extras).flatMap { $0 } }
}

extension DocumentSession {
    /// The tool its group shows on the bar from now on.
    func remember(_ t: PSTool) { groupChoice[ToolBarSettings.shared.group(of: t)] = t }
}
