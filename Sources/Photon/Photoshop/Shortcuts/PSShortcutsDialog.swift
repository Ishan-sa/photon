import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// Edit ▸ Keyboard Shortcuts… (⌥⇧⌘K): every command and tool of Compose with its key, by menu.
// Click a key and type another; nothing changes until OK. The keys, the conflicts and the sets are
// PhotonCore's PSShortcutEditor, which photon-cli and photon-mcp use too. Edit ▸ Menus… is the same
// dialog's other side (Presets/MenusPane.swift).

@MainActor enum PSShortcutsWindow {
    private static var model: PSShortcutsModel?

    static func show(_ pane: PSShortcutsModel.Pane = .keys) {
        guard model == nil else { return }
        let m = PSShortcutsModel()
        m.pane = pane
        m.search = harnessSearch ?? ""
        if PSDialog.present({ close in PSShortcutsView(model: m) { dismiss(close) } }) { model = m }
    }

    private static func dismiss(_ close: () -> Void) {
        model?.stopRecording()
        model = nil
        close()
    }

    static var isOpen: Bool { model != nil }
    static func close() { dismiss(PSDialog.closeCurrent) }
    static var harnessSearch: String?
    static var harnessModel: PSShortcutsModel? { model }
}

/// Reads the next keys typed, before the menus and Compose's own handler see them.
@MainActor enum PSShortcutRecorder {
    private static var monitor: Any?
    static var isRecording: Bool { monitor != nil }

    static func start(_ key: @escaping (NSEvent) -> Void) {
        stop()
        NSApp.keyWindow?.makeFirstResponder(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            nonisolated(unsafe) let event = e
            MainActor.assumeIsolated { key(event) }
            return nil
        }
    }

    static func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
    }
}

@MainActor @Observable final class PSShortcutsModel {
    enum List: String, CaseIterable {
        case menus, tools, fixed
        var label: String {
            switch self {
            case .menus: PSCommand.Area.menus.label
            case .tools: PSCommand.Area.tools.label
            case .fixed: "Fixed Keys and Gestures"
            }
        }
    }

    enum Pane: String, CaseIterable { case keys = "Keyboard Shortcuts", menus = "Menus" }
    var pane = Pane.keys { didSet { if pane != oldValue { select(nil) } } }
    let menus = MenusModel()

    private(set) var editor = PSShortcutEditor()
    var list = List.menus { didSet { if list != oldValue { select(nil) } } }
    var search = ""
    /// The menus folded open.
    var open: Set<String> = ["File", "Tools"]
    private(set) var selected: String?
    /// The command Accept and Go To Conflict went to, to scroll to.
    private(set) var reveal: String?
    /// The key being typed over; nil adds one.
    private(set) var replacing: PSKeyCombo?
    private(set) var recording = false
    /// Typed and not accepted yet.
    private(set) var pending: PSShortcutEditor.Proposal?
    /// Why a key was refused, or what went wrong.
    private(set) var problem: String?
    /// The name being typed for a new set.
    var naming: String?

    var command: PSCommand? { selected.flatMap(PSCommandTable.command) }
    var hasConflict: Bool { pending?.conflicts.isEmpty == false }
    var note: String? { problem ?? pending?.warning }

    // MARK: Rows

    enum Row: Identifiable {
        case menu(String), submenu(String, id: String), command(PSCommand), fixed(PSShortcut)
        var id: String {
            switch self {
            case .menu(let t): "menu " + t
            case .submenu(_, let id): "submenu " + id
            case .command(let c): c.id
            case .fixed(let x): "fixed " + x.id
            }
        }
    }

    func isOpen(_ menu: String) -> Bool { !query.isEmpty || open.contains(menu) }
    private var query: String { search.trimmingCharacters(in: .whitespaces).lowercased() }

    var rows: [Row] {
        let q = query
        var out: [Row] = [], menu = "", sub: [String] = []
        if list == .fixed {
            for x in PSShortcutTable.fixed where q.isEmpty || [x.title, x.section, x.keysText].contains(where: { $0.lowercased().contains(q) }) {
                if x.section != menu { menu = x.section; out.append(.menu(menu)) }
                if isOpen(menu) { out.append(.fixed(x)) }
            }
            return out
        }
        for c in PSCommandTable.commands(list == .menus ? .menus : .tools) where q.isEmpty || matches(c, q) {
            if c.path[0] != menu { menu = c.path[0]; sub = []; out.append(.menu(menu)) }
            guard isOpen(menu) else { continue }
            let inner = Array(c.path.dropFirst())
            if inner != sub {
                sub = inner
                if !inner.isEmpty { out.append(.submenu(inner.joined(separator: " ▸ "), id: "\(menu) \(inner) \(c.id)")) }
            }
            out.append(.command(c))
        }
        return out
    }

