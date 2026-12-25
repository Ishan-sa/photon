import AppKit
import Observation
import PhotonCore
import SwiftUI

/// A rule or a rule group being edited in the dialog (a tree the rows change in place).
@MainActor @Observable
final class SmartRuleNode: Identifiable {
    let id = UUID()
    var isGroup: Bool
    var rule: SmartRule
    var match: SmartMatch
    var children: [SmartRuleNode]

    init(rule: SmartRule) { isGroup = false; self.rule = rule; match = .all; children = [] }
    init(group: SmartRuleGroup) {
        isGroup = true; rule = SmartField.rating.defaultRule; match = group.match
        children = group.items.map(SmartRuleNode.init(item:))
    }
    convenience init(item: SmartRuleItem) {
        switch item {
        case .rule(let r): self.init(rule: r)
        case .group(let g): self.init(group: g)
        }
    }

    var group: SmartRuleGroup { SmartRuleGroup(match: match, children.map(\.item)) }
    var item: SmartRuleItem { isGroup ? .group(group) : .rule(rule) }

    /// + after `child` (⌥: a nested group of rules, as Lightroom's ⌥-click).
    func add(after child: SmartRuleNode?, group: Bool) {
        let fresh = group ? SmartRuleNode(group: SmartRuleGroup(match: .any, rules: [SmartField.rating.defaultRule])) : SmartRuleNode(rule: SmartField.rating.defaultRule)
        let at = child.flatMap { c in children.firstIndex { $0.id == c.id } }.map { $0 + 1 } ?? children.count
        children.insert(fresh, at: at)
    }

    func remove(_ child: SmartRuleNode) { children.removeAll { $0.id == child.id } }
}

/// Watches ⌥ so + shows # while it's held (Lightroom).
@MainActor @Observable
final class OptionKeyWatcher {
    var down = NSEvent.modifierFlags.contains(.option)
    @ObservationIgnored private var monitor: Any?
    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.down = e.modifierFlags.contains(.option)
            return e
        }
    }
    func stop() { if let m = monitor { NSEvent.removeMonitor(m) }; monitor = nil }
}

/// Lightroom's Create Smart Collection / Edit Smart Collection dialog: name, location, "Match all
/// of the following rules:", the rules (± per row, ⌥-click + for a nested group), and how many
/// photos match as you edit.
struct SmartCollectionSheet: View {
    let model: LibraryModel
    let editing: UUID?
    @State private var name: String
    @State private var inside: Bool
    @State private var parent: UUID?
    @State private var root: SmartRuleNode
    @State private var matching: Int?
    @State private var option = OptionKeyWatcher()

    /// Rules kept somewhere else than in the Collections panel (a published smart folder's).
    struct Elsewhere {
        var title: String
        var name: String
        var rules: SmartRuleGroup?
        var button: String
        var save: (String, SmartRuleGroup) -> Void
        var cancel: () -> Void
    }
    var elsewhere: Elsewhere?

    init(model: LibraryModel, editing: UUID?, parent: UUID?, elsewhere: Elsewhere? = nil) {
        self.model = model
        self.editing = editing
        self.elsewhere = elsewhere
        let c = elsewhere.map { PhotoCollection(name: $0.name, kind: .smart, rules: $0.rules) } ?? editing.flatMap { model.collections.lib[$0] }
        _name = State(initialValue: c?.name ?? "Smart Collection")
        _inside = State(initialValue: parent != nil)
        _parent = State(initialValue: parent ?? model.collections.sets.first?.id)
        _root = State(initialValue: SmartRuleNode(group: c?.rules ?? SmartRuleGroup(match: .all, rules: [SmartField.rating.defaultRule])))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(elsewhere?.title ?? editing.map { "Edit Smart Collection: “\(model.collections.lib[$0]?.name ?? "")”" } ?? "Create Smart Collection").font(.headline)
            LabeledContent("Name:") { TextField("", text: $name).frame(width: 280) }
            if editing == nil, elsewhere == nil {
                GroupBox("Location") {
                    HStack {
                        Toggle("Inside a Collection Set", isOn: $inside)
                        Picker("", selection: $parent) {
                            ForEach(model.collections.sets) { s in Text(model.collections.path(s.id)).tag(Optional(s.id)) }
                        }
                        .labelsHidden().disabled(!inside || model.collections.sets.isEmpty).frame(maxWidth: 240)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 4) {
                Text("Match")
                Picker("", selection: Bindable(root).match) { ForEach(SmartMatch.allCases, id: \.self) { Text($0.label) } }
                    .labelsHidden().fixedSize()
                Text("of the following rules:")
            }
            ScrollView {
                SmartGroupRows(node: root, depth: 0, option: option)
                    .padding(8)
            }
            .frame(minHeight: 160, maxHeight: 360)
            .background(Color.black.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Text(matching.map { "\($0) matching photo\($0 == 1 ? "" : "s")" } ?? "Counting matching photos…")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("Every photo in the folders Photon's library knows (folders you've opened)")
                Spacer()
                Button("Cancel") { if let elsewhere { elsewhere.cancel() } else { model.collections.dialog = nil } }.keyboardShortcut(.cancelAction)
                Button(elsewhere?.button ?? (editing == nil ? "Create" : "Save")) { save() }.keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 760)
        .onAppear { option.start() }
        .onDisappear { option.stop() }
        .task(id: root.group) {
            // the count follows the rules as they're edited (after a pause in typing)
            let rules = root.group
            try? await Task.sleep(for: .milliseconds(200))
            while !Task.isCancelled {
                if let n = await model.collections.matching(rules, model: model) { matching = n; return }
                matching = nil
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func save() {
        let rules = root.group
        if let elsewhere { elsewhere.save(name, rules); return }
        if let id = editing {
            model.collections.editSmart(id, name: name, rules: rules, model: model)
            model.collections.dialog = nil
        } else if model.collections.createSmart(name, in: inside ? parent : nil, rules: rules, model: model) != nil {
            model.collections.dialog = nil
        }
    }
}

/// A group's rows: its rules and nested groups.
private struct SmartGroupRows: View {
    @Bindable var node: SmartRuleNode
    let depth: Int
    let option: OptionKeyWatcher

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(node.children) { child in
                if child.isGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 4) {
                            Picker("", selection: Bindable(child).match) { ForEach(SmartMatch.allCases, id: \.self) { Text($0.label) } }
                                .labelsHidden().fixedSize()
                            Text("of the following are true")
                            Spacer()
                            RowButtons(parent: node, child: child, option: option)
                        }
                        SmartGroupRows(node: child, depth: depth + 1, option: option)
                            .padding(.leading, 18)
                    }
                    .padding(6)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
                } else {
                    SmartRuleRow(node: child, parent: node, option: option)
                }
            }
            if node.children.isEmpty {
                HStack { Text("No rules: every photo matches").font(.caption).foregroundStyle(.secondary); Spacer()
                    RowButtons(parent: node, child: nil, option: option) }
            }
        }
    }
}

