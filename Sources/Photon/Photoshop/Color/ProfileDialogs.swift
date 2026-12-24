import AppKit
import PhotonCore
import SwiftUI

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
        /// Don't Color Manage keeps the numbers as sRGB (a Photon document always has a profile).
        var resolved: DocColorSpace { choice == .profile ? profile : .sRGB }
    }

    static var closeCurrent: (() -> Void)?

    /// Edit ▸ Convert to Profile…
    static func presentConvert(_ doc: DocumentModel) {
        let start = doc.document
        let v = ConvertValues()          // Photoshop opens on the working RGB (sRGB)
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
    var body: some View {
        Picker("", selection: $profile) {
            ForEach(DocColorSpace.allCases, id: \.self) { Text($0.profileName).tag($0) }
        }
        .labelsHidden().frame(width: 260, alignment: .leading)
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
                            .help("These four profiles are matrix profiles: Perceptual and Saturation give Relative Colorimetric's result. Absolute Colorimetric keeps the source's white (sRGB and Adobe RGB are D65, ProPhoto D50), so converting between them tints the picture.")
                        }
                        GridRow {
                            Text("")
                            VStack(alignment: .leading, spacing: 6) {
                                Toggle("Use Black Point Compensation", isOn: $values.blackPoint).toggleStyle(.checkbox)
                                    .help("These profiles all have their black at 0, so it changes nothing between them")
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
                            Text("Working RGB: \(DocColorSpace.sRGB.profileName)").tag(ProfileDialogs.AssignValues.Choice.working)
                            Text("Profile:").tag(ProfileDialogs.AssignValues.Choice.profile)
                        }
                        .pickerStyle(.radioGroup).labelsHidden()
                        HStack {
                            Spacer().frame(width: 18)
                            ProfilePicker(profile: $values.profile).disabled(values.choice != .profile)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if values.choice == .dontManage {
                    Text("Photon documents always carry a profile: this keeps the numbers as sRGB.")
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

/// Image ▸ Mode: Photoshop's list with the modes Photon has (RGB Color) and the bit depths, the
/// current ones checked. 32 Bits/Channel is listed but off: Photon has no 32-bit documents.
struct ImageModeMenu: View {
    let doc: DocumentModel?

    var body: some View {
        Menu("Mode") {
            Toggle("RGB Color", isOn: .constant(doc != nil)).disabled(doc == nil)
            Divider()
            ForEach([8, 16], id: \.self) { b in
                Toggle("\(b) Bits/Channel", isOn: Binding(get: { doc?.document.canvas.bitDepth == b },
                                                          set: { on in if on { doc?.setBitDepth(b) } }))
                    .psKey("image.bits\(b)")
            }
            Toggle("32 Bits/Channel", isOn: .constant(false)).disabled(true)
        }
        .disabled(doc == nil)
    }
}