    private func matches(_ c: PSCommand, _ q: String) -> Bool {
        c.place.lowercased().contains(q) || editor.map.keys(c.id).contains { $0.symbol.lowercased().contains(q) }
    }

    // MARK: Typing a key

    /// A row was clicked: what was typed before stays if it's free.
    func select(_ id: String?) {
        settle()
        selected = id
        if id != reveal { reveal = nil }
    }

    /// Reads a new key for `id` in place of `old`; nil: one more.
    func record(_ id: String, replacing old: PSKeyCombo?) {
        select(id)
        replacing = old
        recording = true
        PSShortcutRecorder.start { [weak self] e in self?.typed(e) }
    }

    func stopRecording() {
        PSShortcutRecorder.stop()
        recording = false
    }

    private func typed(_ e: NSEvent) {
        guard let c = PSShortcutActions.combo(e) else { return }
        let plain = !c.command && !c.option && !c.control && !c.shift
        if plain, c.key == .escape { return drop() }
        if plain, c.key == .enter, pending != nil { return accept() }
        type(c)
    }

    func type(_ key: PSKeyCombo) {
        guard let id = selected else { return }
        pending = nil
        problem = nil
        do { pending = try editor.propose(key, for: id, replacing: replacing) } catch { problem = error.localizedDescription }
    }

    private func drop() {
        stopRecording()
        pending = nil
        problem = nil
    }

    /// Ends typing: a free key is taken, one in use needs Accept.
    private func settle() {
        if let p = pending, p.conflicts.isEmpty { editor.accept(p) }
        drop()
    }

    // MARK: Buttons

    func accept() {
        if let p = pending { editor.accept(p) }
        drop()
    }

    /// Accepts, then goes on with the command that lost its key.
    func acceptAndGoToConflict() {
        guard let lost = pending?.conflicts.first?.command else { return }
        accept()
        search = ""
        list = lost.area == .menus ? .menus : .tools
        open.insert(lost.path[0])
        reveal = lost.id
        record(lost.id, replacing: nil)
    }

    func undo() {
        if pending != nil || recording { return drop() }
        editor.undo()
    }
    var canUndo: Bool { editor.canUndo || pending != nil }

    var canUseDefault: Bool { command.map { editor.map.keys($0.id) != $0.defaults || pending != nil } ?? false }
    func useDefault() {
        guard let id = selected else { return }
        drop()
        do {
            let p = try editor.proposeDefault(for: id)
            if p.conflicts.isEmpty { editor.accept(p) } else { pending = p }
        } catch { problem = error.localizedDescription }
    }

    /// A tool has one letter.
    var canAdd: Bool { command.map { $0.area == .menus || editor.map.keys($0.id).isEmpty } ?? false }
    func add() { if let id = selected { record(id, replacing: nil) } }

    var canDelete: Bool { selected.map { !editor.map.keys($0).isEmpty } ?? false }
    /// The key that was clicked, or the last one.
    func delete() {
        guard let id = selected else { return }
        let key = replacing.flatMap { editor.map.keys(id).contains($0) ? $0 : nil } ?? editor.map.keys(id).last
        drop()
        replacing = nil
        attempt { try $0.remove(key, from: id) }
    }

    // MARK: Sets

    func use(_ name: String) {
        select(nil)
        attempt { try $0.use(name) }
    }

    /// Saves the changes to the user's set; Photon's own asks for a name.
    func saveSet() {
        settle()
        if editor.isUserSet { attempt { try $0.save(as: $0.setName) } } else { naming = "" }
    }

    func newSet() {
        settle()
        naming = ""
    }

