import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// Filter ▸ <a plug-in> and Filter ▸ Plug-ins…: the list, turning on and off, installing and removing. What a
// plug-in is and how it runs is in PhotonCore/Plugins.

@MainActor @Observable final class PlugInUI {
    static let shared = PlugInUI()
    private(set) var installed: [PlugInLibrary.Installed] = []
    /// Image Units in macOS's folders, and Photoshop plug-ins, which can only be named.
    private(set) var units: [PlugInLibrary.FoundUnit] = []
    private(set) var photoshop: [ForeignPlugIn] = []
    /// The Image Unit whose program the person is asked about.
    var asking: PlugInLibrary.FoundUnit?
    /// Said in the dialog: what went wrong, or what was done.
    var message: (text: String, isError: Bool)?
    private(set) var busy = false
    /// The one Remove was asked about.
    var removing: PlugInLibrary.Installed?
    @ObservationIgnored private var active: NSObjectProtocol?

    private init() {
        if QuietRun.on { PlugInLibrary.current.stubUnits() }                  // an automated run starts nothing
        installed = PlugInLibrary.current.installed(); units = PlugInLibrary.current.units()
        // photon-cli may have changed them
        active = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
    }

    /// The Filter menu's.
    var usable: [PlugInManifest] { installed.filter(\.enabled).compactMap(\.manifest) + units.filter(\.enabled).flatMap(\.filters) }

    func reload(files: Bool = false) {
        if files { PlugInLibrary.current.refresh(); photoshop = PlugInLibrary.current.photoshopPlugIns() }
        let now = PlugInLibrary.current.installed(), found = PlugInLibrary.current.units()
        func state(_ l: [PlugInLibrary.FoundUnit]) -> [String] { l.map { "\($0.unit) \($0.enabled) \($0.changed) \($0.filters)" } }
        let same = state(found) == state(units)
        func key(_ l: [PlugInLibrary.Installed]) -> [String] { l.map { "\($0.id) \($0.package?.digest ?? $0.problem ?? "") \($0.enabled)" } }
        guard key(now) != key(installed) || !same else { return }
        installed = now; units = found
        // documents that use one are drawn again
        for d in DocumentSession.shared.documents where d.usesPlugIns { d.renderer.invalidate(); d.redraw() }
    }

    /// Off the main thread: turning one on compiles it.
    func work(_ what: @escaping @Sendable (PlugInLibrary) throws -> String?) async {
        guard !busy else { return }
        busy = true; message = nil
        let lib = PlugInLibrary.current
        let r = await Task.detached(priority: .userInitiated) { Result { try what(lib) } }.value
        busy = false
        reload(files: true)
        switch r {
        case .success(let s): message = s.map { ($0, false) }
        case .failure(let e): message = (e.localizedDescription, true)
        }
    }

    func turn(_ p: PlugInLibrary.Installed, on: Bool) async { let id = p.id; await work { lib in if on { try lib.enable(id) } else { try lib.disable(id) }; return nil } }

    func turn(unit u: PlugInLibrary.FoundUnit, on: Bool) async { let id = u.id; await work { lib in if on { try lib.enable(unit: id) } else { try lib.disable(unit: id) }; return nil } }

    func install(_ urls: [URL]) async {
        await work { lib in
            var said: [String] = []
            for u in urls {
                let o = try lib.install(from: u), n = o.plugIn.name, v = o.plugIn.manifest?.version ?? ""
                said.append(o.replaced == nil ? "“\(n)” \(v) is installed." : "“\(n)” was updated from \(o.replaced ?? "") to \(v).")
                if !o.plugIn.enabled { said[said.count - 1] += " Turn it on to use it." }
            }
            return said.joined(separator: " ")
        }
    }

    func remove(_ p: PlugInLibrary.Installed) async { let id = p.id, n = p.name; await work { try $0.remove(id); return "“\(n)” was removed." } }

    func chooseAndInstall() {
        guard !QuietRun.on else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = true; p.allowsMultipleSelection = true
        p.prompt = "Install"
        p.message = "Choose a plug-in's folder (the one with plugin.json in it)."
        guard p.runModal() == .OK else { return }
        let u = p.urls
        Task { await install(u) }
    }
}

extension DocumentModel {
    var usesPlugIns: Bool { document.allLayers.contains { $0.filters.contains { $0.kind == .plugIn } } }

