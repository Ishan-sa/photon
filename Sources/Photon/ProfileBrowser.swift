import AppKit
import PhotonCore
import SwiftUI

/// Basic's Treatment switch, Profile menu and Amount, like the top of Lightroom's Basic panel.
/// The grid button opens the Profile Browser: every look rendered on this photo.
struct ProfileControls: View {
    @Bindable var model: LibraryModel
    @State private var browsing = false

    var body: some View {
        let light = model.edit.light
        let look = Profiles.look(light.profile.name)
        HStack {
            Text("Treatment").font(.callout)
            Spacer()
            Picker("", selection: Binding(get: { light.isMonochrome }, set: { mono in
                model.change { $0.light.setTreatment(monochrome: mono) }
            })) {
                Text("Color").tag(false)
                Text("Black & White").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).frame(width: 170)
        }
        HStack(spacing: 6) {
            Text("Profile").font(.callout)
            Spacer()
            Menu(look.name) {
                Section("Color") { ForEach(Profiles.colorLooks) { item($0, current: look) } }
                Section("Monochrome") { ForEach(Profiles.monochromeLooks) { item($0, current: look) } }
                Divider()
                Button("Browse…") { browsing = true }
            }
            .controlSize(.small).frame(width: 150)
            Button { browsing.toggle() } label: { Image(systemName: "square.grid.2x2") }
                .buttonStyle(.borderless).controlSize(.small).help("Profile Browser")
                .popover(isPresented: $browsing, arrowEdge: .leading) { ProfileBrowser(model: model) }
        }
        if !look.isIdentity {
            SliderRow(model: model, title: "Amount", key: \.light.profile.amount, range: 0...200, defaultValue: 100)
        }
    }

    @ViewBuilder private func item(_ l: ProfileLook, current: ProfileLook) -> some View {
        Button { model.change { $0.light.selectProfile(l.id) } } label: {
            if l.id == current.id { Label(l.name, systemImage: "checkmark") } else { Text(l.name) }
        }
    }
}

/// Lightroom's B&W Mix: how light or dark each colour turns in black & white. Shown in Basic
/// while the Treatment is Black & White.
struct BWMixControls: View {
    @Bindable var model: LibraryModel

    var body: some View {
        HStack {
            Text("B&W Mix").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Auto") { model.change { $0.light.treatment.mix = Profiles.autoMix } }
                .controlSize(.small).help("A starting mix: skin a little lighter, skies and foliage a little deeper")
            Button("Reset") { model.change { $0.light.treatment.mix = Treatment().mix } }
                .controlSize(.small)
        }
        ForEach(ColorBand.allCases) { band in
            SliderRow(model: model, title: band.label, key: \.light.treatment.mix[band.rawValue], range: -100...100, dot: band.swatch)
        }
    }
}

/// Every profile rendered small on the current photo; click one to use it.
struct ProfileBrowser: View {
    @Bindable var model: LibraryModel
    @State private var thumbs: [String: CGImage] = [:]

    nonisolated private static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])

    var body: some View {
        let current = model.edit.light.profile.name
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Profile Browser").font(.headline)
                Text("Photon's own looks. Each starts the photo from a different base before the Basic sliders; Amount sets how strong it is.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                group("Color", Profiles.colorLooks, current: current)
                group("Monochrome", Profiles.monochromeLooks, current: current)
            }
            .padding(14)
        }
        .frame(width: 400, height: 520)
        .task(id: renderKey) { await render() }
    }

    private func group(_ title: String, _ looks: [ProfileLook], current: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(looks) { look in
                    Button { model.change { $0.light.selectProfile(look.id) } } label: {
                        VStack(spacing: 4) {
                            ZStack {
                                Rectangle().fill(Color(white: 0.12))
                                if let cg = thumbs[look.id] {
                                    Image(decorative: cg, scale: 1).resizable().scaledToFill()
                                } else {
                                    ProgressView().controlSize(.small)
                                }
                            }
                            .frame(height: 78).clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5)
                                .stroke(look.id == current ? Color.accentColor : Color.white.opacity(0.08), lineWidth: look.id == current ? 2 : 1))
                            Text(look.name).font(.caption).lineLimit(1)
                                .foregroundStyle(look.id == current ? .primary : .secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(look.summary)
                }
            }
        }
    }

    /// Thumbnails depend on everything but the profile itself.
    private var renderKey: EditSettings? {
        guard model.current != nil else { return nil }
        var e = model.edit
        e.light.profile = ProfileSetting()
        e.light.treatment.monochrome = false
        return e
    }

    private func render() async {
        guard let item = model.current, var e = renderKey else { return }
        e.layers = []                 // the look of the base photo; layers can be slow (AI masks, fills)
        let edit = e
        let looks = Profiles.all
        let out: [String: CGImage] = await Task.detached(priority: .userInitiated) {
            guard let src = try? SourceImage(url: item.master, isRAW: item.isRAW) else { return [:] }
            var result: [String: CGImage] = [:]
            for look in looks {
                if Task.isCancelled { break }
                var s = edit
                s.light.selectProfile(look.id)            // exactly what a click will give
                var img = Pipeline.develop(src, s, maxDimension: 260)
                if !s.crop.isFull { img = Pipeline.applyCrop(img, s.crop) }
                if let cg = Self.context.createCGImage(img, from: img.extent, format: .RGBA8,
                                                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) {
                    result[look.id] = cg
                }
            }
            return result
        }.value
        if !Task.isCancelled { thumbs = out }
    }
}
