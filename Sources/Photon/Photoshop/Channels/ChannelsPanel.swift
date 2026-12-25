import AppKit
import PhotonCore
import SwiftUI

// Photoshop's Channels panel (Window ▸ Channels). Click a row to select its channel, ⇧-click for
// several, ⌘-click to load it as a selection (⇧⌘ adds, ⌥⌘ subtracts, ⇧⌥⌘ intersects); the eyes show
// and hide on their own. An alpha channel's name takes a double-click to rename it, the rest of its
// row one for Channel Options. Along the bottom: load as selection, save the selection, new, delete.

struct DocChannelsPanel: View {
    @Bindable var session: DocumentSession
    var body: some View {
        PanelSection(title: "Channels", accessory: AnyView(ChannelsPanelMenu(session: session))) {
            if let doc = session.active {
                ChannelsPanelBody(doc: doc).id(ObjectIdentifier(doc))
            } else {
                Text("No document open.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The panel menu.
private struct ChannelsPanelMenu: View {
    let session: DocumentSession
    var body: some View {
        let doc = session.active
        Menu {
            PSMenuItem(id: "channel.new")
            PSMenuItem(id: "channel.duplicate")
            PSMenuItem(id: "channel.delete")
            Divider()
            PSMenuItem(id: "channel.newSpot")
            PSMenuItem(id: "channel.mergeSpot")
            Divider()
            PSMenuItem(id: "channel.options")
            Divider()
            PSMenuItem(id: "channel.split")
            PSMenuItem(id: "channel.merge")
            Divider()
            Button("Panel Options…") { ChannelsPanelOptions.present() }
        } label: { Image(systemName: "line.3.horizontal") }
            .environment(\.isMenuBar, false)
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Channels panel menu").accessibilityLabel("Channels panel menu")
            .disabled(doc == nil)
    }
}

private struct ChannelsPanelBody: View {
    @Bindable var doc: DocumentModel
    @State private var renaming: UUID?
    @State private var draft = ""
    @FocusState private var nameFocused: Bool
    @State private var pictures = DocumentChannels.Thumbnails()
    @State private var maskPicture: CGImage?
    @State private var quickPicture: CGImage?
    @AppStorage("channels.thumbnail") private var size = ChannelThumbSize.medium

    private struct Key: Equatable { var revision: Int; var layer: UUID?; var selection: Int; var quick: Bool }

    var body: some View {
        let rows = doc.channelRows
        VStack(spacing: 6) {
            ScrollView {
                LazyVStack(spacing: 0) { ForEach(rows, id: \.self) { row($0) } }
            }
            .frame(height: min(CGFloat(rows.count) * (rowHeight + 1), 330))
            .background(Color(white: 0.15))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            buttons
        }
        .task(id: Key(revision: doc.revision, layer: doc.activeLayerID, selection: doc.quickMask ? doc.selectionRevision : 0, quick: doc.quickMask)) { await refresh() }
    }

    private var rowHeight: CGFloat { max(26, CGFloat(size.rawValue) + 4) }

    private func refresh() async {
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }
        let d = doc.document, r = doc.renderer, edge = 2 * max(size.rawValue, 22)
        let mask = doc.activeLayer.flatMap { $0.mask == nil ? nil : $0.id }, quick = doc.quickMask, sel = doc.selection
        let k = CGFloat(edge) / CGFloat(max(d.canvas.width, d.canvas.height, 1))
        let out = await Task.detached(priority: .utility) { () -> (DocumentChannels.Thumbnails, CGImage?, CGImage?) in
            let s = DocumentSelection.rasterSize(canvas: d.size, maxEdge: CGFloat(edge))
            return (DocumentChannels.thumbnails(d, renderer: r, maxEdge: edge),
                    mask.flatMap { DocMaskEngine.greyMask($0, doc: d, renderer: r, scale: k) },
                    quick ? SelectionBitmap(DocumentSelection.image(sel, width: s.width, height: s.height, rasters: DocumentSelection.rasters(r.package)), width: s.width, height: s.height).cgImage : nil)
        }.value
        guard !Task.isCancelled else { return }
        (pictures, maskPicture, quickPicture) = out
    }

    private func picture(_ r: ChannelRow) -> CGImage? {
        switch r {
        case .composite: pictures.composite
        case .color(let c): ColorChannels.eachInk.firstIndex(of: c).flatMap { pictures.colors.indices.contains($0) ? pictures.colors[$0] : nil }
        case .layerMask: maskPicture
        case .quickMask: quickPicture
        case .alpha(let id): pictures.alphas[id]
        }
    }

    // MARK: Rows

    @ViewBuilder private func row(_ r: ChannelRow) -> some View {
        if case .alpha(let id) = r {
            plainRow(r)
                .draggable(id.uuidString)
                .dropDestination(for: String.self) { ids, _ in
                    guard let from = ids.first.flatMap(UUID.init), from != id, doc.document.alpha(from) != nil,
                          let at = doc.document.savedSelections.firstIndex(where: { $0.id == id }) else { return false }
                    doc.moveChannel(from, to: at)
                    return true
                }
        } else { plainRow(r) }
    }

    private func plainRow(_ r: ChannelRow) -> some View {
        let shown = doc.channelShown(r), selected = doc.channelSelected(r), name = doc.channelName(r)
        let alpha: UUID? = if case .alpha(let id) = r { id } else { nil }
        let temporary = switch r { case .layerMask, .quickMask: true; default: false }
        return HStack(spacing: 8) {
            Button { doc.toggleChannelEye(r) } label: {
                Image(systemName: "eye").font(.system(size: 10)).foregroundStyle(shown ? Color(white: 0.85) : .clear)
                    .frame(width: 24, height: rowHeight).background(Color.white.opacity(0.04)).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(shown ? "Hide" : "Show") \(name)")
            HStack(spacing: 8) {
                if size != .none { thumbnail(r) }
                if let alpha, renaming == alpha {
                    TextField("", text: $draft).textFieldStyle(.plain).font(.system(size: 12)).focused($nameFocused)
                        .onSubmit { rename(alpha) }
                        .onExitCommand { renaming = nil }
                        .onChange(of: nameFocused) { _, f in if !f { rename(alpha) } }
                } else {
                    Text(name).font(.system(size: 12)).italic(temporary).lineLimit(1)
                        .onTapGesture(count: 2) { if let alpha { startRename(alpha) } }
                        .simultaneousGesture(TapGesture().onEnded { click(r) })
                }
                Spacer(minLength: 4)
                if let k = doc.channelKey(r) { Text(k).font(.system(size: 11)).foregroundStyle(Color(white: 0.6)) }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { if let alpha { ChannelOptionsView.present(doc, .edit(alpha)) } }
            .simultaneousGesture(TapGesture().onEnded { click(r) })
        }
        .padding(.trailing, 8).frame(height: rowHeight)
        .foregroundStyle(Color(white: 0.9))
        .background(selected ? DocLayerRow.selection : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }
        .padding(.bottom, 1)
        .contextMenu { menu(r) }
        .help(help(r))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }

    private func thumbnail(_ r: ChannelRow) -> some View {
        let c = doc.document.canvas, s = CGFloat(size.rawValue), k = s / CGFloat(max(c.width, c.height, 1))
        return ZStack {
            Color(white: 0.3)
            if let i = picture(r) { Image(decorative: i, scale: 1).resizable().interpolation(.medium) }
        }
        .frame(width: max(4, CGFloat(c.width) * k), height: max(4, CGFloat(c.height) * k))
        .border(Color.black.opacity(0.6), width: 0.5)
        .frame(width: s, height: s)
    }

    @ViewBuilder private func menu(_ r: ChannelRow) -> some View {
        Button("Duplicate Channel…") { DuplicateChannelView.present(doc, r) }
        if case .alpha(let id) = r {
            Button("Delete Channel") { doc.deleteChannels([id]) }
            Divider()
            Button("Channel Options…") { ChannelOptionsView.present(doc, .edit(id)) }
        }
        Divider()
        Button("Load Channel as Selection") { doc.loadChannel(r) }.disabled(r == .quickMask)
    }

    private func help(_ r: ChannelRow) -> String {
        switch r {
        case .alpha: "Double-click the name to rename, the row for Channel Options. ⌘-click loads it as a selection."
        case .layerMask: "The active layer's mask. ⌘-click loads it as a selection."
        case .quickMask: "The selection, while Quick Mask is on."
        default: "⌘-click loads it as a selection. ⇧-click selects several."
        }
    }

    private func click(_ r: ChannelRow) {
        let m = LayerClick.modifiers
        // the name and its row both hear a click on the name
        guard LayerClick.consumed != LayerClick.stamp else { return }
        LayerClick.consume()
        if m.contains(.command) { doc.loadChannel(r, op: DocumentModel.selectionOp(m)) } else { doc.clickChannel(r, extend: m.contains(.shift)) }
    }

    private func startRename(_ id: UUID) { draft = doc.channelName(.alpha(id)); renaming = id; nameFocused = true }

    private func rename(_ id: UUID) {
        guard renaming == id else { return }
        renaming = nil
        if draft != doc.channelName(.alpha(id)) { doc.renameChannel(id, to: draft) }
    }

    // MARK: Buttons

    private var buttons: some View {
        HStack(spacing: 2) {
            button("circle.dashed", "Load channel as selection", doc.quickMask) { doc.loadSelectedChannels(op: DocumentModel.selectionOp(LayerClick.modifiers)) }
            button("circle.square", "Save selection as channel (⌥-click: with its options)", doc.selection == nil) {
                if LayerClick.modifiers.contains(.option) { ChannelOptionsView.present(doc, .fromSelection) } else { doc.saveSelectionAsChannel() }
            }
            Spacer(minLength: 0)
            button("plus.square", "Create new channel (⌥-click: with its options, ⌘-click: a spot channel; drop a channel here to duplicate it)", false) {
                if LayerClick.modifiers.contains(.command) { SpotChannelView.present(doc) } else if LayerClick.modifiers.contains(.option) { ChannelOptionsView.present(doc, .new) } else { doc.newChannel() }
            }
            .dropDestination(for: String.self) { ids, _ in dropped(ids) { doc.duplicateChannel(.alpha($0)) } }
            button("trash", "Delete current channel", !doc.canDeleteChannel) { doc.deleteSelectedChannels() }
                .dropDestination(for: String.self) { ids, _ in dropped(ids) { doc.deleteChannels([$0]) } }
        }
    }

    private func dropped(_ ids: [String], _ act: (UUID) -> Void) -> Bool {
        guard let id = ids.first.flatMap(UUID.init), doc.document.alpha(id) != nil else { return false }
        act(id)
        return true
    }

    private func button(_ symbol: String, _ help: String, _ off: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: symbol).font(.system(size: 12)).frame(width: 24, height: 20).contentShape(Rectangle()) }
            .buttonStyle(.borderless).disabled(off).help(help).accessibilityLabel(help)
    }
}