    /// What to say when a document whose plug-ins can't all run is opened; nil when they can.
    var plugInNotice: String? {
        let gone = document.allLayers.flatMap(\.filters).filter { $0.kind == .plugIn && $0.plugInStatus != .ready }
        guard let f = gone.first else { return nil }
        let names = Set(gone.map(\.label)).sorted()
        if names.count == 1 { return f.plugInNotice }
        return "This document needs plug-ins that can't run now: \(names.joined(separator: ", ")). Its layers show their last result. See Filter ▸ Plug-ins…."
    }

    /// The filter for the version of its plug-in that's installed now (one History step).
    func updatePlugIn(_ layerID: UUID, at i: Int) {
        guard let f = document.layer(layerID)?.filters[safe: i], let id = f.plugIn?.identifier, let m = PlugInLibrary.current.find(id)?.manifest else { return }
        replaceSmartFilter(layerID, at: i, with: f.updated(to: m), label: "Update \(f.label)")
    }
}

extension Array {
    fileprivate subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// The bottom of the Filter menu.
struct PlugInMenuItems: View {
    let doc: DocumentModel?

    var body: some View {
        let list = PlugInUI.shared.usable
        let ok = doc?.canRunFilter(.plugIn) == true && SmartFilterDialog.current == nil
        ForEach(list, id: \.identifier) { m in
            // two with one name are told apart by who made them
            let twin = list.filter { $0.name == m.name }.count > 1
            Button(m.name + (twin ? " (\(m.author ?? m.identifier))" : "") + (m.settings.isEmpty ? "" : "…")) { SmartFilterDialog.open(.plugIn, in: doc, plugIn: m) }.disabled(!ok)
        }
        PSMenuItem(id: "filter.plugIns")
    }
}

/// In a plug-in filter's dialog, above its settings: why it can't run, and what can be done.
struct PlugInFilterNotice: View {
    @Bindable var state: SmartFilterDialogState

