import AppKit
import MapKit
import PhotonCore
import SwiftUI

/// The middle of the module: the Location Filter, the map with its pins, and the toolbar.
struct MapCentre: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = MapSession.shared

    var body: some View {
        VStack(spacing: 0) {
            if s.showsFilter { MapFilterBar(model: model) }
            MapStage(model: model)
                .overlay(alignment: .topLeading) { if s.showsInfo { MapInfo() } }
                .overlay(alignment: .topTrailing) { MapCard(model: model) }
            MapToolbar(model: model)
        }
        .task(id: model.items.map(\.id)) { s.reloadSaved(); s.readFiles(model) }
    }
}

private struct MapStage: View {
    let model: LibraryModel
    var body: some View { MapHost(model: model, points: MapSession.shared.placed(model)) }
}

private struct MapFilterBar: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = MapSession.shared
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("Location Filter:").font(.callout).foregroundStyle(.secondary)
            ForEach(MapSession.Filter.allCases, id: \.self) { f in
                Button { s.filter = f } label: { Text(f.label).font(.callout).foregroundStyle(s.filter == f ? .primary : .secondary).underline(s.filter == f).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help(f == .none ? "Every photo in the filmstrip" : "Dims the other photos in the filmstrip")
            }
            Spacer(minLength: 0)
            if s.searching { ProgressView().controlSize(.small) }
            TextField("Search Map", text: $text).textFieldStyle(.roundedBorder).controlSize(.small).frame(width: 210).focused($focused)
                .onSubmit { s.search(text, model) }
                .help("A place or coordinates, then Return. A place is looked up by Apple Maps; nothing is sent before Return. (⌘F)")
        }
        .lineLimit(1).padding(.horizontal, 14).frame(height: 34).background(Color(white: 0.15))
        .onChange(of: s.focusSearch) { focused = true }
    }
}

/// Map Info: where the middle of the map is.
private struct MapInfo: View {
    @Bindable private var s = MapSession.shared
    var body: some View {
        if let c = s.center {
            Text(c.text).font(.callout.monospacedDigit()).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 4).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                .padding(10).allowsHitTesting(false)
        }
    }
}

/// The photos of the pin clicked last, one at a time.
private struct MapCard: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = MapSession.shared

    var body: some View {
        if let id = model.currentID, let i = s.card.firstIndex(of: id), let it = model.items.first(where: { $0.id == id }) {
            VStack(spacing: 6) {
                ZStack {
                    Color(white: 0.1)
                    if let t = model.thumbnail(id) { Image(nsImage: t).resizable().aspectRatio(contentMode: .fit) }
                }
                .frame(width: 220, height: 150)
                .onTapGesture(count: 2) { model.goToLoupe() }
                .help("Double-click to open it in Loupe")
                Text(it.master.lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
                if let l = s.location(it, model) { Text(l.text).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                HStack(spacing: 10) {
                    step("chevron.left", "Previous photo here", i - 1)
                    Text("\(i + 1) of \(s.card.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    step("chevron.right", "Next photo here", i + 1)
                }
            }
            .frame(width: 220).padding(8)
            .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 8)).shadow(radius: 6)
            .overlay(alignment: .topTrailing) {
                Button { s.card = [] } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(.white.opacity(0.8)) }
                    .buttonStyle(.plain).padding(12).help("Close (Esc)").accessibilityLabel("Close")
            }
            .padding(10)
        }
    }

    private func step(_ symbol: String, _ help: String, _ to: Int) -> some View {
        let ok = s.card.indices.contains(to)
        return Button { let kept = model.selection; model.select(s.card[to]); model.selection = kept.union([s.card[to]]) } label: { Image(systemName: symbol).frame(width: 18, height: 16).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(!ok).opacity(ok ? 1 : 0.35).help(help).accessibilityLabel(help)
    }
}