    func finishNaming() {
        guard let n = naming else { return }
        let name = n.trimmingCharacters(in: .whitespaces)
        if editor.names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }), PSShortcutEditor.nameProblem(name) == nil {
            problem = "There's already a set called “\(name)”. Choose another name."
        } else if attempt({ try $0.save(as: name) }) {
            naming = nil
        }
    }

    func deleteSet() {
        select(nil)
        attempt { try $0.delete($0.setName) }
    }

    @discardableResult private func attempt(_ body: (inout PSShortcutEditor) throws -> Void) -> Bool {
        problem = nil
        do { try body(&editor); return true } catch { problem = error.localizedDescription; return false }
    }

    // MARK: Summarize, OK, Reset

    func summarize(to url: URL) {
        settle()
        do { try Data(PSShortcutSummary.html(editor.map, set: editor.title).utf8).write(to: url, options: .atomic) } catch { problem = error.localizedDescription }
    }

    func askSummarize() {
        settle()
        guard !CommandLine.arguments.contains("--harness") else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.html]
        p.nameFieldStringValue = editor.setName + " Shortcuts.html"
        guard p.runModal() == .OK, let url = p.url else { return }
        summarize(to: url)
        if problem == nil { NSWorkspace.shared.open(url) }
    }

    /// OK: true when the keys are saved and in use.
    func commit() -> Bool {
        guard !hasConflict else { return false }
        settle()
        guard attempt({ try $0.commit() }) else { pane = .keys; return false }
        PSKeySettings.shared.reload()
        guard menus.sets.commit() else { pane = .menus; return false }
        MenuSettings.shared.reload()
        return true
    }

    func reset() {
        drop()
        naming = nil
        selected = nil
        editor = PSShortcutEditor()
        menus.sets.reset()
    }
}

