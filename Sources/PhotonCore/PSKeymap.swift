import Foundation

// The keys Compose answers to: Photoshop's defaults with the user's changes over them. A change is
// one command's whole list of keys (empty: none). Whatever the changes say, the result is always
// usable: unknown commands and bad keys are skipped, one key never runs two commands, and what's
// not changed keeps its default unless a change took it.

public struct PSKeymap: Sendable, Equatable {
    /// Command id → its keys, as specs ("shift+cmd+n"). Ids this version doesn't know stay in here,
    /// so an older Photon doesn't lose a newer one's changes.
    public private(set) var changes: [String: [String]]
    private var keys: [String: [PSKeyCombo]] = [:]
    /// Who answers to a key; several only for the tools of one group.
    private var owners: [PSKeyCombo: [String]] = [:]

    public static let defaults = PSKeymap()

    public init(changes: [String: [String]] = [:]) {
        self.changes = changes
        resolve()
    }

    // MARK: Asking

    public func keys(_ id: String) -> [PSKeyCombo] { keys[id] ?? [] }

    /// The keys a command shows, whether they can be changed or not.
    public func shown(_ id: String) -> [PSKeyCombo] { PSCommandTable.isEditable(id) ? keys(id) : PSShortcutTable.entry(id)?.combos ?? [] }

    /// The menu command (or single-key command) a key runs; for a tool's letter, the first tool.
    public func command(for key: PSKeyCombo) -> PSCommand? { owners[key]?.first.flatMap(PSCommandTable.command) }

    /// The letter of a tool (the app's PSTool raw value).
    public func letter(tool: String) -> Character? {
        guard case .char(let c)? = keys["tool:" + tool]?.first?.key else { return nil }
        return c.first
    }

    public func isChanged(_ id: String) -> Bool { changes[id] != nil }
    public var isDefault: Bool { changes.isEmpty }

    /// The commands that would lose `key` if `id` took it.
    public func others(using key: PSKeyCombo, than id: String) -> [PSCommand] {
        guard let me = PSCommandTable.command(id) else { return [] }
        return (owners[key] ?? []).filter { $0 != id }.compactMap(PSCommandTable.command).filter { !Self.share(me, $0) }
    }

    /// Two tools of one tool-bar group share a letter, as in Photoshop.
    static func share(_ a: PSCommand, _ b: PSCommand) -> Bool { a.group != nil && a.group == b.group }

    // MARK: Changing

    /// Gives `id` these keys and takes them from whoever had them; returns who lost one.
    @discardableResult
    public mutating func set(_ id: String, _ new: [PSKeyCombo]) -> [PSCommand] {
        guard PSCommandTable.isEditable(id) else { return [] }
        var lost: [PSCommand] = []
        for k in new {
            for o in others(using: k, than: id) {
                put(o.id, keys(o.id).filter { $0 != k })
                if !lost.contains(o) { lost.append(o) }
            }
        }
        put(id, new)
        resolve()
        return lost
    }

    /// Records a command's keys; back at the default there's nothing to record.
    private mutating func put(_ id: String, _ new: [PSKeyCombo]) {
        keys[id] = new
        changes[id] = new == PSCommandTable.command(id)?.defaults ? nil : new.map(\.spec)
    }

    private mutating func resolve() {
        keys = [:]
        owners = [:]
        func take(_ c: PSCommand, _ wanted: [PSKeyCombo]) {
            var got: [PSKeyCombo] = []
            for k in wanted where !got.contains(k) {
                guard owners[k, default: []].allSatisfy({ o in PSCommandTable.command(o).map { Self.share(c, $0) } ?? false }) else { continue }
                got.append(k)
                owners[k, default: []].append(c.id)
            }
            keys[c.id] = got
        }
        // the changes first, so a default never takes a key the user gave away
        for c in PSCommandTable.all {
            guard let specs = changes[c.id] else { continue }
            let good = specs.compactMap(PSKeyCombo.init(parsing:)).filter { PSKeyRules.refusal(of: $0, for: c) == nil }
            // a change with nothing usable in it isn't one
            take(c, good.isEmpty && !specs.isEmpty ? c.defaults : c.area == .tools ? Array(good.prefix(1)) : good)
        }
        for c in PSCommandTable.all where changes[c.id] == nil { take(c, c.defaults) }
        // the tools' order again (changed ones came first)
        for (k, ids) in owners where ids.count > 1 {
            owners[k] = PSCommandTable.tools.map(\.id).filter(ids.contains)
        }
    }

    // MARK: The one in use

    /// The keymap this process uses. The app sets it (PSShortcutStore); anything may read it.
    public static var live: PSKeymap {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current = PSKeymap.defaults
}

// MARK: - Keys as text

extension PSKeyCombo {
    /// What `init(_:)` reads: "opt+shift+cmd+n".
    public var spec: String {
        let name: String = switch key {
        case .char(let c): c
        case .function(let n): "f\(n)"
        case .tab: "tab"
        case .space: "space"
        case .delete: "delete"
        case .escape: "esc"
        case .enter: "return"
        case .left: "left"
        case .right: "right"
        case .up: "up"
        case .down: "down"
        }
        return (control ? "ctrl+" : "") + (option ? "opt+" : "") + (shift ? "shift+" : "") + (command ? "cmd+" : "") + name
    }

    /// The unshifted key of a shifted sign on a US keyboard.
    public static let unshifted: [String: String] = ["{": "[", "}": "]", "+": "=", "_": "-", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/",
                                                     "|": "\\", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8",
                                                     "(": "9", ")": "0", "~": "`"]

