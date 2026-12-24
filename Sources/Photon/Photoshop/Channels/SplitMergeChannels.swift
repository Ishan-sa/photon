import AppKit
import PhotonCore
import SwiftUI

// The Channels panel menu's Split Channels and Merge Channels (ChannelDocuments.swift does the work).
// As in Photoshop, splitting closes the document and opens its channels, and merging closes the three
// (four for CMYK) and opens the picture. Photon asks first about anything that would be lost.

@MainActor enum SplitMergeChannels {
    /// What the last command is still doing (for the harness).
    private(set) static var lastTask: Task<Void, Never>?
    private static var session: DocumentSession { .shared }

    // MARK: Split

    static func canSplit(_ doc: DocumentModel?) -> Bool { doc.map { !$0.transformState.isActive && ChannelDocuments.canSplit($0.document) } ?? false }

    /// `close` asks to save changes; false: the document stays, and nothing opens.
    static func split(_ doc: DocumentModel, close: @escaping @MainActor (DocumentModel) -> Bool = { DocumentSession.shared.close($0) }) {
        guard canSplit(doc) else { NSSound.beep(); return }
        let d = doc.document, renderer = doc.renderer, names = ChannelDocuments.names(ChannelDocuments.parts(of: d), of: doc.title)
        ContentAwareUI.shared.busy = "Split Channels…"
        lastTask = Task {
            let r: Result<[Made], Error> = await Task.detached(priority: .userInitiated) {
                Result { try ChannelDocuments.split(d, renderer: renderer) { _ in try DocumentPackage.newUntitled() }.map { Made(doc: $0.doc, package: $0.package) } }
            }.value
            ContentAwareUI.shared.busy = nil
            switch r {
            case .failure(let e): session.alert = e.localizedDescription
            case .success(let made):
                guard close(doc) else {
                    for m in made { try? FileManager.default.removeItem(at: m.package.directory) }      // made a moment ago, never shown
                    return
                }
                let opened = zip(made, names).map { open($0, named: $1) }
                if let first = opened.first { session.activate(first) }
            }
        }
    }

    // MARK: Merge

    /// The open documents that can be channels together with `doc`.
    static func sources(_ doc: DocumentModel?) -> [DocumentModel] {
        guard let doc, ChannelDocuments.canMerge(doc.document) else { return [] }
        let c = doc.document.canvas
        return session.documents.filter {
            ChannelDocuments.canMerge($0.document) && $0.document.canvas.width == c.width && $0.document.canvas.height == c.height && !$0.transformState.isActive
        }
    }

    static func canMerge(_ doc: DocumentModel?) -> Bool { sources(doc).count >= 3 }

    /// Which document each channel starts as: the one named after it, else the next one not taken.
    static func guess(_ all: [DocumentModel], cmyk: Bool = false) -> [UUID] { guess(all, cmyk ? .cmyk : .rgb) }

    /// The modes greys can be merged into.
    enum Mode: Hashable {
        case rgb, cmyk, lab
        var name: String { switch self { case .rgb: "RGB"; case .cmyk: "CMYK"; case .lab: "Lab" } }
        var channels: [String] {
            switch self {
            case .rgb: ["Red", "Green", "Blue"]
            case .cmyk: ["Cyan", "Magenta", "Yellow", "Black"]
            case .lab: ["Lightness", "a", "b"]
            }
        }
    }

    static func guess(_ all: [DocumentModel], _ mode: Mode) -> [UUID] {
        var left = all
        let named = mode.channels.map { "_" + $0.lowercased() }.map { end in
            left.firstIndex { $0.title.lowercased().hasSuffix(end) }.map { left.remove(at: $0).id }
        }
        return named.map { $0 ?? (left.isEmpty ? all[0].id : left.removeFirst().id) }
    }

    static func present(_ doc: DocumentModel?) {
        let all = sources(doc)
        guard all.count >= 3 else { NSSound.beep(); return }
        func named(_ end: String) -> Bool { all.contains { $0.title.lowercased().hasSuffix(end) } }
        let mode: Mode = all.count >= 4 && named("_cyan") ? .cmyk : named("_lightness") ? .lab : .rgb, start = guess(all, mode)
        PSDialog.present { close in MergeChannelsView(all: all, mode: mode, picks: start, close: close) }
    }

