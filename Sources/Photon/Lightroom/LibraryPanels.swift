import AppKit
import PhotonCore
import SwiftUI

/// The side panels in the Library module (⌥⌘1, G): the catalog and folder on the left; the
/// histogram, metadata and keywords of the selected photo on the right. Develop's docks come back
/// with D or ⌥⌘2.
struct LibraryDock: View {
    let side: DockSide
    let width: CGFloat
    @Bindable var model: LibraryModel

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 10) {
                if side == .left {
                    NavigatorPanel(model: model)
                    CatalogPanel(model: model)
                    FolderPanel(model: model)
                    CollectionsPanel(model: model)
                    PublishServicesPanel(model: model)
                } else {
                    PanelSection(title: "Histogram") { HistogramPanel(model: model) }
                    // Lightroom's order
                    if model.current != nil {
                        QuickDevelopPanel(model: model)
                        KeywordingPanel(model: model)
                    } else {
                        Text("No photo selected").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 40)
                    }
                    KeywordListPanel(model: model)
                    if let item = model.current { MetadataPanel(model: model, item: item) }
                }
            }
            .padding(10)
            .environment(\.panelWidth, max(0, width - 20))
        }
        .frame(width: width)
        .background(Color(white: 0.15))
    }
}

/// Lightroom's Catalog panel: All Photographs and the Quick Collection.
private struct CatalogPanel: View {
    @Bindable var model: LibraryModel

    var body: some View {
        let c = model.catalog
        PanelSection(title: "Catalog") {
            let inCollection = model.collections.active != nil
            row("All Photographs", count: inCollection ? model.collections.baseCount ?? model.items.count : model.items.count, symbol: "photo.on.rectangle",
                on: !c.showingQuickCollection && !inCollection) {
                if c.showingQuickCollection { model.toggleShowQuickCollection() }
                model.collections.leave(model: model)
            }
            row("Quick Collection +", count: model.quickCount, symbol: "circle.fill", on: c.showingQuickCollection) {
                if !c.showingQuickCollection { model.toggleShowQuickCollection() }
            }
            .help("B adds or removes the selected photos; ⌘B shows the Quick Collection")
        }
    }