/// − and + (# with ⌥: a nested group).
private struct RowButtons: View {
    let parent: SmartRuleNode
    let child: SmartRuleNode?
    let option: OptionKeyWatcher

    var body: some View {
        HStack(spacing: 2) {
            if let child {
                Button { parent.remove(child) } label: { Image(systemName: "minus").frame(width: 14) }
                    .help("Remove this rule")
            }
            Button {
                parent.add(after: child, group: NSEvent.modifierFlags.contains(.option))
            } label: {
                Text(option.down ? "#" : "+").font(.system(size: 13, weight: .semibold)).frame(width: 14)
            }
            .help("Add a rule (⌥-click: a nested group of rules)")
        }
        .buttonStyle(.bordered).controlSize(.small)
    }
}

/// One rule: field menu, operator, value(s), − +.
private struct SmartRuleRow: View {
    @Bindable var node: SmartRuleNode
    let parent: SmartRuleNode
    let option: OptionKeyWatcher

    var body: some View {
        let f = node.rule.field
        HStack(spacing: 6) {
            fieldMenu.frame(width: 140, alignment: .leading)
            Picker("", selection: Binding(get: { node.rule.op }, set: { setOp($0) })) {
                ForEach(f.operators, id: \.self) { Text($0.label(for: f)) }
            }
            .labelsHidden().fixedSize().frame(width: 200, alignment: .leading)
            values
            Spacer(minLength: 0)
            RowButtons(parent: parent, child: node, option: option)
        }
    }

    private var fieldMenu: some View {
        Menu(node.rule.field.label) {
            ForEach(SmartField.allCases.filter { $0.group == nil }, id: \.self) { f in Button(f.label) { setField(f) } }
            Divider()
            ForEach(SmartField.groups, id: \.self) { g in
                Menu(g) { ForEach(SmartField.allCases.filter { $0.group == g }, id: \.self) { f in Button(f.label) { setField(f) } } }
            }
        }
        .fixedSize()
    }

    private func setField(_ f: SmartField) {
        guard f != node.rule.field else { return }
        node.rule = f.defaultRule
    }

    private func setOp(_ op: SmartOperator) {
        var r = node.rule
        let wasDays = r.op == .inLast || r.op == .notInLast
        r.op = op
        let isDays = op == .inLast || op == .notInLast
        if r.field.kind == .date, wasDays != isDays {
            r.value = isDays ? "1" : SmartRule.dateString(Date()); r.value2 = r.value
        }
        if op == .inRange, r.value2.isEmpty { r.value2 = r.value }
        node.rule = r
    }

    @ViewBuilder private var values: some View {
        let r = node.rule
        switch (r.field.kind, r.op) {
        case (_, .isEmpty), (_, .isNotEmpty), (_, .isTrue), (_, .isFalse), (_, .isToday):
            EmptyView()
        case (.date, .inLast), (.date, .notInLast):
            TextField("", text: $node.rule.value).frame(width: 50)
            Picker("", selection: $node.rule.unit) { ForEach(SmartDateUnit.allCases, id: \.self) { Text($0.label) } }
                .labelsHidden().fixedSize()
        case (.rating, _):
            stars($node.rule.value)
            if r.op == .inRange { Text("to"); stars($node.rule.value2) }
        case (.choice, _):
            Picker("", selection: $node.rule.value) { ForEach(r.field.choices, id: \.value) { Text($0.title).tag($0.value) } }
                .labelsHidden().fixedSize()
        default:
            let wide = r.field.kind == .text || r.field.kind == .multiText
            TextField(r.field.kind == .date ? "yyyy-mm-dd" : "", text: $node.rule.value).frame(width: wide ? 180 : 90)
            if r.op == .inRange { Text("to").fixedSize(); TextField(r.field.kind == .date ? "yyyy-mm-dd" : "", text: $node.rule.value2).frame(width: 90) }
            if let u = r.field.unitLabel { Text(u).foregroundStyle(.secondary).fixedSize() }
        }
    }

    private func stars(_ v: Binding<String>) -> some View {
        Picker("", selection: v) {
            ForEach(0...5, id: \.self) { n in Text(n == 0 ? "none" : String(repeating: "★", count: n)).tag(String(n)) }
        }
        .labelsHidden().fixedSize()
    }
}
