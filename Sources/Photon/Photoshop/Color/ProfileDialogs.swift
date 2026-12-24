import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// Owner: pixels & colour agent. Edit ▸ Assign Profile… and Edit ▸ Convert to Profile…, as
// Photoshop's dialogs. The work is DocumentColorProfile (PhotonCore); each is one History step.
// With Preview on, the dialog shows the result on the canvas while it is open (inside one
// gesture); Cancel puts the document back.

extension DocumentModel {
    /// Edit ▸ Convert to Profile as one History step.
    func convertToProfile(_ profile: DocColorSpace, intent: RenderingIntent = .relativeColorimetric,
                          blackPointCompensation: Bool = true, dither: Bool = true, flatten: Bool = false) {
        var d = document
        do {
            try DocumentColorProfile.convert(&d, to: profile, intent: intent, blackPointCompensation: blackPointCompensation,
                                             dither: dither, flatten: flatten, renderer: renderer)
        } catch { DocumentSession.shared.alert = error.localizedDescription; return }
        let result = d
        change(label: "Convert to Profile") { $0 = result }
        if flatten { selectedLayerIDs = document.layers.last.map { [$0.id] } ?? [] }
    }

    /// Image ▸ Mode ▸ 8 Bits/Channel / 16 Bits/Channel as one History step (named as the command).
    func setBitDepth(_ bits: Int) {
        guard bits != document.canvas.bitDepth else { return }
        var d = document
        do { try DocumentMode.setBitDepth(&d, to: bits, package: package) } catch {
            DocumentSession.shared.alert = error.localizedDescription; return
        }
        let result = d
        change(label: "\(bits) Bits/Channel") { $0 = result }
    }

    /// Image ▸ Mode ▸ Grayscale / RGB Color as one History step (named as the command).
    func setColorMode(gray: Bool, flatten: Bool = false) { setColorMode(to: gray ? .workingGray : .workingRGB, flatten: flatten) }

    /// The same for any mode, by its working space.
    func setColorMode(to space: DocColorSpace, flatten: Bool = false) {
        guard space.modeName != document.canvas.modeName else { return }
        var d = document
        do { try DocumentMode.setMode(&d, to: space, flatten: flatten, renderer: renderer) } catch {
            DocumentSession.shared.alert = error.localizedDescription; return
        }
        let result = d
        change(label: space.modeCommand) { $0 = result }
        let kept = selectedLayerIDs.filter { result.layer($0) != nil }
        if kept.count != selectedLayerIDs.count { selectedLayerIDs = kept.isEmpty ? result.layers.last.map { [$0.id] } ?? [] : kept }
    }

    /// Edit ▸ Assign Profile as one History step.
    func assignProfile(_ profile: DocColorSpace) {
        var d = document
        do { try DocumentColorProfile.assign(&d, to: profile, package: package) } catch {
            DocumentSession.shared.alert = error.localizedDescription; return
        }
        let result = d
        change(label: "Assign Profile") { $0 = result }
    }
}

@MainActor enum ProfileDialogs {
    struct ConvertValues: Equatable {
        var destination: DocColorSpace = .sRGB
        var intent: RenderingIntent = .relativeColorimetric
        var blackPoint = true
        var dither = true
        var flatten = false
        var preview = true
    }

    struct AssignValues: Equatable {
        enum Choice: Hashable { case dontManage, working, profile }
        var choice: Choice = .profile
        var profile: DocColorSpace
        var preview = true
        /// Don't Color Manage keeps the numbers as the working space's (a Photon document always has a profile).
        /// A document takes a profile of its own mode, so `profile` tells which working space.
        var working: DocColorSpace { profile.workingSibling }
        var resolved: DocColorSpace { choice == .profile ? profile : working }
    }

    static var closeCurrent: (() -> Void)?

    /// Edit ▸ Convert to Profile…
    static func presentConvert(_ doc: DocumentModel) {
        let start = doc.document
        // Photoshop opens on the working space of the document's mode
        let v = ConvertValues(destination: start.canvas.colorSpace.workingSibling)
        doc.beginGesture(label: "Convert to Profile")
        PSDialog.present { close in
            closeCurrent = { close(); closeCurrent = nil }
            return ConvertToProfileView(values: v, source: start.canvas.colorSpace,
                                        preview: { previewConvert($0, doc: doc, start: start) },
                                        finish: { ok, values in finishConvert(ok, values, doc: doc, start: start); closeCurrent?() })
        }
    }

