import PhotonCore
import SwiftUI

// File ▸ File Info…: what the document says about itself (PhotonCore's FileInfo.swift).

@MainActor @Observable final class FileInfoModel {
    enum Pane: String, CaseIterable { case basic = "Basic", origin = "Origin", iptc = "IPTC", camera = "Camera Data" }

    static weak var current: FileInfoModel?
    let doc: DocumentModel
    var info: FileInfo
    var pane = Pane.basic
    /// The keywords as they're typed; read when the dialog closes.
    var keywords: String
    @ObservationIgnored private(set) lazy var camera: [(String, String)] = Self.camera(of: doc.document.source)

    init(_ doc: DocumentModel) {
        self.doc = doc
        let i = doc.document.fileInfo ?? FileInfo()
        info = i
        keywords = i.keywords.joined(separator: "; ")
        Self.current = self
    }

    var result: FileInfo {
        var i = info
        i.keywords = keywords.split(whereSeparator: { ";,\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
        return i
    }

    func reset() { info = doc.document.fileInfo ?? FileInfo(); keywords = info.keywords.joined(separator: "; ") }

    func apply() {
        let i = result
        doc.change(label: "File Info") { $0.fileInfo = i.isEmpty ? nil : i }
    }

    /// The photo the document was made from, while it's still there.
    private static func camera(of path: String?) -> [(String, String)] {
        guard let path, FileManager.default.fileExists(atPath: path) else { return [] }
        let i = PhotoInfo.read(URL(fileURLWithPath: path))
        return [("File", i.fileName), ("Camera", i.camera), ("Lens", i.lens), ("Exposure", i.exposureLine), ("Focal Length", i.focalLength.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) mm" }),
                ("Date Taken", i.captureDate?.formatted(date: .long, time: .shortened)), ("Dimensions", i.pixelSize.map { "\(Int($0.width)) × \(Int($0.height)) px" })]
            .compactMap { n, v in v.map { (n, $0) } }
    }
}

struct FileInfoDialog: View {
    @Bindable var model: FileInfoModel
    let close: () -> Void

    static func present(_ doc: DocumentModel) {
        TypeEditor.shared.commit()
        let m = FileInfoModel(doc)
        PSDialog.present { close in FileInfoDialog(model: m, close: close) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.doc.title).font(.headline).lineLimit(1).truncationMode(.middle)
            Picker("", selection: $model.pane) { ForEach(FileInfoModel.Pane.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
            Group {
                switch model.pane {
                case .basic: basic
                case .origin: fields([.dateCreated, .headline, .sublocation, .city, .state, .country, .credit, .source, .instructions, .jobName])
                case .iptc: iptc
                case .camera: camera
                }
            }
            .frame(height: 372, alignment: .top)
            HStack {
                Spacer()
                PSCancelButton(cancel: close, reset: { model.reset() })
                Button("OK") { model.apply(); close() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 500)
    }

    private var basic: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
            row(.title); row(.author); row(.authorTitle)
            row(.description, lines: 3)
            GridRow {
                label("Rating")
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { n in
                        Button { model.info.rating = model.info.rating == n ? 0 : n } label: { Image(systemName: n <= model.info.rating ? "star.fill" : "star") }
                            .buttonStyle(.plain).accessibilityLabel("\(n) star\(n == 1 ? "" : "s")")
                    }
                }
            }
            row(.descriptionWriter)
            GridRow { label("Keywords"); TextField("Separated by semicolons or commas", text: $model.keywords, axis: .vertical).lineLimit(1...2) }
            GridRow {
                label("Copyright Status")
                Picker("", selection: $model.info.copyrightStatus) { ForEach(FileInfo.CopyrightStatus.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().fixedSize()
            }
            row(.copyrightNotice); row(.copyrightURL)
        }
    }

    private var iptc: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Creator's Contact Info").font(.caption).foregroundStyle(.secondary)
            fields([.address, .contactCity, .contactState, .postalCode, .contactCountry, .phone, .email, .website])
            Divider()
            fields([.usageTerms])
        }
    }

    @ViewBuilder private var camera: some View {
        if model.camera.isEmpty {
            Text("There's no camera data: the document wasn't made from a photo, or the photo has moved.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(model.camera, id: \.0) { n, v in GridRow { label(n); Text(v).textSelection(.enabled) } }
            }
        }
    }

    private func fields(_ f: [FileInfo.Field]) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) { ForEach(f, id: \.self) { row($0) } }
    }
    private func label(_ s: String) -> some View { Text(s + ":").foregroundStyle(.secondary).gridColumnAlignment(.trailing).frame(minWidth: 118, alignment: .trailing) }
    private func row(_ f: FileInfo.Field, lines: Int = 1) -> some View {
        GridRow {
            label(f.label)
            TextField("", text: Binding(get: { model.info[f] }, set: { model.info[f] = $0 }), axis: lines > 1 ? .vertical : .horizontal)
                .labelsHidden().lineLimit(lines...lines).accessibilityLabel(f.label)
        }
    }
}
