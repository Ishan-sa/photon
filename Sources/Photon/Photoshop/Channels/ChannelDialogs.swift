import AppKit
import PhotonCore
import SwiftUI

// The Channels panel's dialogs: New Channel, Channel Options, Duplicate Channel, Panel Options, and
// an Image ▸ Adjustments command's settings for an alpha channel (which has no adjustment layers: the
// channel's own pixels change, as in Photoshop).

/// New Channel, Channel Options, and ⌥-click on Save Selection as Channel.
struct ChannelOptionsView: View {
    enum What { case new, fromSelection, edit(UUID) }

    static func present(_ doc: DocumentModel, _ what: What) {
        var name = Calculations.channelName(in: doc.document), o = AlphaOptions()
        if case .edit(let id) = what {
            guard let s = doc.document.alpha(id) else { return }
            if s.shown.isSpot { SpotChannelView.present(doc, s); return }
            name = s.name; o = s.shown
        }
        PSDialog.present { close in ChannelOptionsView(doc: doc, what: what, start: (name, o), name: name, options: o, close: close) }
    }

    let doc: DocumentModel
    let what: What
    let start: (String, AlphaOptions)
    @State var name: String
    @State var options: AlphaOptions
    let close: () -> Void

    private var title: String { if case .edit = what { "Channel Options" } else { "New Channel" } }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.headline)
                HStack { Text("Name:"); TextField("", text: $name).textFieldStyle(.roundedBorder).frame(width: 210) }
                GroupBox("Color Indicates:") {
                    Picker("", selection: $options.indicates) { ForEach(AlphaOptions.Indicates.allCases, id: \.self) { Text($0.label).tag($0) } }
                        .pickerStyle(.radioGroup).labelsHidden().padding(6).frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("Color") {
                    HStack(spacing: 14) {
                        FXColorWell(color: $options.color)
                        Text(options.isSpot ? "Solidity:" : "Opacity:")
                        TextField("", value: Binding(get: { (options.opacity * 100).rounded() }, set: { options.opacity = min(max($0, 0), 100) / 100 }), format: .number)
                            .textFieldStyle(.roundedBorder).frame(width: 48)
                        Text("%")
                    }
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(width: 270)
            VStack(spacing: 8) {
                Button("OK") { ok() }.keyboardShortcut(.defaultAction).frame(width: 80)
                PSCancelButton(cancel: close, reset: { name = start.0; options = start.1 }).frame(width: 80)
            }
        }
    }

    private func ok() {
        switch what {
        case .new: doc.newChannel(name: name, options: options)
        case .fromSelection: doc.saveSelectionAsChannel(name: name, options: options)
        case .edit(let id): doc.setChannelOptions(id, name: name, options: options)
        }
        close()
    }
}

/// New Spot Channel, and Channel Options on one (Photoshop's Spot Channel Options).
struct SpotChannelView: View {
    /// The ink offered next time: the last one used.
    private static var last = (color: RGB(1, 0, 0), solidity: 0.0)

    static func present(_ doc: DocumentModel, _ s: NamedSelection? = nil) {
        let name = s?.name ?? SpotChannels.name(in: doc.document), o = s?.shown ?? .spot(last.color, solidity: last.solidity)
        PSDialog.present { close in SpotChannelView(doc: doc, editing: s?.id, start: (name, o), name: name, options: o, close: close) }
    }

    let doc: DocumentModel
    let editing: UUID?
    let start: (String, AlphaOptions)
    @State var name: String
    @State var options: AlphaOptions
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text(editing == nil ? "New Spot Channel" : "Spot Channel Options").font(.headline)
                HStack { Text("Name:"); TextField("", text: $name).textFieldStyle(.roundedBorder).frame(width: 210) }
                GroupBox("Ink Characteristics") {
                    HStack(spacing: 14) {
                        Text("Color:")
                        FXColorWell(color: $options.color)
                        Text("Solidity:")
                        TextField("", value: Binding(get: { (options.opacity * 100).rounded() }, set: { options.opacity = min(max($0, 0), 100) / 100 }), format: .number)
                            .textFieldStyle(.roundedBorder).frame(width: 48)
                        Text("%")
                    }
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("Solidity only changes how the ink looks here: 0% lets the picture through, 100% covers it.").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 290)
            VStack(spacing: 8) {
                Button("OK") { ok() }.keyboardShortcut(.defaultAction).frame(width: 80)
                PSCancelButton(cancel: close, reset: { name = start.0; options = start.1 }).frame(width: 80)
            }
        }
    }

    private func ok() {
        if let editing { doc.setChannelOptions(editing, name: name, options: options) } else {
            Self.last = (options.color, options.opacity)
            doc.newSpotChannel(name: name, color: options.color, solidity: options.opacity)
        }
        close()
    }
}

/// Duplicate Channel: As, and Invert.
struct DuplicateChannelView: View {
    static func present(_ doc: DocumentModel, _ row: ChannelRow) {
        let name = DocumentChannels.copyName(of: doc.channelName(row), in: doc.document)
        PSDialog.present { close in DuplicateChannelView(doc: doc, row: row, start: name, name: name, close: close) }
    }

