import AppKit
import PhotonCore
import SwiftUI
import WebKit

private struct WebPageView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { let v = WebSession.shared.preview.view; v.removeFromSuperview(); return v }
    func updateNSView(_ v: WKWebView, context: Context) {}
}

/// The middle of the module: the gallery as a browser shows it.
struct WebCentre: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = WebSession.shared

    private struct Photo: Equatable { var id: URL; var edit: EditSettings }
    private struct Key: Equatable { var gallery: WebGallery; var photos: [Photo]; var reloads: Int }

    var body: some View {
        let list = s.photos(model)
        VStack(spacing: 0) {
            ZStack {
                Color(white: 0.2)
                WebPageView().opacity(s.problem == nil && !list.isEmpty ? 1 : 0)
                if let p = s.problem { Text(p).foregroundStyle(.secondary).padding(30) } else if list.isEmpty { Text("No photos").foregroundStyle(.secondary) }
            }
            .task(id: Key(gallery: s.gallery, photos: list.map { Photo(id: $0.item.id, edit: $0.settings) }, reloads: s.reloads)) {
                try? await Task.sleep(for: .milliseconds(s.preview.pages == 0 ? 0 : 250))               // a slider is still moving, or someone's typing
                guard !Task.isCancelled, !list.isEmpty else { return }
                await s.show(list)
            }
            HStack(spacing: 14) {
                Button { s.reloads += 1 } label: { Image(systemName: "arrow.clockwise").font(.system(size: 13)).frame(width: 18, height: 18).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("Reload the gallery (⌘R)").accessibilityLabel("Reload the gallery")
                Picker("Use:", selection: $s.use) { ForEach(ModuleUse.allCases, id: \.self) { Text($0.label).tag($0) } }.fixedSize().controlSize(.small)
                Spacer(minLength: 0)
                Text("\(s.gallery.style.label)  ·  \(list.count) photo\(list.count == 1 ? "" : "s")").font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 14).frame(height: 34).background(Color(white: 0.15))
        }
    }
}

struct WebDock: View {
    let side: DockSide
    let width: CGFloat
    @Bindable var model: LibraryModel
    @Bindable private var s = WebSession.shared

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if side == .left {
                        ModuleTemplateBrowser(templates: s.templates, isCurrent: { s.template == $0.name && WebSession.keeping(s.gallery, $0.settings) == s.gallery },
                                              apply: s.apply, new: { s.askTemplateName(model) }, update: { s.saveTemplate($0.name, model) }, delete: { s.deleteTemplate($0, model) })
                        CollectionsPanel(model: model)
                    } else {
                        WebLayoutPanel()
                        WebSitePanel()
                        WebColorPanel()
                        WebAppearancePanel()
                        WebImageInfoPanel()
                        WebOutputPanel(model: model)
                    }
                }
                .padding(10)
                .environment(\.panelWidth, max(0, width - 20))
            }
            Divider()
            Group {
                if side == .left {
                    Button("Preview in Browser…") { s.openInBrowser(model) }.help("Open the gallery in your browser (⌥⌘P)")
                } else {
                    Button("Export Gallery…") { s.export(model) }.help("Save the gallery as a folder to put on a website or send (⌘J)")
                }
            }
            .buttonStyle(.bordered).controlSize(.regular).lineLimit(1)
            .disabled(model.items(s.use).isEmpty)
            .frame(maxWidth: .infinity).padding(8)
        }
        .frame(width: width)
        .background(Color(white: 0.15))
    }
}

private struct WebLayoutPanel: View {
    @Bindable private var s = WebSession.shared
    var body: some View {
        PanelSection(title: "Layout Style") {
            Picker("Layout Style", selection: $s.gallery.style) { ForEach(WebGallery.Style.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.radioGroup).labelsHidden()
        }
    }
}

private struct WebSitePanel: View {
    @Bindable private var s = WebSession.shared
    var body: some View {
        PanelSection(title: "Site Info") {
            field("Site Title", $s.gallery.siteTitle)
            field("Collection Title", $s.gallery.collectionTitle)
            field("Collection Description", $s.gallery.collectionDescription, lines: 1...5)
            field("Contact Info", $s.gallery.contactInfo)
            field("Web or Mail Link", $s.gallery.link)
        }
    }
    private func field(_ n: String, _ t: Binding<String>, lines: ClosedRange<Int> = 1...1) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(n).font(.caption).foregroundStyle(.secondary)
            TextField("", text: t, axis: lines.upperBound > 1 ? .vertical : .horizontal).textFieldStyle(.roundedBorder).font(.callout).lineLimit(lines).accessibilityLabel(n)
        }
    }
}