struct PSShortcutsView: View {
    @Bindable var model: PSShortcutsModel
    let close: () -> Void
    @FocusState private var searching: Bool
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Keyboard Shortcuts and Menus").font(.headline)
                Spacer()
                Picker("", selection: $model.pane) { ForEach(PSShortcutsModel.Pane.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 280)
            }
            if model.pane == .menus { MenusPane(model: model.menus) } else { keys }
            HStack {
                if model.pane == .keys { Button("Summarize…") { model.askSummarize() }.help("Write the set's keys to a web page to read or print") }
                Spacer()
                PSCancelButton(cancel: { if model.naming != nil { model.naming = nil } else if model.menus.sets.naming != nil { model.menus.sets.naming = nil } else { close() } }, reset: model.reset)
                Button("OK") { if model.commit() { close() } }.keyboardShortcut(.defaultAction)
                    .disabled(model.hasConflict || model.naming != nil || model.menus.sets.naming != nil)
            }
        }
        .frame(width: 720)
        .onChange(of: searching) { _, on in if on { model.select(model.selected) } }
        .onDisappear { model.stopRecording() }
    }

    private var keys: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Shortcuts For:", selection: $model.list) {
                    ForEach(PSShortcutsModel.List.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .fixedSize()
                Spacer()
                TextField("Search commands or keys", text: $model.search)
                    .textFieldStyle(.roundedBorder).frame(width: 220).focused($searching)
            }
            setRow
            HStack(alignment: .top, spacing: 14) {
                list
                if model.list != .fixed { buttons.frame(width: 190) }
            }
            .frame(height: 400)
            note
        }
    }

    private var setRow: some View {
        HStack {
            if model.naming != nil {
                Text("New Set:")
                TextField("Name", text: Binding(get: { model.naming ?? "" }, set: { if model.naming != nil { model.naming = $0 } }))
                    .textFieldStyle(.roundedBorder).frame(width: 240).focused($nameFocused)
                    .onSubmit { model.finishNaming() }
                    .onAppear { nameFocused = true }
                Button("Save") { model.finishNaming() }
            } else {
                Picker("Set:", selection: Binding(get: { model.editor.setName }, set: { model.use($0) })) {
                    ForEach(model.editor.names, id: \.self) { n in
                        Text(n == model.editor.setName ? model.editor.title : n).tag(n)
                    }
                }
                .fixedSize()
                Button { model.saveSet() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                    .help("Save the changes to this set").disabled(!model.editor.isModified)
                Button { model.newSet() } label: { Label("New Set", systemImage: "plus") }
                    .help("Make a new set with the keys as they are now")
                Button { model.deleteSet() } label: { Label("Delete Set", systemImage: "trash") }
                    .help("Move this set to the Trash").disabled(!model.editor.isUserSet)
            }
            Spacer()
        }
        .labelStyle(.iconOnly)
    }

    // MARK: The list

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    let rows = model.rows
                    Section {
                        ForEach(rows) { row($0) }
                        if rows.isEmpty { Text("Nothing matches “\(model.search)”.").foregroundStyle(.secondary).padding(12) }
                    } header: { heading }
                }
            }
            .onChange(of: model.reveal) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(Rectangle().strokeBorder(Color(nsColor: .separatorColor)))
    }

    /// Inside the list, so a scroll bar moves it with the keys.
    private var heading: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.list == .menus ? "Application Menu Command" : model.list == .tools ? "Tool" : "Action")
                Spacer()
                Text("Shortcut").frame(width: 190, alignment: .leading)
            }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 5)
            Divider()
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    @ViewBuilder private func row(_ r: PSShortcutsModel.Row) -> some View {
        switch r {
        case .menu(let t):
            Button { if !model.open.insert(t).inserted { model.open.remove(t) } } label: {
                HStack(spacing: 6) {
                    Image(systemName: model.isOpen(t) ? "chevron.down" : "chevron.right").font(.caption2).frame(width: 10)
                    Text(t).fontWeight(.semibold)
                    Spacer()
                }
                .padding(.horizontal, 10).frame(height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        case .submenu(let t, _):
            Text(t).font(.callout).foregroundStyle(.secondary).padding(.leading, 26).frame(height: 22)
        case .command(let c): commandRow(c)
        case .fixed(let x):
            HStack(alignment: .firstTextBaseline) {
                Text(x.title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Text(x.keysText).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(width: 190, alignment: .leading)
            }
            .padding(.leading, 26).padding(.trailing, 10).padding(.vertical, 4)
        }
    }

    private func commandRow(_ c: PSCommand) -> some View {
        let on = model.selected == c.id, keys = model.editor.map.keys(c.id)
        return HStack {
            Text(c.title).padding(.leading, c.path.count > 1 ? 16 : 0)
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                if on, let p = model.pending {
                    field(p.keys.map(\.symbol).joined(separator: "  "))
                } else {
                    ForEach(keys, id: \.self) { k in
                        if on, model.recording, model.replacing == k { field(nil) } else { keyButton(c, k) }
                    }
                    if on, model.recording, model.replacing == nil { field(nil) }
                }
                Spacer(minLength: 0)
            }
            .frame(width: 190, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { model.record(c.id, replacing: keys.first) }
        }
        .padding(.leading, 26).padding(.trailing, 10).frame(height: 24)
        .background(on ? Color.accentColor.opacity(0.28) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { model.select(c.id) }
    }

    private func keyButton(_ c: PSCommand, _ k: PSKeyCombo) -> some View {
        Button { model.record(c.id, replacing: k) } label: { Text(k.symbol).contentShape(Rectangle()) }
            .buttonStyle(.plain).help("Click to type another key")
    }

    /// The box a key is typed in; empty until one is.
    private func field(_ text: String?) -> some View {
        Text(text ?? "Type a key").foregroundStyle(text == nil ? .secondary : .primary)
            .padding(.horizontal, 6).frame(minWidth: 70, minHeight: 19, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: 1.5))
    }

    // MARK: Beside and below it

    private var buttons: some View {
        VStack(spacing: 8) {
            wide("Accept", enabled: model.pending != nil) { model.accept() }
            wide("Accept and Go To Conflict", enabled: model.hasConflict) { model.acceptAndGoToConflict() }
            wide("Undo", enabled: model.canUndo) { model.undo() }
            wide("Use Default", enabled: model.canUseDefault) { model.useDefault() }
            wide("Add Shortcut", enabled: model.canAdd) { model.add() }
            wide("Delete Shortcut", enabled: model.canDelete) { model.delete() }
            Spacer()
        }
    }

    private func wide(_ title: String, enabled: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(title).frame(maxWidth: .infinity) }.disabled(!enabled)
    }

    private var note: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let n = model.note {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text(n).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(hint).foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
    }

    private var hint: String {
        switch model.list {
        case .menus: "Click a shortcut and type a new one. Menu shortcuts have ⌘ in them or are function keys."
        case .tools: "Click a shortcut and type a letter. Tools in one group share it: ⇧ and the letter goes through them."
        case .fixed: "These stay as they are."
        }
    }
}
