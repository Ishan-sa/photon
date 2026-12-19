import AppKit
import PhotonCore
import SwiftUI

// File ▸ Export ▸ Save for Web (Legacy)… (⌥⇧⌘S): the slices as separate images. Like
// Photoshop's Save Optimized As with "Images Only", the files go into an "images" folder in the
// chosen place, each named after its slice ("<document>_<number>" unless the slice has a name).

@MainActor enum SaveForWebDialog {
    static func present(_ doc: DocumentModel) {
        PSDialog.present { close in SaveForWebView(doc: doc, close: close) }
    }

    /// Renders the composite and writes the slices, off the main thread.
    static func run(_ doc: DocumentModel, which: SliceOps.Which, format: SliceOps.Format, quality: Int, to folder: URL) async -> Result<SliceOps.ExportResult, Error> {
        let document = doc.document, renderer = doc.renderer, name = doc.title
        let selected = SliceUI.shared.selection(doc)
        return await Task.detached(priority: .userInitiated) {
            do {
                let all = SliceOps.numbered(document)
                let slices: [NumberedSlice]
                switch which {
                case .all: slices = all
                case .allUser: slices = all.filter { !$0.isAuto }
                case .selected: slices = all.filter { $0.userID.map(selected.contains) ?? false }
                }
                let img = renderer.render(document, scale: 1)
                // Save for Web converts to sRGB (its "Convert to sRGB", on by default)
                guard let cg = renderer.cgImage(img, colorSpace: .sRGB) else { throw DocumentError.unreadable(folder, "the document couldn't be rendered") }
                return .success(try SliceOps.export(slices, of: cg, doc: document, documentName: name, format: format, quality: quality,
                                                    to: folder, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)))
            } catch { return .failure(error) }
        }.value
    }
}

/// The parts of Save for Web that apply to slices: the format and its quality, which slices,
/// then Save… (Photoshop's 2-Up/4-Up previews, GIF and PNG-8 aren't here).
struct SaveForWebView: View {
    @Bindable var doc: DocumentModel
    let close: () -> Void
    @AppStorage("ps.sfw.format") private var formatRaw = SliceOps.Format.jpeg.rawValue
    @AppStorage("ps.sfw.quality") private var quality = 60.0
    @State private var which: SliceOps.Which = .allUser
    @State private var running = false
    @State private var result: String?
    @State private var opening: (String, Double, SliceOps.Which)?

    private var format: SliceOps.Format { SliceOps.Format(rawValue: formatRaw) ?? .jpeg }
    private var userCount: Int { doc.document.slices.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save for Web (Legacy)").font(.headline)
            HStack {
                Picker("", selection: $formatRaw) { ForEach(SliceOps.Format.allCases, id: \.self) { Text($0.label).tag($0.rawValue) } }
                    .labelsHidden().frame(width: 110)
                if format == .jpeg {
                    Picker("", selection: Binding(get: { Self.qualityName(quality) }, set: { quality = Self.qualities[$0] ?? quality })) {
                        ForEach(["Low", "Medium", "High", "Very High", "Maximum"], id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden().frame(width: 100)
                    Text("Quality:")
                    TextField("", value: $quality, format: .number.precision(.fractionLength(0))).frame(width: 44)
                } else {
                    Text("Transparency kept").foregroundStyle(.secondary)
                }
            }
            HStack {
                Text("Slices:")
                Picker("", selection: $which) {
                    ForEach(SliceOps.Which.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().frame(width: 160)
            }
            Text(summary).font(.caption).foregroundStyle(.secondary)
            if let result { Text(result).font(.caption).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if running { ProgressView().controlSize(.small) }
                Spacer()
                PSCancelButton(cancel: close, reset: { if let o = opening { formatRaw = o.0; quality = o.1; which = o.2 } }).disabled(running)
                Button("Save…") { save() }.keyboardShortcut(.defaultAction).disabled(running || count == 0)
            }
        }
        .frame(width: 400)
        .onAppear {
            if opening == nil {
                if userCount == 0 { which = .all }
                if !SliceUI.shared.selection(doc).isEmpty { which = .selected }
                opening = (formatRaw, quality, which)
            }
        }
    }

    static let qualities: [String: Double] = ["Low": 10, "Medium": 30, "High": 60, "Very High": 80, "Maximum": 100]
    static func qualityName(_ q: Double) -> String {
        qualities.min { abs($0.value - q) < abs($1.value - q) }?.key ?? "High"
    }

    private var count: Int {
        let all = SliceOps.numbered(doc.document)
        switch which {
        case .all: return all.count
        case .allUser: return all.filter { !$0.isAuto }.count
        case .selected: return SliceUI.shared.selection(doc).count
        }
    }

    private var summary: String {
        "\(count) image\(count == 1 ? "" : "s"), into an “images” folder. No Image slices are skipped."
    }

    private func save() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Save"
        p.directoryURL = DocumentSession.shared.defaultDirectory(for: doc)
        guard p.runModal() == .OK, let url = p.url else { return }
        let folder = url.appendingPathComponent("images", isDirectory: true)
        running = true
        result = nil
        let q = Int(quality.rounded())
        Task {
            switch await SaveForWebDialog.run(doc, which: which, format: format, quality: q, to: folder) {
            case .success(let r):
                running = false
                result = "Saved \(r.files.count) image\(r.files.count == 1 ? "" : "s") to \(folder.path)."
                if r.files.isEmpty { result = "Nothing to save." } else { close() }
            case .failure(let e):
                running = false
                result = e.localizedDescription
            }
        }
    }
}