    /// A key as people write it: "shift+cmd+n", "Command-Shift-N", "⇧⌘N", "F5", "{". Nil when it isn't one.
    public init?(parsing text: String) {
        var s = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "−", with: "-")
        let words: [(String, WritableKeyPath<Mods, Bool>)] = [
            ("command", \.command), ("cmd", \.command), ("⌘", \.command), ("shift", \.shift), ("⇧", \.shift), ("option", \.option), ("opt", \.option),
            ("alt", \.option), ("⌥", \.option), ("control", \.control), ("ctrl", \.control), ("⌃", \.control),
        ]
        var m = Mods()
        while let (w, path) = words.first(where: { s.hasPrefix($0.0) && s.count > $0.0.count }) {
            m[keyPath: path] = true
            s.removeFirst(w.count)
            if s.count > 1, let f = s.first, f == "+" || f == "-" || f == " " { s.removeFirst() }
        }
        let names: [String: PSKeyBase] = ["tab": .tab, "space": .space, "delete": .delete, "backspace": .delete, "esc": .escape, "escape": .escape,
                                          "return": .enter, "enter": .enter, "left": .left, "right": .right, "up": .up, "down": .down,
                                          "←": .left, "→": .right, "↑": .up, "↓": .down]
        let k: PSKeyBase
        if let n = names[s] { k = n }
        else if s.hasPrefix("f"), s.count > 1, let n = Int(s.dropFirst()), (1...19).contains(n) { k = .function(n) }
        else if s.count == 1, let ch = s.unicodeScalars.first, ch.isASCII, ch.value > 32 {
            // ⌘+ is the = key, as menus write it; the other shifted signs mean their key with ⇧
            if s == "+", !m.shift { k = .char("=") } else if let u = Self.unshifted[s] { k = .char(u); m.shift = true } else { k = .char(s) }
        } else { return nil }
        self.init(key: k, command: m.command, shift: m.shift, option: m.option, control: m.control)
    }

    private struct Mods { var command = false, shift = false, option = false, control = false }
}

// MARK: - What may be a shortcut

public enum PSKeyRules {
    /// Why `key` can't be `command`'s, in the dialog's words; nil when it can.
    public static func refusal(of key: PSKeyCombo, for command: PSCommand) -> String? {
        if let why = macOSKeys[key] { return "macOS keeps \(key.symbol) (\(why)). Choose another key." }
        if let what = fixed[key] { return "\(key.symbol) is \(what) and can't be changed. Choose another key." }
        switch command.area {
        case .menus:
            if case .function(let n) = key.key { return n <= 12 ? nil : "Photon knows the function keys F1 to F12." }
            guard key.command else { return "A menu shortcut must include ⌘ or be a function key." }
            guard case .char = key.key else { return "Use a letter, a number or a sign with ⌘, or a function key." }
            return nil
        case .tools:
            let plain = !key.command && !key.option && !key.control
            guard plain, case .char(let c) = key.key else {
                return command.tool != nil ? "A tool's shortcut is a single letter, A to Z." : "This shortcut is a single letter or sign, without ⌘, ⌥ or ⌃."
            }
            let letter = c.count == 1 && ("a"..."z").contains(c)
            if letter { return key.shift ? (command.tool != nil ? "Type the letter alone: ⇧ and the letter goes through a tool's group." : "Type the letter alone, without ⇧.") : nil }
            if command.tool != nil { return "A tool's shortcut is a single letter, A to Z." }
            return c.first?.isNumber == true ? "The number keys set the opacity." : nil
        }
    }

    /// Keys macOS takes before any app, or that mean the same in every app.
    static let macOSKeys: [PSKeyCombo: String] = {
        var out: [PSKeyCombo: String] = [:]
        func add(_ specs: [String], _ why: String) { for s in specs { out[PSKeyCombo(s)] = why } }
        add(["cmd+tab", "shift+cmd+tab"], "switching apps")
        add(["cmd+`", "shift+cmd+`"], "switching windows")
        add(["cmd+space", "opt+cmd+space"], "Spotlight")
        add(["ctrl+space", "ctrl+opt+space"], "switching keyboards")
        add(["ctrl+cmd+space"], "emoji and symbols")
        add(["3", "4", "5", "6"].flatMap { ["shift+cmd+" + $0, "ctrl+shift+cmd+" + $0] }, "screenshots")
        add(["opt+cmd+esc"], "Force Quit")
        add(["ctrl+cmd+q"], "locking the screen")
        add(["shift+cmd+q", "opt+shift+cmd+q"], "logging out")
        add(["opt+cmd+d"], "hiding the Dock")
        add(["shift+cmd+/"], "the Help menu")
        add(["f11"], "showing the desktop")
        add((1...8).map { "ctrl+f\($0)" }, "moving the keyboard focus")
        add(["cmd+f5", "opt+cmd+f5"], "accessibility")
        return out
    }()

    /// Compose's own keys that stay where they are.
    static let fixed: [PSKeyCombo: String] = {
        var out: [PSKeyCombo: String] = [:]
        for x in PSShortcutTable.fixed where x.context == nil || x.context == "painting tool" {
            for k in x.combos { out[k] = "“\(x.title)”" }
        }
        for (k, what) in ["ctrl+cmd+h": "Hide Photon", "opt+cmd+h": "Hide Others", "ctrl+cmd+m": "Minimize", "ctrl+cmd+l": "Photos Mode",
                          "ctrl+cmd+p": "Compose Mode", "shift+esc": "Reset View Rotation"] { out[PSKeyCombo(k)] = "“\(what)”" }
        return out
    }()
}