    /// Edit ▸ Assign Profile…
    static func presentAssign(_ doc: DocumentModel) {
        let start = doc.document
        let v = AssignValues(choice: .profile, profile: start.canvas.colorSpace)
        doc.beginGesture(label: "Assign Profile")
        PSDialog.present { close in
            closeCurrent = { close(); closeCurrent = nil }
            return AssignProfileView(values: v,
                                     preview: { previewAssign($0, doc: doc, start: start) },
                                     finish: { ok, values in finishAssign(ok, values, doc: doc, start: start); closeCurrent?() })
        }
    }

    // MARK: Live preview and finishing

    static func previewConvert(_ v: ConvertValues, doc: DocumentModel, start: PhotonDocument) {
        var d = start
        if v.preview {
            try? DocumentColorProfile.convert(&d, to: v.destination, intent: v.intent, blackPointCompensation: v.blackPoint,
                                              dither: v.dither, flatten: v.flatten, renderer: doc.renderer)
        }
        let result = d
        doc.live { $0 = result }
    }

    static func finishConvert(_ ok: Bool, _ v: ConvertValues, doc: DocumentModel, start: PhotonDocument) {
        doc.live { $0 = start }
        doc.endGesture()
        guard ok else { return }
        doc.convertToProfile(v.destination, intent: v.intent, blackPointCompensation: v.blackPoint, dither: v.dither, flatten: v.flatten)
    }

    static func previewAssign(_ v: AssignValues, doc: DocumentModel, start: PhotonDocument) {
        var d = start
        if v.preview { try? DocumentColorProfile.assign(&d, to: v.resolved, package: doc.package) }
        let result = d
        doc.live { $0 = result }
    }

    static func finishAssign(_ ok: Bool, _ v: AssignValues, doc: DocumentModel, start: PhotonDocument) {
        doc.live { $0 = start }
        doc.endGesture()
        guard ok else { return }
        doc.assignProfile(v.resolved)
    }
}

/// The profile popup's entries, as Photoshop names them.
private struct ProfilePicker: View {
    @Binding var profile: DocColorSpace
    /// Only the profiles of `profile`'s mode (Assign Profile); Convert to Profile can change the mode.
    var sameMode = false
    /// Stands for Load CMYK… in the list.
    private static let load = DocColorSpace.cmyk("load")
    var body: some View {
        let gray = profile.isGray, cmyk = profile.isCMYK
        Picker("", selection: Binding(get: { profile }, set: { if $0 == Self.load { loadCMYK() } else { profile = $0 } })) {
            if !sameMode || profile.isRGB { ForEach(DocColorSpace.allCases, id: \.self) { Text($0.profileName).tag($0) } }
            if !sameMode { Divider() }
            if !sameMode || gray { ForEach(DocColorSpace.grays, id: \.self) { Text($0.profileName).tag($0) } }
            if !sameMode { Divider() }
            if !sameMode || cmyk {
                ForEach(DocColorSpace.cmyks, id: \.self) { Text($0.profileName).tag($0) }
                Divider()
                Text("Load CMYK…").tag(Self.load)
            }
            if !sameMode || profile.isLab {
                Divider()
                Text(DocColorSpace.lab.profileName).tag(DocColorSpace.lab)
            }
        }
        .labelsHidden().frame(width: 260, alignment: .leading)
    }
}

extension ProfilePicker {
    /// A CMYK profile from a file (a printer's), used and listed from now on.
    fileprivate func loadCMYK() {
        guard !CommandLine.arguments.contains("--harness") else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["icc", "icm"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose a CMYK profile"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let d = try? Data(contentsOf: url), let p = InkProfile.register(d) else {
            DocumentSession.shared.alert = "“\(url.lastPathComponent)” isn't a CMYK profile."
            return
        }
        profile = .cmyk(p.id)
    }
}

