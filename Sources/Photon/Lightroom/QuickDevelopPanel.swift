import AppKit
import PhotonCore
import SwiftUI

/// Lightroom's Quick Develop, on the right in the Library: arrows that move every selected photo from
/// where it is, one undo step a click. ⌥ turns Clarity into Sharpening and Vibrance into Saturation.
extension LibraryModel {
    /// A change to every selected photo that may depend on the photo.
    func quickDevelop(_ label: String, _ body: @escaping (PhotoItem, EditSettings) -> EditSettings) {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        changeEach(label: label) { id, e in byID[id].map { body($0, e) } ?? e }
    }

    func quickNudge(_ c: QuickDevelop.Control, by: Double) {
        let shown = c == .exposure ? String(format: "%+.2f", by) : String(format: "%+.0f", by)
        quickDevelop("\(c.label) \(shown)") { QuickDevelop.nudge($1, c, by: by) }
    }

    /// Auto Tone or Auto White Balance on every selected photo, each measured by itself in the background;
    /// they're all set in one step once the last is done.
    func quickAuto(tone: Bool) {
        let ids = selection.isEmpty ? Set([currentID].compactMap { $0 }) : selection
        let list = items.filter { ids.contains($0.id) }.map { ($0, settings(for: $0.id)) }
        guard !list.isEmpty, !quickAutoRunning else { return }
        quickAutoRunning = true
        let title = tone ? "Auto Tone" : "Auto White Balance"
        let a = ActivityCenter.shared.start("\(title), \(list.count) photo\(list.count == 1 ? "" : "s")"), flag = a.flag
        Task.detached(priority: .userInitiated) {
            var found: [URL: LightParams] = [:]
            for (n, (item, e)) in list.enumerated() where !flag.isSet {
                autoreleasepool {
                    if let src = try? SourceImage(url: item.master, isRAW: item.isRAW) {
                        found[item.id] = tone ? AutoTone.estimate(src, e) : AutoWhiteBalance.auto(src, light: e.light)
                    }
                }
                await MainActor.run { a.fraction = Double(n + 1) / Double(list.count); a.detail = "\(n + 1) of \(list.count)" }
            }
            let result = found
            await MainActor.run {
                ActivityCenter.shared.end(a)
                self.quickAutoRunning = false
                guard !flag.isSet else { return }
                self.changeEach(Set(result.keys), label: title) { id, e in
                    guard let l = result[id] else { return e }
                    if tone { return QuickDevelop.tone(e, from: l) }
                    var out = e; out.light.takeWhiteBalance(from: l); return out
                }
                let failed = list.count - result.count
                if failed > 0 { self.catalog.showToast("\(failed) photo\(failed == 1 ? "" : "s") couldn't be read") }
            }
        }
    }
}

struct QuickDevelopPanel: View {
    @Bindable var model: LibraryModel
    @AppStorage("quickDevelop.savedPresetOpen") private var presetOpen = true
    @AppStorage("quickDevelop.whiteBalanceOpen") private var wbOpen = true
    @AppStorage("quickDevelop.toneOpen") private var toneOpen = true

