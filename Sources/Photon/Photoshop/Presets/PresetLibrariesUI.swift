import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// What the Preset Manager and Export/Import Presets share: a preset's picture, the file panels, and
// telling the panels that their library changed.

/// What a preset looks like in a list.
enum PresetPicture {
    case brush(BrushSettings), color(RGB), gradient(GradientFill), style(StylePreset), pattern(PatternFill), tile(CGImage), shape(VectorPath), symbol(String)

    /// The pictures of a set's presets of a kind, by id.
    static func all(_ k: PresetKind, in s: PresetSet) -> [String: PresetPicture] {
        let ids = s.items(k).map(\.id)
        func pair(_ p: [PresetPicture]) -> [String: PresetPicture] { Dictionary(zip(ids, p), uniquingKeysWith: { a, _ in a }) }
        switch k {
        case .brushes: return pair(s.brushes.all.map { .brush($0.brush) })
        case .swatches: return pair(s.swatches.all.map { .color($0.color) })
        case .gradients:
            let by = Dictionary(s.gradients.map { ($0.name, $0.gradient) }, uniquingKeysWith: { a, _ in a })
            return pair(s.items(k).map { .gradient(by[$0.name] ?? GradientFill()) })
        case .styles: return pair(s.styles.map { .style($0) })
        case .patterns: return pair(s.patterns.map { .tile($0.image) })
        case .shapes: return pair(s.shapes.map { .shape($0.path) })
        case .crops: return pair(s.crops.map { _ in .symbol("crop") })
        case .toning: return pair(s.toning.map { _ in .symbol("circle.lefthalf.filled") })
        case .actions: return pair(s.actions.map { _ in .symbol("play.rectangle") })
        case .tools:
            let names = Dictionary(PSTool.allCases.map { ($0.label, $0.symbol) }, uniquingKeysWith: { a, _ in a })
            return pair(s.items(k).map { .symbol($0.group.flatMap { names[$0] } ?? "wrench") })
        }
    }
}

struct PresetPictureView: View {
    let picture: PresetPicture?
    static let size = CGSize(width: 54, height: 22)

    var body: some View {
        Group {
            switch picture {
            case .brush(let b): BrushPicture(brush: b, width: Self.size.width, height: Self.size.height)
            case .color(let c): Rectangle().fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b)).border(Color.primary.opacity(0.25), width: 0.5).frame(width: 22, height: 18)
            case .gradient(let g): GradientChip(gradient: g, width: Self.size.width, height: 18)
            case .style(let p):
                if let i = StylesPanelModel.shared.thumbnail(p) { Image(decorative: i, scale: 2).resizable().aspectRatio(contentMode: .fit) }
            case .pattern(let p):
                if let i = PatternUI.shared.thumbnail(p, size: 22) { Image(nsImage: i).resizable().frame(width: 22, height: 22) }
            case .tile(let i): Image(decorative: i, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill).frame(width: 22, height: 22).clipped()
            case .shape(let p): ShapeThumb(path: p).frame(width: 26, height: 20)
            case .symbol(let s): Image(systemName: s).foregroundStyle(.secondary)
            case nil: Color.clear
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

@MainActor enum PresetPanels {
    /// The panels, menus and options bars read their libraries again.
    static func reload(_ kinds: [PresetKind] = PresetKind.allCases) {
        for k in kinds {
            switch k {
            case .brushes: BrushShelf.shared.reload()
            case .swatches: SwatchesPanelModel.shared.reload()
            case .gradients: GradientsPanelModel.shared.reload()
            case .styles: StylesPanelModel.shared.reload()
            case .patterns: PatternUI.shared.libraryChanged()
            case .crops: CropToolOptions.shared.reloadPresets()
            case .actions: ActionsModel.shared.reload()
            case .tools: ToolPresets.shared.reload()
            case .shapes, .toning: break                       // read when they're shown
            }
        }
    }

    private static var asks: Bool { !CommandLine.arguments.contains("--harness") }
    static func types(_ ext: [String]) -> [UTType] { ext.compactMap { UTType(filenameExtension: $0) } }

    static func open(_ message: String, _ ext: [String], folders: Bool = false) -> URL? {
        guard asks else { return nil }
        let p = NSOpenPanel()
        p.message = message
        p.allowedContentTypes = types(ext)
        p.canChooseDirectories = folders
        return p.runModal() == .OK ? p.url : nil
    }

    static func save(_ name: String, _ ext: [String]) -> URL? {
        guard asks else { return nil }
        let p = NSSavePanel()
        p.nameFieldStringValue = name
        p.allowedContentTypes = types(ext)
        p.showsContentTypes = ext.count > 1
        return p.runModal() == .OK ? p.url : nil
    }

    static func folder(_ message: String) -> URL? {
        guard asks else { return nil }
        let p = NSOpenPanel()
        p.message = message
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.prompt = "Export"
        return p.runModal() == .OK ? p.url : nil
    }
}
