import AppKit
import StudioCore
import SwiftUI

struct SettingsView: View {
    @AppStorage("mlsMaxKB") private var maxKB = 2000
    @State private var logo: NSImage?
    @State private var error: String?

    var body: some View {
        Form {
            LabeledContent("Watermark logo") {
                VStack(alignment: .leading, spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.3))
                        if let logo { Image(nsImage: logo).resizable().aspectRatio(contentMode: .fit).padding(10) }
                        else { Text("None").foregroundStyle(.secondary) }
                    }
                    .frame(width: 260, height: 56)
                    Button("Choose…", action: choose)
                    if let error { Text(error).foregroundStyle(.red).font(.caption) }
                }
            }
            LabeledContent("MLS max file size") {
                HStack {
                    TextField("", value: $maxKB, format: .number).frame(width: 70)
                    Text("KB")
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear(perform: reload)
    }

    private func reload() {
        logo = LogoStore.ensureInstalled().flatMap { NSImage(contentsOf: $0) }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.png, .tiff, .image]
        p.message = "Choose the watermark logo (a PNG with a transparent background works best)"
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try LogoStore.install(from: u); error = nil; reload() } catch { self.error = error.localizedDescription }
    }
}