private struct MapToolbar: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = MapSession.shared

    var body: some View {
        HStack(spacing: 14) {
            Picker("Map Style:", selection: $s.style) { ForEach(MapSession.Style.allCases, id: \.self) { Text($0.label).tag($0) } }
                .fixedSize().controlSize(.small).help("Next style: S")
            HStack(spacing: 6) {
                button("minus", "Zoom out (⌘−)") { s.zoom(to: s.zoom - 1) }
                Slider(value: Binding(get: { s.zoom }, set: { s.zoom(to: $0) }), in: 0...20).controlSize(.mini).frame(width: 130).accessibilityLabel("Zoom")
                button("plus", "Zoom in (⌘=)") { s.zoom(to: s.zoom + 1) }
            }
            button(s.locked ? "lock.fill" : "lock.open", s.locked ? "Markers are locked (⌘K)" : "Lock Markers: photos on the map stay where they are (⌘K)") { s.locked.toggle() }
            Spacer(minLength: 0)
            if s.reading { ProgressView().controlSize(.small) }
            MapCount(model: model)
        }
        .padding(.horizontal, 14).frame(height: 34).background(Color(white: 0.15))
    }

    private func button(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 13)).frame(width: 18, height: 18).contentShape(Rectangle()) }
            .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

private struct MapCount: View {
    let model: LibraryModel
    var body: some View {
        let n = MapSession.shared.placed(model).count
        Text("\(n) of \(MapSession.photos(model.visibleItems.count)) on the map").font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
    }
}

// MARK: - Panels

struct MapDock: View {
    let side: DockSide
    let width: CGFloat
    @Bindable var model: LibraryModel

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 10) {
                if side == .left {
                    SavedLocationsPanel(model: model)
                    TracklogPanel(model: model)
                    CollectionsPanel(model: model)
                } else {
                    if let item = model.current { MetadataPanel(model: model, item: item) }
                    KeywordingPanel(model: model)
                }
            }
            .padding(10)
            .environment(\.panelWidth, max(0, width - 20))
        }
        .frame(width: width)
        .background(Color(white: 0.15))
    }
}

