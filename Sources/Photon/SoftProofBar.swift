import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

/// Soft proofing controls, shown above the photo while proofing (View ▸ Soft Proofing, ⌥⌘P).
struct SoftProofBar: View {
    @Bindable var model: LibraryModel
    /// Printer profiles in the ColorSync folders, found once per bar.
    @State private var printers: [ICCProfileInfo] = []

    private var settings: SoftProofSettings { model.softProof ?? SoftProofSettings() }

    private func binding<T>(_ kp: WritableKeyPath<SoftProofSettings, T>) -> Binding<T> {
        Binding(get: { settings[keyPath: kp] }, set: { v in
            var s = settings
            s[keyPath: kp] = v
            model.softProof = s
        })
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "printer").foregroundStyle(.secondary)
            Text("Soft Proofing").font(.callout.weight(.medium)).fixedSize()
            Divider().frame(height: 16)

            HStack(spacing: 6) {
                Text("Profile").font(.caption).foregroundStyle(.secondary).fixedSize()
                profileMenu
            }
            if case .icc(let path) = settings.profile, !SoftProof.canLoad(path) {
                Text("Can't read this profile").font(.caption).foregroundStyle(.orange).lineLimit(1)
            }

            HStack(spacing: 6) {
                Text("Intent").font(.caption).foregroundStyle(.secondary).fixedSize()
                Picker("", selection: binding(\.intent)) {
                    ForEach(ProofIntent.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                .help("Perceptual eases out-of-gamut colours in, shifting nearby colours a little. Relative keeps in-gamut colours exact and clips the rest.")
            }

            Toggle("Simulate Paper & Ink", isOn: binding(\.simulatePaper))
                .toggleStyle(.checkbox).controlSize(.small)
                .disabled(!settings.profile.isICC)
                .help(settings.profile.isICC ? "Show the paper's white and the ink's black instead of the screen's"
                                             : "Paper and ink apply to printer (ICC) profiles")

            Toggle(isOn: binding(\.gamutWarning)) {
                HStack(spacing: 4) {
                    Text("Gamut Warning")
                    RoundedRectangle(cornerRadius: 2).fill(warningColor).frame(width: 10, height: 10)
                }
            }
            .toggleStyle(.checkbox).controlSize(.small)
            .help("Paint colours this profile can't reproduce")

            Spacer(minLength: 8)
            Button("Done") { model.softProof = nil }.controlSize(.small)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Color(white: 0.14))
        .task {
            let found = await Task.detached(priority: .utility) { SoftProof.outputProfiles() }.value
            printers = found
        }
    }

    private var warningColor: Color {
        let c = SoftProof.warningColor
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b)
    }

    private var profileMenu: some View {
        Menu {
            builtIn(.sRGB); builtIn(.displayP3); builtIn(.adobeRGB)
            if !printers.isEmpty {
                Divider()
                ForEach(printers) { p in
                    item(p.name, .icc(path: p.path))
                }
            }
            // a profile picked with Other… that isn't in the folders
            if case .icc(let path) = settings.profile, !printers.contains(where: { $0.path == path }) {
                Divider()
                item(settings.profile.label, settings.profile)
            }
            Divider()
            Button("Other…") { chooseProfile() }
        } label: {
            Text(currentName).lineLimit(1)
        }
        .menuStyle(.borderlessButton).controlSize(.small).fixedSize()
        .help("The profile to simulate: an export space or a printer/paper profile")
    }

    private var currentName: String {
        if case .icc(let path) = settings.profile, let p = printers.first(where: { $0.path == path }) { return p.name }
        return settings.profile.label
    }

    private func builtIn(_ p: ProofProfile) -> some View { item(p.label, p) }

    private func item(_ title: String, _ p: ProofProfile) -> some View {
        Button((settings.profile == p ? "✓ " : "") + title) { setProfile(p) }
    }

    private func setProfile(_ p: ProofProfile) {
        var s = settings
        s.profile = p
        if !p.isICC { s.simulatePaper = false }
        model.softProof = s
    }

    private func chooseProfile() {
        let panel = NSOpenPanel()
        panel.title = "Choose an ICC Profile"
        panel.allowedContentTypes = ["icc", "icm"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Library/ColorSync/Profiles")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard SoftProof.canLoad(url.path) else {
            let alert = NSAlert()
            alert.messageText = "Photon can't proof with this profile"
            alert.informativeText = "\(url.lastPathComponent) isn't an output profile ColorSync can convert to (abstract, device link and Lab profiles can't be proofed)."
            alert.runModal()
            return
        }
        setProfile(.icc(path: url.path))
    }
}