struct ConvertToProfileView: View {
    @State var values: ProfileDialogs.ConvertValues
    let source: DocColorSpace
    let preview: (ProfileDialogs.ConvertValues) -> Void
    let finish: (Bool, ProfileDialogs.ConvertValues) -> Void
    @State private var opening: ProfileDialogs.ConvertValues?

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Convert to Profile").font(.headline)
                GroupBox("Source Space") {
                    HStack { Text("Profile:"); Text(source.profileName) }.frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("Destination Space") {
                    HStack { Text("Profile:"); ProfilePicker(profile: $values.destination) }.frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("Conversion Options") {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                        GridRow {
                            Text("Engine:").gridColumnAlignment(.trailing)
                            Picker("", selection: .constant(0)) { Text("Apple CMM").tag(0) }
                                .labelsHidden().frame(width: 160, alignment: .leading)
                                .help("Photon converts with ColorSync (Apple's CMM)")
                        }
                        GridRow {
                            Text("Intent:")
                            Picker("", selection: $values.intent) {
                                ForEach(RenderingIntent.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            .labelsHidden().frame(width: 200, alignment: .leading)
                            .help("How colours the destination can't hold are fitted into it. CMYK profiles have a table for each intent. The RGB ones are matrix profiles: Perceptual and Saturation give Relative Colorimetric's result. Absolute Colorimetric keeps the source's white (sRGB and Adobe RGB are D65, ProPhoto D50), so converting between them tints the picture.")
                        }
                        GridRow {
                            Text("")
                            VStack(alignment: .leading, spacing: 6) {
                                Toggle("Use Black Point Compensation", isOn: $values.blackPoint).toggleStyle(.checkbox)
                                    .help("To or from CMYK: black goes to the darkest the inks reach, and the shadows with it. The RGB and grey profiles all have their black at 0, so it changes nothing between them")
                                Toggle("Use Dither", isOn: $values.dither).toggleStyle(.checkbox)
                                    .help("8 Bits/Channel documents: pixel layers are rewritten with dither so gradients don't band")
                                Toggle("Flatten Image to Preserve Appearance", isOn: $values.flatten).toggleStyle(.checkbox)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(width: 400)
            VStack(alignment: .leading, spacing: 8) {
                Button("OK") { finish(true, values) }.keyboardShortcut(.defaultAction).frame(width: 90)
                PSCancelButton(cancel: { finish(false, values) }, reset: { if let o = opening { values = o } }).frame(width: 90)
                Toggle("Preview", isOn: $values.preview).toggleStyle(.checkbox).padding(.top, 4)
            }
        }
        .onAppear { if opening == nil { opening = values }; preview(values) }
        .onChange(of: values) { _, v in preview(v) }
    }
}

struct AssignProfileView: View {
    @State var values: ProfileDialogs.AssignValues
    let preview: (ProfileDialogs.AssignValues) -> Void
    let finish: (Bool, ProfileDialogs.AssignValues) -> Void
    @State private var opening: ProfileDialogs.AssignValues?

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Assign Profile").font(.headline)
                GroupBox("Assign Profile:") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("", selection: $values.choice) {
                            Text("Don't Color Manage This Document").tag(ProfileDialogs.AssignValues.Choice.dontManage)
                            Text("Working \(values.profile.modeName): \(values.working.profileName)").tag(ProfileDialogs.AssignValues.Choice.working)
                            Text("Profile:").tag(ProfileDialogs.AssignValues.Choice.profile)
                        }
                        .pickerStyle(.radioGroup).labelsHidden()
                        HStack {
                            Spacer().frame(width: 18)
                            ProfilePicker(profile: $values.profile, sameMode: true).disabled(values.choice != .profile)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if values.choice == .dontManage {
                    Text("Photon documents always carry a profile: this keeps the numbers as \(values.working.label).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 380)
            VStack(alignment: .leading, spacing: 8) {
                Button("OK") { finish(true, values) }.keyboardShortcut(.defaultAction).frame(width: 90)
                PSCancelButton(cancel: { finish(false, values) }, reset: { if let o = opening { values = o } }).frame(width: 90)
                Toggle("Preview", isOn: $values.preview).toggleStyle(.checkbox).padding(.top, 4)
            }
        }
        .onAppear { if opening == nil { opening = values }; preview(values) }
        .onChange(of: values) { _, v in preview(v) }
    }
}

/// Image ▸ Mode ▸ Grayscale and RGB Color with Photoshop's questions: flatten first, when there are
/// adjustment layers to lose or change, then "Discard color information?".
@MainActor enum ColorModeCommand {
    /// The open question's answers, for the harness: true goes on, false doesn't flatten, nil cancels.
    static var answer: ((Bool?) -> Void)?

    static func run(_ doc: DocumentModel, gray: Bool) { run(doc, to: gray ? .workingGray : .workingRGB) }

    static func run(_ doc: DocumentModel, to space: DocColorSpace) {
        let c = doc.document.canvas
        guard space.modeName != c.modeName else { return }
        if c.isBitmap { if space.isGray { SpecialModeDialogs.presentGray(doc) } else { NSSound.beep() }; return }        // as Photoshop: by way of Grayscale
        if c.special != nil, !(c.isIndexed && space.isGray), !space.isCMYK { return doc.setColorMode(to: space) }        // its colours are few, or only a look
        let lost = DocumentMode.adjustments(in: doc.document, notIn: space).count
        guard lost > 0 || doc.document.allLayers.contains(where: { if case .adjustment = $0.content { return true }; return false }) else {
            return discard(doc, to: space, flatten: false)
        }
        ask(lost > 0 ? "Changing modes will discard \(lost) adjustment layer\(lost == 1 ? "" : "s") and can affect the appearance of layers. Flatten image before mode change?"
                     : "Changing modes can affect the appearance of layers. Flatten image before mode change?", yes: "Flatten", no: "Don't Flatten") { a in
            guard let a else { return }
            discard(doc, to: space, flatten: a)
        }
    }

    private static func discard(_ doc: DocumentModel, to space: DocColorSpace, flatten: Bool) {
        if space.isCMYK {
            ask("You are about to convert to CMYK using the “\(space.profileName)” profile. This may not be what you intend.",
                note: "To select a different profile, use\nEdit > Convert to Profile.", yes: "OK", no: nil) { a in
                if a == true { doc.setColorMode(to: space, flatten: flatten) }
            }
            return
        }
        guard space.isGray else { return doc.setColorMode(to: space, flatten: flatten) }
        ask("Discard color information?", note: "To control the conversion, use\nImage > Adjustments > Black & White.", yes: "Discard", no: nil) { a in
            if a == true { doc.setColorMode(gray: true, flatten: flatten) }
        }
    }

    static func ask(_ text: String, note: String = "", yes: String, no: String?, then: @escaping (Bool?) -> Void) {
        PSDialog.present { close in
            let done: (Bool?) -> Void = { a in answer = nil; close(); then(a) }
            answer = done
            return ColorModeQuestion(text: text, note: note, yes: yes, no: no, answer: done)
        }
    }
}

struct ColorModeQuestion: View {
    let text: String, note: String, yes: String, no: String?
    let answer: (Bool?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text).font(.headline).fixedSize(horizontal: false, vertical: true)
            if !note.isEmpty { Text(note).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { answer(nil) }.keyboardShortcut(.cancelAction)
                if let no { Button(no) { answer(false) } }
                Button(yes) { answer(true) }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 380)
    }
}

/// Image ▸ Mode: Photoshop's list and the bit depths, the current ones checked. 32 Bits/Channel is listed but off: Photon has no 32-bit documents.
struct ImageModeMenu: View {
    let doc: DocumentModel?

    var body: some View {
        Menu("Mode") {
            special(.bitmap, "image.bitmap")
            mode(.workingGray).psKey("image.grayscale")
            special(.duotone, "image.duotone")
            special(.indexed, "image.indexed")
            mode(.workingRGB).psKey("image.rgbColor")
            mode(.workingCMYK).psKey("image.cmykColor")
            mode(.lab).psKey("image.labColor")
            special(.multichannel, "image.multichannel")
            Divider()
            ForEach([8, 16], id: \.self) { b in
                Toggle("\(b) Bits/Channel", isOn: Binding(get: { doc?.document.canvas.bitDepth == b },
                                                          set: { on in if on { doc?.setBitDepth(b) } }))
                    .psKey("image.bits\(b)")
                    .disabled(b == 16 && doc?.document.canvas.special != nil)
            }
            Toggle("32 Bits/Channel", isOn: .constant(false)).disabled(true)
            Divider()
            PSMenuItem(id: "image.colorTable")
        }
        .disabled(doc == nil)
    }

    private func mode(_ space: DocColorSpace) -> some View {
        Toggle(space.modeCommand, isOn: Binding(get: { doc?.document.canvas.modeName == space.modeName },
                                                set: { on in if on, let doc { ColorModeCommand.run(doc, to: space) } }))
            .disabled(doc?.document.canvas.isBitmap == true && !space.isGray)
    }

    /// Checked in its own mode, where Duotone… opens its options again.
    private func special(_ k: SpecialMode.Kind, _ id: String) -> some View {
        Toggle(PSCommandTable.command(id)?.title ?? k.command, isOn: Binding(get: { doc?.document.canvas.special?.kind == k }, set: { _ in PSShortcutActions.perform(id) }))
            .disabled(doc.map { !SpecialModes.available(k, for: $0.document.canvas) } ?? true).psKey(id)
    }
}