/// Lightroom's Saved Locations: places with a radius, how many photos are in each, and Private,
/// which keeps the location out of files exported from there.
private struct SavedLocationsPanel: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = MapSession.shared

    var body: some View {
        PanelSection(title: "Saved Locations", accessory: AnyView(Button { s.addSaved(model) } label: { Image(systemName: "plus") }.buttonStyle(.plain)
            .help("Save the place of the selected photo, or the middle of the map").accessibilityLabel("New Saved Location"))) {
            if s.saved.locations.isEmpty { Text("None. + saves the place the map shows.").font(.caption).foregroundStyle(.secondary) }
            let placed = s.saved.locations.isEmpty ? [] : s.placed(model)
            ForEach(s.saved.sorted) { l in
                row(l, placed.reduce(0) { $0 + (l.contains($1.location) ? 1 : 0) })
                if s.selectedSaved == l.id { SavedLocationEditor(model: model, location: l).id(l.id) }
            }
        }
    }

    private func row(_ l: SavedLocation, _ count: Int) -> some View {
        HStack(spacing: 6) {
            Button { s.selectedSaved = s.selectedSaved == l.id ? nil : l.id } label: {
                HStack(spacing: 6) {
                    Image(systemName: l.isPrivate ? "lock.fill" : "mappin.circle").font(.caption).foregroundStyle(.secondary).frame(width: 14)
                    Text(l.name).font(.callout).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(l.isPrivate ? "Private: exports leave the location out" : "Click to change it")
            Button { s.show(l) } label: { Image(systemName: "arrow.right.circle").font(.callout) }
                .buttonStyle(.plain).help("Show it on the map").accessibilityLabel("Show “\(l.name)” on the Map")
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(s.selectedSaved == l.id ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .dropDestination(for: URL.self) { urls, _ in
            guard let items = s.dragged(urls, model) else { return false }
            return s.place(items, at: l.center, model) > 0
        }
        .contextMenu {
            Button("Add Selected Photos to Location") { s.place(model.libraryTargets, at: l.center, model) }.disabled(model.libraryTargets.isEmpty)
            Button("Select Photos in Location") {
                let ids = s.placed(model).filter { l.contains($0.location) }.map(\.id)
                s.select(ids, model)
            }.disabled(count == 0)
            Divider()
            Button("Delete Saved Location") { s.deleteSaved(l.id, model) }
        }
    }
}

private struct SavedLocationEditor: View {
    @Bindable var model: LibraryModel
    let location: SavedLocation
    @Bindable private var s = MapSession.shared
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).controlSize(.small)
                .onSubmit { s.change(location.id, now: true, model) { $0.name = name } }
            HStack(spacing: 6) {
                Text("Radius").font(.callout)
                // (a slider in even steps from 10 m to 100 km)
                Slider(value: Binding(get: { log10(location.radius) }, set: { v in s.change(location.id, model) { $0.radius = Self.round(pow(10, v)) } }), in: 1...5).controlSize(.mini).accessibilityLabel("Radius")
                Text(Self.text(location.radius)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
            }
            Toggle("Private", isOn: Binding(get: { location.isPrivate }, set: { v in s.change(location.id, now: true, model) { $0.isPrivate = v } }))
                .font(.callout).help("Files exported from photos taken here don't have the location")
            HStack {
                Button("Add Selected Photos") { s.place(model.libraryTargets, at: location.center, model) }.disabled(model.libraryTargets.isEmpty)
                Spacer(minLength: 0)
                Button { s.deleteSaved(location.id, model) } label: { Image(systemName: "trash") }.help("Delete the saved location").accessibilityLabel("Delete Saved Location")
            }
            .controlSize(.small)
        }
        .padding(.leading, 22).padding(.trailing, 6).padding(.bottom, 4)
        .onAppear { name = location.name }
        .onChange(of: location.name) { name = location.name }
        .onDisappear { s.flushSaved() }
    }

    /// Two figures: 120 m, 1.5 km.
    static func round(_ r: Double) -> Double { let p = pow(10, floor(log10(r)) - 1); return (r / p).rounded() * p }
    static func text(_ r: Double) -> String { r < 1000 ? "\(Int(r)) m" : String(format: r < 10_000 ? "%.1f km" : "%.0f km", r / 1000) }
}

/// Tracklogs: a GPX file's track on the map, and the selected photos put along it by capture time.
private struct TracklogPanel: View {
    @Bindable var model: LibraryModel
    @Bindable private var s = MapSession.shared
    @FocusState private var offsetFocused: Bool

    private struct Key: Equatable { var ids: [URL]; var name: String?; var track: Int?; var offset: Double }

    var body: some View {
        PanelSection(title: "Tracklog") {
            if let t = s.tracklog {
                HStack(spacing: 6) {
                    Text(t.name).font(.callout).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button { s.turnOffTracklog() } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).help("Take the tracklog off the map").accessibilityLabel("Turn Off Tracklog")
                }
                if t.tracks.count > 1 {
                    Picker("Track", selection: $s.track) {
                        Text("All \(t.tracks.count) tracks").tag(Int?.none)
                        ForEach(Array(t.tracks.enumerated()), id: \.offset) { i, x in Text(x.name).tag(Int?.some(i)) }
                    }
                    .labelsHidden().controlSize(.small).help("Next track: ⌥⌘T")
                }
                if let r = range(t) { Text(r).font(.caption).foregroundStyle(.secondary) }
                HStack(spacing: 4) {
                    Text("Time Zone Offset").font(.callout).lineLimit(1)
                    Spacer(minLength: 4)
                    TextField("", value: $s.offset, format: .number.precision(.fractionLength(0...2))).textFieldStyle(.roundedBorder).controlSize(.small).multilineTextAlignment(.trailing).frame(width: 48).focused($offsetFocused).accessibilityLabel("Time Zone Offset")
                    Text("h").font(.callout).foregroundStyle(.secondary)
                    Stepper("", value: $s.offset, in: Tracklog.offsets, step: 0.5).labelsHidden().controlSize(.small)
                }
                .help("Hours the track's times are moved by, for a camera whose clock was on another time zone")
                if let m = s.matched { Text("\(m.found) of \(MapSession.photos(m.of)) match the track").font(.caption).foregroundStyle(.secondary) }
                Button("Auto-Tag Selected Photos") { Task { await s.autoTag(model) } }.controlSize(.small).disabled(s.matched?.found ?? 0 == 0)
            } else {
                Text("A GPX file from a GPS, watch or phone puts photos on the map by their capture time.").font(.caption).foregroundStyle(.secondary)
                Button("Load Tracklog…") { s.chooseTracklog(model) }.controlSize(.small)
            }
        }
        .task(id: Key(ids: model.libraryTargets.map(\.id), name: s.tracklog?.name, track: s.track, offset: s.offset)) { await s.countMatches(model) }
        .onChange(of: s.focusOffset) { offsetFocused = true }
    }

    /// When the track shown ran, in this Mac's time with the offset.
    private func range(_ t: Tracklog) -> String? {
        let all = (s.track.flatMap { t.tracks.indices.contains($0) ? [t.tracks[$0]] : nil } ?? t.tracks).compactMap(\.range)
        guard let a = all.map(\.lowerBound).min(), let b = all.map(\.upperBound).max() else { return nil }
        let f = DateIntervalFormatter()
        f.dateStyle = .medium; f.timeStyle = .short
        return f.string(from: a.addingTimeInterval(s.offset * 3600), to: b.addingTimeInterval(s.offset * 3600))
    }
}

