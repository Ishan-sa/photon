import AppKit
import PhotonCore
import SwiftUI

// Edit ▸ Search… (⌘F): type part of a command's, tool's or layer's name; Return runs or picks it.

@MainActor @Observable final class CommandSearchModel {
    enum Hit: Identifiable {
        case command(PSCommand), layer(DocLayer)
        var id: String { switch self { case .command(let c): c.id; case .layer(let l): l.id.uuidString } }
    }
    var query = "" { didSet { if query != oldValue { find() } } }
    private(set) var hits: [Hit] = []
    var picked = 0

    private func find() {
        picked = 0
        let q = query.trimmingCharacters(in: .whitespaces)
        let layers = q.isEmpty ? [] : (DocumentSession.shared.active?.document.allLayers.reversed() ?? []).filter { $0.name.localizedStandardContains(q) }.prefix(8)
        hits = CommandSearch.find(q).map(Hit.command) + layers.map(Hit.layer)
    }
    func move(_ d: Int) { if !hits.isEmpty { picked = min(max(picked + d, 0), hits.count - 1) } }

    static func isEnabled(_ h: Hit) -> Bool {
        guard case .command(let c) = h, c.area == .menus else { return true }
        return PSShortcutActions.isEnabled(c.id)
    }
    /// After the dialog has gone, so that a command may open its own.
    static func run(_ h: Hit) {
        switch h {
        case .layer(let l): DocumentSession.shared.active?.select([l.id])
        case .command(let c):
            if let t = c.tool.flatMap(PSTool.init(rawValue:)) {
                let s = DocumentSession.shared
                s.tool = t
                if let i = PSTool.groups.firstIndex(where: { $0.contains(t) }) { s.groupChoice[i] = t }
            } else { PSShortcutActions.perform(c.id) }
        }
    }
}

@MainActor enum CommandSearchDialog {
    private(set) static weak var model: CommandSearchModel?
    static func present() {
        let m = CommandSearchModel()
        if PSDialog.present({ close in CommandSearchView(model: m, close: close) }) { model = m }
    }
}

struct CommandSearchView: View {
    @Bindable var model: CommandSearchModel
    let close: () -> Void
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search commands, tools and layers", text: $model.query).textFieldStyle(.plain).font(.title3).focused($typing)
                    .onKeyPress(.downArrow) { model.move(1); return .handled }
                    .onKeyPress(.upArrow) { model.move(-1); return .handled }
                    .onSubmit { if model.hits.indices.contains(model.picked) { go(model.hits[model.picked]) } }
            }
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(model.hits.enumerated()), id: \.element.id) { i, h in row(h, i == model.picked).onTapGesture { go(h) } }
                        if model.hits.isEmpty, !model.query.isEmpty { Text("Nothing found.").foregroundStyle(.secondary).padding(8) }
                    }
                }
                .onChange(of: model.picked) { _, i in if model.hits.indices.contains(i) { scroll.scrollTo(model.hits[i].id) } }
            }
            .frame(height: 320)
            HStack { Spacer(); Button("Cancel") { close() }.keyboardShortcut(.cancelAction) }
        }
        .frame(width: 460)
        .onAppear { typing = true }
    }

    private func go(_ h: CommandSearchModel.Hit) {
        guard CommandSearchModel.isEnabled(h) else { return }
        close()
        DispatchQueue.main.async { CommandSearchModel.run(h) }
    }

    @ViewBuilder private func row(_ h: CommandSearchModel.Hit, _ on: Bool) -> some View {
        HStack {
            switch h {
            case .command(let c):
                Text(c.title)
                Spacer()
                Text(c.area == .tools ? "Tool" : c.path.joined(separator: " ▸ ")).foregroundStyle(.secondary).font(.caption)
                if let k = PSKeySettings.shared.map.keys(c.id).first { Text(k.description).foregroundStyle(.secondary).font(.caption) }
            case .layer(let l):
                Text(l.name).lineLimit(1)
                Spacer()
                Text("Layer").foregroundStyle(.secondary).font(.caption)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(on ? Color.accentColor.opacity(0.5) : .clear, in: .rect(cornerRadius: 5))
        .contentShape(.rect)
        .opacity(CommandSearchModel.isEnabled(h) ? 1 : 0.4)
    }
}