    var body: some View {
        if let n = state.filter.plugInNotice {
            VStack(alignment: .leading, spacing: 6) {
                Label(n, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if case .otherVersion(let v) = state.filter.plugInStatus, let id = state.filter.plugIn?.identifier, let m = PlugInLibrary.current.find(id)?.manifest {
                    Button("Update to \(v)") { state.filter = state.filter.updated(to: m) }.controlSize(.small)
                }
            }
        } else if let m = state.filter.plugIn.flatMap({ PlugInLibrary.current.find($0.identifier)?.manifest }), let d = m.description, !d.isEmpty {
            Text(d).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(4).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Filter ▸ Plug-ins…

@MainActor enum PlugInsDialog {
    static private(set) var panel: NSPanel?

    static func present() {
        PlugInUI.shared.message = nil
        PlugInUI.shared.reload(files: true)
        if let p = panel { p.orderFrontRegardless(); return }
        let p = QuietPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        p.title = "Plug-ins"
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.appearance = NSAppearance(named: .darkAqua)
        p.contentMinSize = NSSize(width: 460, height: 320)
        p.contentView = NSHostingView(rootView: PlugInsView(done: close).environment(\.colorScheme, .dark))
        if let v = (AppDelegate.targetScreen ?? NSApp.mainWindow?.screen ?? NSScreen.main)?.visibleFrame { p.setFrameOrigin(NSPoint(x: v.midX - 280, y: v.midY - 230)) }
        panel = p
        if QuietRun.on { p.orderFrontRegardless() } else { p.makeKeyAndOrderFront(nil) }
    }

    static func close() { panel?.close(); panel = nil }
}

struct PlugInsView: View {
    let done: () -> Void
    @State private var dropping = false
    private var ui: PlugInUI { .shared }

    var body: some View {
        @Bindable var ui = PlugInUI.shared
        VStack(alignment: .leading, spacing: 12) {
            Text("A Photon plug-in is a folder with a small filter or a color table in it. Photon checks it and runs it itself: it sees the layer it's used on and nothing else, no files and no network. New ones are off until you turn them on.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if ui.installed.isEmpty { Text("No plug-ins are installed.").font(.system(size: 12)).foregroundStyle(.secondary).padding(12) }
                    ForEach(ui.installed) { p in PlugInRow(p: p); Divider() }
                    header("Image Units", ui.units.isEmpty ? "None found. macOS keeps them in the Image Units folder of ~/Library/Graphics or /Library/Graphics."
                        : "Plug-ins for Core Image. Each is another maker's program, so Photon loads nothing of one until you turn it on, and then runs it apart from itself, without your files or the network.")
                    ForEach(ui.units) { u in ImageUnitRow(u: u); Divider() }
                    if !ui.photoshop.isEmpty {
                        header("Photoshop Plug-ins", "Photon can't run these. They are programs that only work inside Photoshop, through Adobe's own plug-in interface. If the maker of one has a standalone app, add it in Settings ▸ External Editing and use Photo ▸ Edit In.")
                        Text(ui.photoshop.map(\.name).joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(Color(white: 0.75)).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10).padding(.bottom, 10)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(white: 0.14)).clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(dropping ? Color.accentColor : Color(white: 0.08), lineWidth: dropping ? 2 : 1))
            .dropDestination(for: URL.self) { urls, _ in Task { await ui.install(urls) }; return true } isTargeted: { dropping = $0 }
            if let m = ui.message {
                Label(m.text, systemImage: m.isError ? "exclamationmark.triangle.fill" : "checkmark.circle").font(.system(size: 11)).foregroundStyle(m.isError ? Color.orange : Color(white: 0.8))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                Button("Install Plug-in…") { ui.chooseAndInstall() }.disabled(ui.busy).help("Choose a plug-in's folder, or drop it on the list. A newer version of one you have takes its place.")
                if ui.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(minWidth: 460, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        .background(Color(white: 0.2))
        .confirmationDialog(ui.removing.map { "Remove “\($0.name)”?" } ?? "", isPresented: Binding(get: { ui.removing != nil }, set: { if !$0 { ui.removing = nil } })) {
            Button("Remove", role: .destructive) { if let p = ui.removing { ui.removing = nil; Task { await ui.remove(p) } } }
            Button("Cancel", role: .cancel) { ui.removing = nil }
        } message: { Text("Photon's copy of it is deleted. Documents that use it keep showing its last result.") }
        .confirmationDialog(ui.asking.map { "Turn on “\($0.unit.name)”?" } ?? "", isPresented: Binding(get: { ui.asking != nil }, set: { if !$0 { ui.asking = nil } })) {
            Button("Turn On") { if let u = ui.asking { ui.asking = nil; Task { await ui.turn(unit: u, on: true) } } }
            Button("Cancel", role: .cancel) { ui.asking = nil }
        } message: { Text(PlugInsView.unitWarning) }
    }

    static let unitWarning = "An Image Unit is a program somebody else made, and turning it on runs it. Photon runs it in a separate process that can't write files, read your folders or use the network, but only turn on units from makers you trust."

    private func header(_ t: String, _ about: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(t).font(.system(size: 12, weight: .semibold))
            Text(about).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 8)
    }
}

private struct ImageUnitRow: View {
    let u: PlugInLibrary.FoundUnit
    private var ui: PlugInUI { .shared }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { u.enabled }, set: { on in if on { ui.asking = u } else { Task { await ui.turn(unit: u, on: false) } } })).toggleStyle(.checkbox).labelsHidden()
                .disabled(u.unit.problem != nil || ui.busy).help(u.enabled ? "On: its filters are in the Filter menu" : "Off: nothing of it is loaded")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(u.unit.name).font(.system(size: 12, weight: .medium))
                    Text("\(u.unit.version) · \(u.unit.filters.count == 1 ? "1 filter" : "\(u.unit.filters.count) filters")").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(u.enabled ? u.filters.map(\.name).joined(separator: ", ") : u.unit.filters.joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(Color(white: 0.75)).lineLimit(3)
                if let why = u.unit.problem { Text("Can't be used: \(why)").font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                if !u.left.isEmpty { Text("Not used: \(u.left.joined(separator: " "))").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if u.changed { Text("Its files have changed since it was turned on, so it's off.").font(.system(size: 11)).foregroundStyle(.orange) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }
}

private struct PlugInRow: View {
    let p: PlugInLibrary.Installed
    private var ui: PlugInUI { .shared }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { p.enabled }, set: { on in Task { await ui.turn(p, on: on) } })).toggleStyle(.checkbox).labelsHidden()
                .disabled(p.package == nil || ui.busy).help(p.enabled ? "On: it's in the Filter menu" : "Off: turn it on to use it")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.name).font(.system(size: 12, weight: .medium))
                    if let m = p.manifest { Text("\(m.version) · \(m.kind.label)").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                Text([p.manifest?.author, p.manifest?.license, p.id].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let d = p.manifest?.description, !d.isEmpty { Text(d).font(.system(size: 11)).foregroundStyle(Color(white: 0.75)).lineLimit(3) }
                if let why = p.problem { Text("Can't be used: \(why)").font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                if p.changed { Text("Its files have changed since it was turned on, so it's off.").font(.system(size: 11)).foregroundStyle(.orange) }
            }
            Spacer(minLength: 0)
            Button { ui.removing = p } label: { Image(systemName: "trash") }.buttonStyle(.borderless).disabled(ui.busy).help("Remove Plug-in")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }
}
