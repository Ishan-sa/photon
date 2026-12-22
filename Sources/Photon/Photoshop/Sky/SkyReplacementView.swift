import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

/// The stroke being painted, before the mask has caught up.
struct SkyStrokeOverlay: View {
    let points: [CGPoint]
    let width: CGFloat
    let adds: Bool
    var body: some View {
        Path { p in
            guard let f = points.first else { return }
            p.move(to: f)
            if points.count == 1 { p.addLine(to: CGPoint(x: f.x + 0.1, y: f.y)) } else { for q in points.dropFirst() { p.addLine(to: q) } }
        }
        .stroke((adds ? Color.blue : Color.red).opacity(0.28), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
}

/// The Sky Replacement dialog, laid out as Photoshop's: its tools down the left, then Sky, Shift
/// Edge, Fade Edge, Sky Adjustments, Foreground Adjustments, Output.
struct SkyReplacementView: View {
    @Bindable var model: SkyModel
    let finish: (Bool) -> Void
    @State private var picking = false
    @Bindable private var session = DocumentSession.shared

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 4) {
                tool(.move, "arrow.up.and.down.and.arrow.left.and.right", "Sky Move tool (V): drag the sky")
                tool(.brush, "paintbrush.pointed", "Sky Brush (B): paint sky in, ⌥ takes it away")
                tool(.hand, "hand.raised", "Hand tool (H)")
                tool(.zoom, "magnifyingglass", "Zoom tool (Z)")
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Sky:").frame(width: 86, alignment: .trailing)
                    Button { picking.toggle() } label: {
                        HStack(spacing: 6) {
                            SkyThumb(item: item, size: CGSize(width: 150, height: 60))
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        }
                    }
                    .buttonStyle(.plain).help(item?.name ?? "Choose a sky")
                    .popover(isPresented: $picking, arrowEdge: .trailing) { SkyPicker(selection: $model.settings.sky) }
                    Text(item?.name ?? "").foregroundStyle(.secondary).lineLimit(2)
                }
                status
                if model.tool == .brush { brush }
                VStack(spacing: 6) {
                    row("Shift Edge", $model.settings.shiftEdge, -100...100)
                    row("Fade Edge", $model.settings.fadeEdge, 0...100)
                }
                section("Sky Adjustments") {
                    row("Brightness", $model.settings.brightness, -100...100)
                    row("Temperature", $model.settings.temperature, -100...100)
                    row("Scale", $model.settings.scale, 10...400, "%", 100)
                    HStack { Color.clear.frame(width: 86, height: 1); Toggle("Flip", isOn: $model.settings.flip).toggleStyle(.checkbox); Spacer() }
                }
                section("Foreground Adjustments") {
                    HStack(spacing: 8) {
                        Text("Lighting Mode:").frame(width: 126, alignment: .trailing)
                        Picker("", selection: $model.settings.lightingMode) { ForEach(SkyLightingMode.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 130)
                        Spacer()
                    }
                    row("Lighting Adjustment", $model.settings.foregroundLighting, 0...100, "", 30, 126)
                    row("Edge Lighting", $model.settings.edgeLighting, 0...100, "", 25, 126)
                    row("Color Adjustment", $model.settings.colorAdjustment, 0...100, "", 35, 126)
                }
                section("Output") {
                    HStack(spacing: 8) {
                        Text("Output To:").frame(width: 126, alignment: .trailing)
                        Picker("", selection: $model.settings.output) { ForEach(SkyOutput.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().frame(width: 150)
                        Spacer()
                    }
                }
                HStack {
                    Toggle("Preview", isOn: $model.preview).toggleStyle(.checkbox)
                    Spacer()
                    PSCancelButton(cancel: { finish(false) }, reset: { model.reset() })
                    Button("OK") { finish(true) }.keyboardShortcut(.defaultAction)
                }
            }
            .frame(width: 380)
        }
    }

    private var item: SkyItem? { SkyLibrary.shared.find(model.settings.sky) }

    @ViewBuilder private var status: some View {
        if let e = model.error {
            Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        } else if let b = model.busy {
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(b).font(.caption).foregroundStyle(.secondary) }
        } else if let n = model.leftOut, model.strokes.isEmpty {
            Label(n, systemImage: "info.circle").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        } else if model.found == false, model.strokes.isEmpty {
            Label("No sky found. Paint it in with the Sky Brush.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
        }
    }

    private var brush: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Sky Brush:").frame(width: 86, alignment: .trailing)
                Picker("", selection: $model.brushAdds) { Text("Add").tag(true); Text("Remove").tag(false) }.pickerStyle(.segmented).labelsHidden().frame(width: 120)
                    .help("X swaps them; ⌥ does while you paint")
                Picker("", selection: $model.brushOverlay) { Text("Overlay").tag(true); Text("Normal").tag(false) }.labelsHidden().frame(width: 100)
                    .help("Overlay only changes what looks like the place the stroke starts; Normal changes everything under the brush")
                Button { model.undoStroke() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(model.strokes.isEmpty).help("Undo the last stroke (⌘Z)")
            }
            AdjustRow(title: "Size", value: $session.brushSize, range: 1...5000, unit: "px", reset: 60, labelWidth: 86, curved: true)
            AdjustRow(title: "Hardness", value: $session.brushHardness, range: 0...100, unit: "%", reset: 50, labelWidth: 86)
            AdjustRow(title: "Opacity", value: $session.brushOpacity, range: 1...100, unit: "%", reset: 100, labelWidth: 86)
        }
        .padding(8).background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
    }

    private func tool(_ t: SkyModel.Tool, _ symbol: String, _ help: String) -> some View {
        Button { model.tool = t } label: {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 28, height: 26)
                .background(model.tool == t ? PSLook.accent.opacity(0.55) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain).help(help)
    }

    private func row(_ t: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ unit: String = "", _ reset: Double = 0, _ label: CGFloat = 86) -> some View {
        AdjustRow(title: t, value: v, range: r, unit: unit, reset: reset, labelWidth: label)
    }

    private func section<V: View>(_ title: String, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(white: 0.75))
            content()
        }
    }
}