    private func row(_ title: String, count: Int, symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
                Text(title).font(.callout)
                Spacer()
                Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(on ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The folder (or the photos) that are open, and what the filter keeps.
private struct FolderPanel: View {
    @Bindable var model: LibraryModel

    /// The deepest folder holding all of `folders`.
    private func commonParent(_ folders: [URL]) -> URL {
        var parts = folders[0].pathComponents
        for f in folders.dropFirst() {
            let p = f.pathComponents
            parts = Array(zip(parts, p).prefix { $0 == $1 }.map(\.0))
        }
        return parts.isEmpty ? URL(fileURLWithPath: "/") : URL(fileURLWithPath: NSString.path(withComponents: parts))
    }

    var body: some View {
        PanelSection(title: "Folders") {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").foregroundStyle(.secondary)
                Text(model.title).font(.callout).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(model.items.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            let folders = model.folders
            if folders.count > 1 {
                // photos opened one by one or imported can come from several folders
                Text("In \(folders.count) folders under \(commonParent(folders).path)").font(.caption).foregroundStyle(.tertiary).lineLimit(2).truncationMode(.head)
                    .help(folders.map(\.path).joined(separator: "\n"))
            } else if let f = folders.first ?? model.folder {
                Text(model.openedPhotos == nil ? f.deletingLastPathComponent().path : f.path).font(.caption).foregroundStyle(.tertiary).lineLimit(2).truncationMode(.head)
            }
            HStack {
                Button("Import…") { model.importPhotos() }.help("Import photos: pick which ones, add them where they are or copy them (⇧⌘I)")
                Button("Open Folder…") { model.chooseFolder() }.help("Every photo of a folder (⇧⌘O)")
            }
            .controlSize(.small)
            if model.catalog.isFiltering {
                Divider()
                Text("Filter: \(model.catalog.filter.summary)").font(.caption).foregroundStyle(.secondary)
                Text("\(model.visibleItems.count) of \(model.items.count) showing").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }
}

/// Lightroom's Metadata panel (the EXIF set): file, capture time, size, exposure, lens, camera, GPS,
/// and the rating, flag and label.
struct MetadataPanel: View {
    @Bindable var model: LibraryModel
    let item: PhotoItem

    var body: some View {
        let info = model.photoInfo(item)
        let m = model.metadata(item.id)
        PanelSection(title: "Metadata") {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                MetadataPresetRow(model: model, item: item)        // MetadataPresetMenus.swift
                line("File Name", info.fileName)
                let extras = model.sidecarFiles(item)
                if !extras.isEmpty { line("Sidecar Files", extras.joined(separator: ", ")) }
                if let c = item.copyLabel { line("Copy Name", c) }
                line("Folder", item.master.deletingLastPathComponent().lastPathComponent)
                TextRows(model: model, item: item)
                line("Rating", m.rating == 0 ? "–" : String(repeating: "★", count: m.rating))
                line("Flag", m.flag.label)
                line("Label", m.label == .none ? "–" : m.label.label)
                if let d = info.captureDate { line("Captured", d.formatted(date: .abbreviated, time: .shortened)) }
                if let s = info.pixelSize { line("Dimensions", "\(Int(s.width)) × \(Int(s.height))") }
                if let v = info.video, v.isPlayable {
                    line("Duration", VideoInfo.clock(v.duration))
                    line("Frame Rate", v.frameRateLabel)
                    if let c = v.codec { line("Video", c + (v.isHDR ? ", HDR" : "")) }
                    line("Audio", v.audio ?? "None")
                } else if let why = info.video?.problem { line("Video", why) }
                if let e = info.exposureLine { line("Exposure", e) }
                if let l = info.lensLine { line("Lens", l) }
                if let c = info.camera { line("Camera", c) }
                GPSRows(model: model, item: item)                  // Map/
            }
        }
    }

    private func line(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(v).font(.caption).lineLimit(2).textSelection(.enabled)
        }
    }
}

/// Title, Caption, Copyright and Creator, typed over what the photo's file says; an emptied one is taken away.
private struct TextRows: View {
    @Bindable var model: LibraryModel
    let item: PhotoItem

    var body: some View {
        let t = model.texts(item)
        ForEach(PhotoTexts.fields, id: \.name) { f in
            GridRow(alignment: .firstTextBaseline) {
                Text(f.name).font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                PhotoTextField(name: f.name, shown: t[keyPath: f.path] ?? "") { model.setTexts(item, f.path, $0) }.id(item.id)
            }
        }
    }
}

private struct PhotoTextField: View {
    let name: String, shown: String, save: (String) -> Void
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        TextField("None", text: $text, axis: .vertical).textFieldStyle(.plain).font(.caption).lineLimit(1...4)
            .focused($typing).accessibilityLabel(name)
            .onAppear { text = shown }
            .onChange(of: shown) { text = shown }
            .onSubmit { typing = false }
            .onChange(of: typing) { if !typing { done() } }
            .onDisappear { done() }                    // another photo while typing: it's this one's
    }

    private func done() { if text != shown { save(text) } }
}

extension LibraryModel {
    /// The texts Metadata shows for a photo: Photon's own, else its file's.
    func texts(_ item: PhotoItem) -> PhotoTexts { metadata(item.id).texts.over(photoInfo(item).texts) }

    /// One of a photo's texts typed in Metadata, as one step to undo.
    func setTexts(_ item: PhotoItem, _ path: WritableKeyPath<PhotoTexts, String?>, _ text: String) {
        var m = metadata(item.id)
        let file = photoInfo(item).texts[keyPath: path] ?? ""
        m.texts[keyPath: path] = text == file ? nil : text
        if let f = changeMarks([(item, m)], name: "Metadata") { alert = f }
    }
}

/// Lightroom's Keywording panel: the keywords of the selected photos, a field to add more (⌘K),
/// the folder's other keywords to click on, and the keyword set.
struct KeywordingPanel: View {
    @Bindable var model: LibraryModel
    @State private var text = ""

    var body: some View {
        let targets = model.libraryTargets
        let tags = common(targets)
        PanelSection(title: "Keywording") {
            if tags.isEmpty {
                Text(targets.count > 1 ? "No keywords shared by the \(targets.count) photos" : "No keywords").font(.caption).foregroundStyle(.secondary)
            } else {
                FlowTags(tags: tags) { k in
                    let edits = targets.map { (item: PhotoItem) -> (PhotoItem, LibraryMetadata) in
                        var m = model.metadata(item.id); m.keywords.removeAll { $0.caseInsensitiveCompare(k) == .orderedSame }; return (item, m)
                    }
                    if let f = model.changeMarks(edits, name: "Keywords") { model.alert = f }
                }
            }
            TextField(model.module == .map ? "Add keywords" : "Add keywords (⌘K)", text: $text)         // (⌘K locks Map's markers)
                .textFieldStyle(.roundedBorder).controlSize(.small)
                .onSubmit {
                    let k = model.keywords.take(text, model: model)
                    if !k.isEmpty { model.applyLibrary(.addKeywords(k)) }
                    text = ""
                }
            let others = suggestions(excluding: tags)
            if !others.isEmpty {
                Text("In this folder").font(.caption2).foregroundStyle(.tertiary)
                FlowTags(tags: Array(others.prefix(18)), removable: false) { k in model.applyLibrary(.addKeywords([k])) }
            }
            KeywordSetView(model: model)
        }
    }

    /// Keywords every target has.
    private func common(_ targets: [PhotoItem]) -> [String] {
        guard let first = targets.first else { return [] }
        let rest = targets.dropFirst().map { Set(model.metadata($0.id).keywords.map { $0.lowercased() }) }
        return model.metadata(first.id).keywords.filter { k in rest.allSatisfy { $0.contains(k.lowercased()) } }
    }

    private func suggestions(excluding: [String]) -> [String] {
        let have = Set(excluding.map { $0.lowercased() })
        var seen = Set<String>(), out: [String] = []
        for item in model.items {
            for k in model.metadata(item.id).keywords where !have.contains(k.lowercased()) && seen.insert(k.lowercased()).inserted { out.append(k) }
        }
        return out
    }
}

/// Keyword chips that wrap.
private struct FlowTags: View {
    let tags: [String]
    var removable = true
    let action: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(tags, id: \.self) { k in
                Button { action(k) } label: {
                    HStack(spacing: 3) {
                        Text(k).font(.caption)
                        if removable { Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(.secondary) }
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.white.opacity(removable ? 0.12 : 0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(removable ? "Remove “\(k)”" : "Add “\(k)”")
            }
        }
    }
}

/// Lays its children out in rows, wrapping at the width it's given.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            row = max(row, size.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
