import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

/// Properties for a Color Lookup layer, as Photoshop lays it out: the 3DLUT File menu (Load 3D
/// LUT…, then the ones loaded before), Dither, and Data Order / Table Order for files written the
/// other way round. Photoshop's Abstract and Device Link profiles aren't here.
struct ColorLookupEditor: View {
    @Bindable var doc: DocumentModel
    let layer: DocLayer
    let lookup: ColorLookup

    var body: some View {
        let lut = ColorLookupRender.lut(lookup, package: doc.package)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("3DLUT File").font(.callout)
                Menu(lookup.assetID == nil ? "Load 3D LUT…" : lookup.name) {
                    Button("Load 3D LUT…") { ColorLookupActions.choose(for: layer.id, in: doc) }
                    let recent = ColorLUTLibrary.shared.entries
                    if !recent.isEmpty {
                        Divider()
                        ForEach(recent) { e in
                            Button((e.file == lookup.assetID ? "✓ " : "") + e.name) {
                                ColorLookupActions.load(ColorLUTLibrary.shared.url(e.file), name: e.name, for: layer.id, in: doc)
                            }
                        }
                    }
                }
                .controlSize(.small)
                .help("Load a .cube or .3dl file; it's kept inside the document")
            }
            if lookup.assetID != nil, lut == nil {
                Label("“\(lookup.name)” is missing from this document. Load it again.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if let lut {
                Text([lut.title.flatMap { $0 == lookup.name ? nil : $0 }, lut.sizeLabel].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Toggle("Dither", isOn: Binding(get: { lookup.dither }, set: { v in set { $0.dither = v } })).controlSize(.small)
                .help("Adds half a level of noise in 8-bit documents so smooth areas don't band")
            order("Data Order", lookup.dataOrder, "How each line of the file lists its colour") { v in set { $0.dataOrder = v } }
            order("Table Order", lookup.effectiveTableOrder, "Which colour is the outer loop of the file's table") { v in set { $0.tableOrder = v } }
            Text("Applied to the document's numbers in \(doc.document.canvas.colorSpace.profileName).")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func order(_ title: String, _ value: ColorLUTOrder, _ help: String, _ change: @escaping (ColorLUTOrder) -> Void) -> some View {
        HStack {
            Text(title).font(.callout).frame(width: 78, alignment: .leading)
            Picker("", selection: Binding(get: { value }, set: change)) {
                ForEach(ColorLUTOrder.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden().controlSize(.small)
        }
        .disabled(lookup.assetID == nil)
        .help(help)
    }

    private func set(_ body: (inout ColorLookup) -> Void) {
        var p = lookup
        body(&p)
        doc.updateLayer(layer.id, label: "Modify Color Lookup Layer") { $0.content = .adjustment(.colorLookup(p)) }
    }
}

@MainActor enum ColorLookupActions {
    /// Load 3D LUT…: a file chooser for `.cube` and `.3dl`.
    static func choose(for id: UUID, in doc: DocumentModel) {
        let p = NSOpenPanel()
        p.allowedContentTypes = ColorLUTFormat.allCases.compactMap { UTType(filenameExtension: $0.rawValue) }
        p.allowsMultipleSelection = false
        p.message = "Choose a 3D LUT (.cube or .3dl)"
        p.prompt = "Load"
        guard p.runModal() == .OK, let u = p.url else { return }
        load(u, for: id, in: doc)
    }

    /// Checks the file, keeps a copy in the document and puts it on the layer (one History step).
    @discardableResult
    static func load(_ url: URL, name: String? = nil, for id: UUID, in doc: DocumentModel) -> Bool {
        guard let l = doc.document.layer(id), case .adjustment(.colorLookup(let old)) = l.content else { return false }
        do {
            var p = try ColorLookup.load(url, into: doc.package)
            if let name { p.name = name }
            p.dither = old.dither
            doc.updateLayer(id, label: "Modify Color Lookup Layer") { $0.content = .adjustment(.colorLookup(p)) }
            if DocumentPackage.supportsLibraries { ColorLUTLibrary.shared.remember(p, from: doc.package) }
            return true
        } catch {
            DocumentSession.shared.alert = "Couldn't load “\(url.lastPathComponent)”. \(error.localizedDescription)"
            return false
        }
    }
}

extension DocumentPackage {
    /// The harness never writes into the user's own LUT and sky libraries (unless a scratch folder
    /// is named for them).
    static var supportsLibraries: Bool {
        !CommandLine.arguments.contains("--harness") || ProcessInfo.processInfo.environment["PHOTON_LUTS_DIR"] != nil
    }
}
