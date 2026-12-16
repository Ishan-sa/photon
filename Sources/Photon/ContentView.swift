import AppKit
import PhotonCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: LibraryModel
    @State private var monitors: [Any] = []

    var body: some View {
        Group {
            if model.folder == nil {
                EmptyState(model: model)
            } else {
                HStack(spacing: 0) {
                    ToolBar(model: model)
                    Divider()
                    VStack(spacing: 0) {
                        OptionsBar(model: model)
                        Divider()
                        PreviewArea(model: model)
                        Divider()
                        Filmstrip(model: model)
                    }
                    Divider()
                    EditPanel(model: model)
                }
            }
        }
        .preferredColorScheme(.dark)
        .navigationTitle(model.folder?.lastPathComponent ?? "Photon")
        .navigationSubtitle(model.current?.master.lastPathComponent ?? "")
        .toolbar {
            ToolbarItemGroup {
                Button { model.chooseFolder() } label: { Label("Open Folder", systemImage: "folder") }
                    .help("Open a folder of photos (⌘O)")
                Button { model.zoomed.toggle(); model.pan = .zero } label: {
                    Label("Zoom", systemImage: model.zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .help("Fit / 100% (Z or double-click)")
                .disabled(model.source == nil || model.mode != .normal)
                Toggle(isOn: $model.showOriginal) { Label("Before", systemImage: "rectangle.split.2x1") }
                    .help("Show the photo before your edits (or hold \\)")
                    .disabled(model.source == nil)
                Button { model.exportSheet = true } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .help("Export (⌘E)")
                    .disabled(model.items.isEmpty)
            }
        }
        .sheet(isPresented: $model.exportSheet) { ExportSheet(model: model) }
        .alert("Photon", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        } message: { Text(model.alert ?? "") }
        .onAppear(perform: installKeyMonitors)
        .onDisappear { monitors.forEach(NSEvent.removeMonitor); monitors = [] }
    }

    /// Single-key shortcuts: Photoshop tool keys, X/D paint colour, O mask overlay, [ ] brush size, \\ before/after, arrows, delete, return, esc.
    private func installKeyMonitors() {
        guard monitors.isEmpty else { return }
        let down = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            handleKey(e, down: true) ? nil : e
        }
        let up = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { e in
            handleKey(e, down: false) ? nil : e
        }
        monitors = [down as Any, up as Any].compactMap { $0 }
    }

    private func handleKey(_ e: NSEvent, down: Bool) -> Bool {
        if NSApp.keyWindow?.firstResponder is NSTextView { return false }      // typing in a field
        if model.exportSheet || NSApp.keyWindow?.attachedSheet != nil { return false }
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        guard mods.isEmpty, model.folder != nil else { return false }
        if e.keyCode == 42 {                      // backslash: hold for before
            model.showOriginal = down
            return true
        }
        guard down else { return false }
        switch e.keyCode {
        case 123: model.step(-1); return true     // ←
        case 124: model.step(1); return true      // →
        case 51, 117:                             // delete
            if model.mode == .guides, let i = model.selectedGuide, i < model.edit.guides.count {
                model.change { $0.guides.remove(at: i) }
                model.selectedGuide = nil
                return true
            }
            if model.selectedLayer != nil { model.deleteSelectedLayer(); return true }
            return false
        case 36, 76:                              // return / enter
            if model.mode != .normal { model.mode = .normal; return true }
            return false
        case 53:                                  // esc
            if model.mode != .normal { model.mode = .normal; model.selectedGuide = nil; return true }
            if model.zoomed { model.zoomed = false; return true }
            return false
        default: break
        }
        let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if let t = Tool.allCases.first(where: { $0.key.lowercased() == ch }) {
            model.tool = t
            return true
        }
        switch ch {
        case "x": model.paintReveals.toggle(); return true
        case "d": model.paintReveals = false; return true
        case "o": if model.selectedLayer?.mask != nil { model.showMaskOverlay.toggle() }; return true
        case "[": model.brushSize = max(2, model.brushSize / 1.2); return true
        case "]": model.brushSize = min(1500, model.brushSize * 1.2); return true
        case "f": model.zoomed.toggle(); model.pan = .zero; return true
        default: return false
        }
    }
}

private struct EmptyState: View {
    @Bindable var model: LibraryModel

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.stack").font(.system(size: 54, weight: .light)).foregroundStyle(.secondary)
            Text("Open a folder of photos to start").font(.title2)
            Button("Open Folder…") { model.chooseFolder() }.controlSize(.large).keyboardShortcut("o")
            if let last = UserDefaults.standard.string(forKey: "lastFolder"), FileManager.default.fileExists(atPath: last) {
                Button("Reopen “\(URL(fileURLWithPath: last).lastPathComponent)”") { model.open(URL(fileURLWithPath: last)) }
                    .buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.09, green: 0.09, blue: 0.1))
    }
}