    /// `docs`: red, green, blue; or cyan, magenta, yellow, black; or (`lab`) Lightness, a, b.
    static func merge(_ docs: [DocumentModel], lab: Bool = false, close: @escaping @MainActor (DocumentModel) -> Bool = { DocumentSession.shared.close($0) }) {
        guard docs.count == 3 || docs.count == 4 else { return }
        let s = docs.map { From(doc: $0.document, renderer: $0.renderer, name: $0.title) }
        ContentAwareUI.shared.busy = "Merge Channels…"
        lastTask = Task {
            let r: Result<Made, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    let p = try DocumentPackage.newUntitled()
                    do {
                        if s.count == 4 {
                            return Made(doc: try ChannelDocuments.merge(cyan: s[0].source, magenta: s[1].source, yellow: s[2].source, black: s[3].source, into: p), package: p)
                        }
                        if lab { return Made(doc: try ChannelDocuments.merge(lightness: s[0].source, a: s[1].source, b: s[2].source, into: p), package: p) }
                        return Made(doc: try ChannelDocuments.merge(red: s[0].source, green: s[1].source, blue: s[2].source, into: p), package: p)
                    } catch {
                        try? FileManager.default.removeItem(at: p.directory)
                        throw error
                    }
                }
            }.value
            ContentAwareUI.shared.busy = nil
            switch r {
            case .failure(let e): session.alert = e.localizedDescription
            case .success(let made):
                let new = open(made, named: DocumentFileState.shared.nextUntitledName())
                var closed: Set<UUID> = []
                for d in docs where closed.insert(d.id).inserted {
                    // an untitled one's pixels are all in the new document; anything more is asked about
                    if d.package.isUntitled, d.document.savedSelections.isEmpty, d.document.paths.isEmpty { session.closeWithoutAsking(d) } else { _ = close(d) }
                }
                session.activate(new)
            }
        }
    }

    private struct From: @unchecked Sendable { let doc: PhotonDocument, renderer: DocumentRenderer, name: String; var source: ChannelDocuments.Source { (doc, renderer, name) } }
    private struct Made: Sendable { let doc: PhotonDocument, package: DocumentPackage }

    private static func open(_ m: Made, named name: String) -> DocumentModel {
        DocumentFileState.shared.noteCreatedUntitled(m.package)
        let new = DocumentModel(document: m.doc, package: m.package, fileURL: nil)
        new.untitledName = name
        new.markDirty()
        session.add(new)
        DocumentFileState.shared.didOpen(new, session: session)
        return new
    }
}

/// Merge RGB (CMYK, Lab) Channels: which document is which channel. Photoshop asks for the mode in a
/// box before this one; here it is a menu on top.
struct MergeChannelsView: View {
    let all: [DocumentModel]
    @State var mode: SplitMergeChannels.Mode
    @State var picks: [UUID]
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Merge \(mode.name) Channels").font(.headline)
                HStack {
                    Text("Mode:").frame(width: 64, alignment: .trailing)
                    Picker("", selection: Binding(get: { mode }, set: { mode = $0; picks = SplitMergeChannels.guess(all, $0) })) {
                        Text("RGB Color").tag(SplitMergeChannels.Mode.rgb)
                        Text("CMYK Color").tag(SplitMergeChannels.Mode.cmyk).disabled(all.count < 4)
                        Text("Lab Color").tag(SplitMergeChannels.Mode.lab)
                    }
                    .labelsHidden().frame(width: 230).accessibilityLabel("Mode")
                }
                Text("Specify Channels:")
                ForEach(Array(mode.channels.map { $0 + ":" }.prefix(picks.count).enumerated()), id: \.offset) { i, name in
                    HStack {
                        Text(name).frame(width: 64, alignment: .trailing)
                        Picker("", selection: $picks[i]) { ForEach(all, id: \.id) { Text($0.title).tag($0.id) } }
                            .labelsHidden().frame(width: 230).accessibilityLabel(name)
                    }
                }
            }
            VStack(spacing: 8) {
                Button("OK") {
                    let docs = picks.compactMap { id in all.first { $0.id == id } }
                    close()
                    SplitMergeChannels.merge(docs, lab: mode == .lab)
                }
                .keyboardShortcut(.defaultAction).frame(width: 80)
                PSCancelButton(cancel: close, reset: { picks = SplitMergeChannels.guess(all, mode) }).frame(width: 80)
            }
        }
    }
}