private struct WebColorPanel: View {
    @Bindable private var s = WebSession.shared
    var body: some View {
        PanelSection(title: "Color Palette") {
            ShowColor(title: "Text", color: $s.gallery.text)
            ShowColor(title: "Background", color: $s.gallery.background)
            ShowColor(title: "Cells", color: $s.gallery.cell)
            if s.gallery.style == .classic { ShowColor(title: "Grid Lines", color: $s.gallery.line) }
        }
    }
}

private struct WebAppearancePanel: View {
    @Bindable private var s = WebSession.shared
    var body: some View {
        PanelSection(title: "Appearance") {
            ShowSlider(title: s.gallery.style == .track ? "Row Height" : "Thumbnail Size", value: $s.gallery.thumbnailSize, range: WebGallery.thumbnailSizes, normal: 240, suffix: "px")
            if s.gallery.style != .classic { ShowSlider(title: "Spacing", value: $s.gallery.gap, range: 0...100, normal: s.gallery.style == .grid ? 14 : 6, suffix: "px") }
            Toggle("Show Cell Numbers", isOn: $s.gallery.cellNumbers)
        }
    }
}

private struct WebImageInfoPanel: View {
    @Bindable private var s = WebSession.shared
    var body: some View {
        PanelSection(title: "Image Info") {
            words("Title", $s.gallery.title, $s.gallery.customTitle)
            words("Caption", $s.gallery.caption, $s.gallery.customCaption)
        }
    }
    @ViewBuilder private func words(_ n: String, _ v: Binding<Slideshow.Caption>, _ custom: Binding<String>) -> some View {
        Picker(n, selection: v) { ForEach(Slideshow.Caption.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
        if v.wrappedValue == .custom { TextField("Custom text", text: custom).textFieldStyle(.roundedBorder).font(.callout) }
    }
}

private struct WebOutputPanel: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = WebSession.shared
    var body: some View {
        PanelSection(title: "Output Settings") {
            ShowSlider(title: "Large Images", value: $s.gallery.largeSize, range: WebGallery.largeSizes, normal: 2048, suffix: "px")
            ShowSlider(title: "Quality", value: $s.gallery.quality, range: 1...100, normal: 85)
            Picker("Metadata", selection: $s.gallery.metadata) { ForEach(ExportMetadata.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
                .help("What each picture's file says. Where it was taken is never included.")
            Toggle("Watermarking", isOn: Binding(get: { s.gallery.watermark != nil }, set: { on in if on { s.chooseWatermark(model) } else { s.gallery.watermark = nil } }))
            if let w = s.gallery.watermark {
                HStack {
                    Picker("", selection: Binding(get: { w.corner }, set: { s.gallery.watermark?.corner = $0 })) { ForEach(WatermarkStyle.Corner.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden()
                    Button("Choose…") { s.chooseWatermark(model) }
                }
                .controlSize(.small)
                ShowSlider(title: "Size", value: Binding(get: { w.size * 100 }, set: { s.gallery.watermark?.size = $0 / 100 }), range: 2...50, normal: 12, suffix: "%")
                ShowSlider(title: "Opacity", value: Binding(get: { w.opacity * 100 }, set: { s.gallery.watermark?.opacity = $0 / 100 }), range: 10...100, normal: 100, suffix: "%")
            }
            Picker("Sharpening", selection: $s.gallery.sharpening) { ForEach(WebGallery.Sharpening.allCases, id: \.self) { Text($0.label).tag($0) } }.font(.callout)
        }
    }
}

/// Photos mode's Web menu.
struct WebMenu: Commands {
    let model: LibraryModel
    var body: some Commands {
        let s = WebSession.shared, here = model.module == .web
        CommandMenu("Web") {
            Button("Reload  (⌘R)") { s.reloads += 1 }.disabled(!here)
            Button("Preview in Browser…  (⌥⌘P)") { s.openInBrowser(model) }.disabled(!here)
            Divider()
            Button("New Template…") { s.askTemplateName(model) }.disabled(!here)
            Divider()
            Button("Export Web Photo Gallery…  (⌘J)") { s.export(model) }.disabled(!here)
        }
    }
}