/// The Metadata panel's GPS rows: coordinates to type or paste, and an arrow to the map.
struct GPSRows: View {
    @Bindable var model: LibraryModel
    let item: PhotoItem
    @State private var text = ""
    @State private var wrong = false

    var body: some View {
        let l = model.location(item)
        GridRow {
            Text("GPS").font(.caption).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            HStack(spacing: 4) {
                TextField("None", text: $text).textFieldStyle(.plain).font(.caption).foregroundStyle(wrong ? .red : .primary)
                    .onSubmit { submit(l) }
                    .help("Coordinates like 49.3011, -123.1433. Clear it to remove the location.")
                    .accessibilityLabel("GPS")
                if l != nil {
                    Button { model.showOnMap(item) } label: { Image(systemName: "arrow.right.circle") }
                        .buttonStyle(.plain).font(.caption).help("Show the photo on the map").accessibilityLabel("Show on Map")
                }
            }
        }
        .onAppear { text = l?.text ?? "" }
        .onChange(of: item.id) { reset() }
        .onChange(of: l) { reset() }
        .onChange(of: text) { wrong = false }
        if let a = l?.altitudeText { row("Altitude", a) }
        if let d = l?.directionText { row("Direction", d) }
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).font(.caption).foregroundStyle(.secondary)
            Text(v).font(.caption).textSelection(.enabled)
        }
    }

    private func reset() { text = model.location(item)?.text ?? ""; wrong = false }

    /// Return: the coordinates typed, or none.
    private func submit(_ old: GPSLocation?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t == old?.text { return }
        if t.isEmpty { MapSession.shared.remove(model, [item]); return }
        guard let new = GPSLocation(text: t) else { wrong = true; return }
        MapSession.shared.place([item], at: new, typed: true, model)
        reset()
    }
}

// MARK: - Menu

struct MapMenu: Commands {
    let model: LibraryModel
    var body: some Commands {
        let s = MapSession.shared, here = model.module == .map
        CommandMenu("Map") {
            Menu("Map Style") {
                ForEach(MapSession.Style.allCases, id: \.self) { x in
                    Button("\(s.style == x ? "✓ " : "")\(x.label)  (⌘\(x.key))") { s.style = x }
                }
            }.disabled(!here)
            Button("Next Map Style  (S)") { s.cycleStyle() }.disabled(!here)
            Divider()
            Button("Zoom In  (⌘=)") { s.zoom(to: s.zoom + 1) }.disabled(!here)
            Button("Zoom Out  (⌘−)") { s.zoom(to: s.zoom - 1) }.disabled(!here)
            Button("Zoom to All Photos") { s.fitAll(model) }.disabled(!here)
            Divider()
            Button("Lock Markers  (⌘K)") { s.locked.toggle() }.disabled(!here)
            Button("Copy GPS Coordinates") { s.copy(model) }.disabled(model.current.flatMap(model.location) == nil)
            Button("Paste GPS Coordinates") { s.paste(model) }.disabled(s.copied == nil || model.libraryTargets.isEmpty)
            Button("Delete GPS Coordinates") { s.remove(model) }.disabled(model.libraryTargets.isEmpty)
            Divider()
            Menu("Tracklog") {
                Button("Load Tracklog…") { s.chooseTracklog(model) }
                Button("Auto-Tag Selected Photos") { Task { await s.autoTag(model) } }.disabled(s.tracklog == nil)
                Button("Set Time Zone Offset…") { s.editOffset() }.disabled(s.tracklog == nil)
                Divider()
                Button("Previous Track  (⌥⇧⌘T)") { s.turnTrack(-1) }.disabled(s.tracklog?.tracks.count ?? 0 < 2)
                Button("Next Track  (⌥⌘T)") { s.turnTrack(1) }.disabled(s.tracklog?.tracks.count ?? 0 < 2)
                Button("Turn Off Tracklog") { s.turnOffTracklog() }.disabled(s.tracklog == nil)
            }.disabled(!here)
            Divider()
            Button("Show Location Filter  (\\)") { s.showsFilter.toggle() }.disabled(!here)
            Button("Show Map Info  (I)") { s.showsInfo.toggle() }.disabled(!here)
            Button("Show Saved Location Overlay  (O)") { s.showsSaved.toggle() }.disabled(!here)
        }
    }
}