    var body: some View {
        let option = ModifierState.shared.option
        let light = model.edit.light, n = max(model.selection.count, 1), clips = model.isOnlyVideo
        PanelSection(title: "Quick Develop") {
            row("Saved Preset", open: $presetOpen) {
                Menu("Choose…") {
                    ForEach(PresetLibrary.shared.sections(), id: \.name) { s in
                        if !s.presets.isEmpty {
                            Menu(s.name) { ForEach(s.presets) { p in Button(p.name) { model.changeTargets(label: p.name) { p.apply(to: $0) } } } }
                        }
                    }
                }
            }
            if presetOpen {
                sub("Crop Ratio") {
                    Picker("", selection: Binding(get: { model.edit.crop.ratio }, set: { r in
                        model.quickDevelop("Crop Ratio") { item, e in
                            guard let s = model.photoInfo(item).pixelSize, s.width > 0, s.height > 0 else { return e }
                            return QuickDevelop.crop(e, r, sourceSize: s)
                        }
                    })) { ForEach(CropRatio.allCases, id: \.self) { Text($0.label).tag($0) } }
                }
                .disabled(clips).help(clips ? "Video can’t be cropped" : "")
                sub("Treatment") {
                    Picker("", selection: Binding(get: { light.isMonochrome }, set: { bw in
                        model.quickDevelop(bw ? "Black & White" : "Color") { _, e in
                            guard e.light.isMonochrome != bw else { return e }
                            var out = e; out.light.setTreatment(monochrome: bw); return out
                        }
                    })) { Text("Color").tag(false); Text("Black & White").tag(true) }
                }
            }
            Divider()
            row("White Balance", open: $wbOpen) {
                let raw = model.current?.isRAW == true
                Picker("", selection: Binding(get: { light.whiteBalanceMode(isRAW: raw) }, set: { m in
                    if m == .auto { model.quickAuto(tone: false) } else if m != .custom {
                        model.quickDevelop("White Balance: \(m.label)") { QuickDevelop.whiteBalance($1, m, isRAW: $0.isRAW) }
                    }
                })) { ForEach(WhiteBalanceMode.menu(isRAW: raw)) { Text($0.label).tag($0) } }
            }
            if wbOpen { arrows(.temperature); arrows(.tint) }
            Divider()
            row("Tone Control", open: $toneOpen) {
                Button("Auto") { model.quickAuto(tone: true) }.disabled(model.quickAutoRunning).help("Set the tone sliders of each selected photo by itself")
            }
            if toneOpen {
                ForEach([QuickDevelop.Control.exposure, .contrast, .highlights, .shadows, .whites, .blacks, option ? .sharpening : .clarity, option ? .saturation : .vibrance], id: \.self) { arrows($0) }
            }
            HStack {
                Text(n == 1 ? "1 photo" : "\(n) photos").font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button("Reset All") { model.changeTargets(label: "Reset") { _ in EditSettings() } }.controlSize(.small).help("Remove every edit from the selected photos")
            }
        }
    }

    private func row(_ title: String, open: Binding<Bool>, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 4) {
            Button { open.wrappedValue.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary).frame(width: 9)
                    Text(title).font(.callout)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Spacer(minLength: 4)
            control().labelsHidden().controlSize(.small).frame(maxWidth: 128, alignment: .trailing)
        }
    }

    private func sub(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary).padding(.leading, 13)
            Spacer(minLength: 4)
            control().labelsHidden().controlSize(.small).frame(maxWidth: 128, alignment: .trailing)
        }
    }

    private func arrows(_ c: QuickDevelop.Control) -> some View {
        HStack(spacing: 3) {
            Text(c.label).font(.caption).foregroundStyle(.secondary).padding(.leading, 13)
            Spacer(minLength: 4)
            arrow("chevron.left.2", c, -c.bigStep); arrow("chevron.left", c, -c.step)
            arrow("chevron.right", c, c.step); arrow("chevron.right.2", c, c.bigStep)
        }
        .disabled(model.edit.light.isMonochrome && (c == .vibrance || c == .saturation) || model.isOnlyVideo && [.highlights, .shadows, .clarity, .sharpening].contains(c))
    }

    private func arrow(_ symbol: String, _ c: QuickDevelop.Control, _ by: Double) -> some View {
        let what = c == .exposure ? (abs(by) == 1 ? "1 stop" : "1/3 stop") : "\(Int(abs(by)))"
        return Button { model.quickNudge(c, by: by) } label: {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold)).frame(width: 27, height: 17)
                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 3)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("\(c.label) \(by < 0 ? "down" : "up") \(what)").accessibilityLabel("\(c.label) \(by < 0 ? "down" : "up") \(what)")
    }
}