    let doc: DocumentModel
    let row: ChannelRow
    let start: String
    @State var name: String
    @State private var invert = false
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Duplicate Channel").font(.headline)
                Text("Duplicate: \(doc.channelName(row))")
                HStack { Text("As:"); TextField("", text: $name).textFieldStyle(.roundedBorder).frame(width: 210) }
                Toggle("Invert", isOn: $invert).toggleStyle(.checkbox)
            }
            VStack(spacing: 8) {
                Button("OK") { doc.duplicateChannel(row, name: name, invert: invert); close() }.keyboardShortcut(.defaultAction).frame(width: 80)
                PSCancelButton(cancel: close, reset: { name = start; invert = false }).frame(width: 80)
            }
        }
    }
}

/// The panel's thumbnail size.
enum ChannelThumbSize: Int, CaseIterable, Identifiable {
    case none = 0, small = 22, medium = 32, large = 52
    var id: Int { rawValue }
    var label: String { ["None", "Small", "Medium", "Large"][Self.allCases.firstIndex(of: self)!] }
}

struct ChannelsPanelOptions: View {
    static func present() { PSDialog.present { close in ChannelsPanelOptions(close: close) } }
    @AppStorage("channels.thumbnail") private var size = ChannelThumbSize.medium
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Channels Panel Options").font(.headline)
            Picker("Thumbnail Size:", selection: $size) { ForEach(ChannelThumbSize.allCases) { Text($0.label).tag($0) } }.pickerStyle(.radioGroup)
            HStack { Spacer(); Button("OK", action: close).keyboardShortcut(.defaultAction) }
        }
        .frame(width: 260)
    }
}

// MARK: - Image ▸ Adjustments on an alpha channel or a layer mask

@MainActor @Observable final class ChannelAdjustment {
    /// The open one.
    private(set) static var current: ChannelAdjustment?

    let doc: DocumentModel
    let kind: Adjustment.Kind
    let opening: Adjustment
    var adjustment: Adjustment { didSet { show() } }
    var preview = true { didSet { show() } }
    @ObservationIgnored private let base: PhotonDocument
    @ObservationIgnored private let close: () -> Void

    /// Levels, Curves… open their settings; Invert and the Auto commands change the channel at once.
    static func run(_ a: Adjustment, name: String?, on doc: DocumentModel) {
        if case .invert = a {
            let sel = doc.selection, pkg = doc.package
            doc.editAlphas("Invert") { try DocumentChannels.invert($0, selection: sel, in: &$1, package: pkg) }
            return
        }
        guard name == nil else { doc.adjustAlphas(a, label: name!); return }
        do {
            guard let base = try doc.greyDocument() else { return }
            PSDialog.present { close in
                let m = ChannelAdjustment(doc: doc, a, base: base, close: close)
                current = m
                return ChannelAdjustmentView(model: m)
            }
        } catch { DocumentSession.shared.alert = error.localizedDescription }
    }

    private init(doc: DocumentModel, _ a: Adjustment, base: PhotonDocument, close: @escaping () -> Void) {
        self.doc = doc; kind = a.kind; adjustment = a; opening = a; self.base = base; self.close = close
    }

    /// The first selected channel follows the settings (the others change with OK).
    private func show() {
        guard let id = doc.greyTargets.first else { return }
        guard preview else { ChannelPreview.shared.clear(); return }
        var d = base
        d.layers.append(DocLayer(.adjustment(adjustment), name: "Adjustment"))
        ChannelPreview.shared.show(.document(d, doc.renderer, selection: doc.selection), on: [id], in: doc)
    }

    func finish(_ ok: Bool) {
        Self.current = nil
        close()
        if ok { doc.adjustAlphas(adjustment, label: kind.label) } else { ChannelPreview.shared.clear() }
    }
}

struct ChannelAdjustmentView: View {
    @Bindable var model: ChannelAdjustment
    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Text(model.kind.label).font(.headline)
                Text("Channel: \(model.doc.greyTargetName)").foregroundStyle(.secondary)
                AdjustmentEditor(adjustment: $model.adjustment, gesture: EditGesture(begin: {}, end: {}), gray: true)
            }
            .frame(width: 280)
            VStack(alignment: .leading, spacing: 8) {
                Button("OK") { model.finish(true) }.keyboardShortcut(.defaultAction).frame(width: 80)
                PSCancelButton(cancel: { model.finish(false) }, reset: { model.adjustment = model.opening }).frame(width: 80)
                Toggle("Preview", isOn: $model.preview).toggleStyle(.checkbox)
            }
        }
    }
}

extension DocumentModel {
    /// Image ▸ Auto Tone on the selected alpha channels.
    func autoToneAlphas() {
        let sel = selection
        runOnAlphas("Auto Tone") { id, d, r in
            guard let a = DocumentChannels.autoTone(id, in: d, package: r.package) else { return }
            try DocumentChannels.adjust(a, on: id, selection: sel, in: &d, renderer: r)
        }
    }
}
