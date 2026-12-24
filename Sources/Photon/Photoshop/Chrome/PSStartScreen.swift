import AppKit
import PhotonCore
import SwiftUI

/// Photoshop mode with no document open: New, Open, quick presets and recent documents.
struct PSStartScreen: View {
    @Bindable var session: DocumentSession
    @State private var recents: [URL] = []

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(PSLook.line).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Welcome to \(PSLook.modeName) mode").font(.system(size: 26, weight: .semibold))
                        Text("Documents hold layers: photos, adjustments, fills and groups. Your photos and their edits in Photos are never changed.")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        sectionTitle("Start a new file fast")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 160), spacing: 12)], alignment: .leading, spacing: 12) {
                            ForEach(DocumentPreset.all) { p in presetTile(p) }
                            customTile
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        sectionTitle("Recent")
                        if recents.isEmpty {
                            Text("Documents you open or save show up here.").font(.system(size: 12)).foregroundStyle(.tertiary)
                                .padding(.vertical, 6)
                        } else {
                            VStack(spacing: 1) {
                                ForEach(recents, id: \.self) { url in recentRow(url) }
                            }
                            .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .padding(.horizontal, 36).padding(.vertical, 32)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(white: 0.095))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { recents = session.recentDocuments }
        .dropDestination(for: URL.self) { urls, _ in
            for u in urls { session.open(u) }
            return !urls.isEmpty
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 5).fill(PSLook.accent).frame(width: 26, height: 26)
                    .overlay(Image(systemName: "square.3.layers.3d").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white))
                Text("Photon").font(.system(size: 15, weight: .semibold))
            }
            .padding(.bottom, 14)
            Button { session.sheet = .newDocument } label: {
                Label("New file", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(PSLook.accent, in: RoundedRectangle(cornerRadius: 16))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain).help("New Document" + psKeyHint("file.new"))
            Button { session.presentOpenPanel() } label: {
                Label("Open", systemImage: "folder").frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).frame(height: 32)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.35), lineWidth: 1))
            }
            .buttonStyle(.plain).help("Open a document or a photo" + psKeyHint("file.open"))
            Spacer()
            Text("Drop a photo or a .photon document anywhere here to open it.")
                .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(18)
        .frame(width: 200)
        .frame(maxHeight: .infinity)
        .background(PSLook.deep)
    }

    private func sectionTitle(_ s: String) -> some View {
        Text(s).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
    }

    private func presetTile(_ p: DocumentPreset) -> some View {
        Button {
            session.newDocument(width: p.width, height: p.height, ppi: p.ppi, background: .white, color: .white, colorSpace: .sRGB)
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    let k = 64 / Double(max(p.width, p.height))
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.9))
                        .frame(width: Double(p.width) * k, height: Double(p.height) * k)
                }
                .frame(height: 70)
                VStack(spacing: 2) {
                    Text(p.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    Text(verbatim: "\(p.width) × \(p.height) px · \(Int(p.ppi)) ppi").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(PSTileStyle())
        .help("New \(p.name) document")
    }

    private var customTile: some View {
        Button { session.sheet = .newDocument } label: {
            VStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 24, weight: .light)).frame(height: 70)
                VStack(spacing: 2) {
                    Text("Custom…").font(.system(size: 11, weight: .medium))
                    Text("Any size and background").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(PSTileStyle())
    }

    private func recentRow(_ url: URL) -> some View {
        Button { session.open(url) } label: {
            HStack(spacing: 10) {
                PSRecentThumb(url: url).frame(width: 34, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(url.deletingPathExtension().lastPathComponent).font(.system(size: 12)).lineLimit(1)
                    Text(url.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                    Text(d, style: .date).font(.system(size: 10)).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10).frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(PSTileStyle())
        .contextMenu {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }
}

/// A recent document's preview.jpg, or a document icon.
private struct PSRecentThumb: View {
    let url: URL
    var body: some View {
        if let img = NSImage(contentsOf: DocumentPackage(directory: url).previewURL) {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: "doc.richtext").foregroundStyle(.secondary)
        }
    }
}

private struct PSTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(configuration.isPressed ? PSLook.accent : Color.clear, lineWidth: 1.5))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}