/// A sky's picture, drawn or read off the main thread.
struct SkyThumb: View {
    let item: SkyItem?
    let size: CGSize
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color.black.opacity(0.35))
            if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill) }
        }
        .frame(width: size.width, height: size.height).clipShape(RoundedRectangle(cornerRadius: 3))
        .task(id: item) {
            guard let item else { image = nil; return }
            image = await Task.detached(priority: .userInitiated) { SkyLibrary.shared.thumbnail(item) }.value
        }
    }
}

/// The Sky pop-up: folders of thumbnails, and the gear menu's Import Images… and Import Folder….
/// Pictures and folders can be dropped on it too.
struct SkyPicker: View {
    @Binding var selection: String
    @State private var folders: [SkyFolder] = []
    @State private var closed: Set<String> = []
    @State private var importing = false
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Skies").font(.headline)
                if importing { ProgressView().controlSize(.mini) }
                Spacer()
                Button { choose(folders: true) } label: { Label("Import Folder…", systemImage: "folder.badge.plus") }.controlSize(.small)
                    .help("Copies every picture in a folder of your own skies into the library")
                Menu {
                    Button("Import Images…") { choose(folders: false) }
                    Button("Import Folder…") { choose(folders: true) }
                    Divider()
                    Button("Show My Skies in Finder") { NSWorkspace.shared.activateFileViewerSelecting([SkyLibrary.shared.folder]) }.disabled(SkyLibrary.shared.mine.isEmpty)
                    Button("Remove Selected Sky") { remove() }.disabled(selection.hasPrefix("preset:"))
                } label: { Image(systemName: "gearshape") }
                .menuStyle(.borderlessButton).fixedSize()
            }
            .padding(10)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 6) }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(folders) { f in
                        Button { if closed.contains(f.id) { closed.remove(f.id) } else { closed.insert(f.id) } } label: {
                            HStack(spacing: 4) {
                                Image(systemName: closed.contains(f.id) ? "chevron.right" : "chevron.down").font(.system(size: 8, weight: .bold)).frame(width: 10)
                                Text(f.name).font(.system(size: 11, weight: .semibold))
                                Text("\(f.items.count)").font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if !closed.contains(f.id) {
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(112), spacing: 8), count: 3), alignment: .leading, spacing: 8) {
                                ForEach(f.items) { i in
                                    VStack(spacing: 2) {
                                        SkyThumb(item: i, size: CGSize(width: 112, height: 70))
                                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(selection == i.id ? PSLook.accent : .clear, lineWidth: 3))
                                        Text(i.name).font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
                                    }
                                    .frame(width: 112)
                                    .contentShape(Rectangle())
                                    .onTapGesture { selection = i.id }
                                }
                            }
                        }
                    }
                }
                .padding(10)
            }
        }
        .frame(width: 380, height: 420)
        .onAppear { folders = SkyLibrary.shared.folders }
        .dropDestination(for: URL.self) { urls, _ in add(urls); return !urls.isEmpty }
    }

    private func choose(folders dirs: Bool) {
        let p = NSOpenPanel()
        p.canChooseDirectories = dirs
        p.canChooseFiles = !dirs
        p.allowsMultipleSelection = true
        if !dirs { p.allowedContentTypes = [.image] }
        p.message = dirs ? "Choose a folder of sky photos" : "Choose sky photos"
        p.prompt = "Import"
        if p.runModal() == .OK { add(p.urls) }
    }

    private func add(_ urls: [URL]) {
        importing = true
        note = nil
        Task {
            let r = await Task.detached(priority: .userInitiated) { () -> Result<[SkyItem], Error> in
                do { return .success(try SkyLibrary.shared.add(urls)) } catch { return .failure(error) }
            }.value
            importing = false
            folders = SkyLibrary.shared.folders
            switch r {
            case .failure(let e): note = e.localizedDescription
            case .success(let items):
                note = items.isEmpty ? "Those skies are already here." : "Added \(items.count) sk\(items.count == 1 ? "y" : "ies")."
                if let f = items.first { selection = f.id }
            }
        }
    }

    private func remove() {
        guard let i = SkyLibrary.shared.find(selection), !i.isPreset else { return }
        do { try SkyLibrary.shared.remove(i) } catch { note = error.localizedDescription }
        selection = SkySettings().sky
        folders = SkyLibrary.shared.folders
    }
}
