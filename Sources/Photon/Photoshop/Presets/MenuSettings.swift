import AppKit
import PhotonCore
import SwiftUI

/// Which of Compose's menu commands show, and their colours (Edit ▸ Menus…): read when the app starts,
/// after the dialog's OK, and when photon-cli or photon-mcp changed the file.
@MainActor @Observable final class MenuSettings {
    static let shared = MenuSettings()

    private(set) var layout: MenuLayout
    /// Show All Menu Items was picked: the next time a menu opens it has everything.
    private(set) var showsAll = false
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var images: [MenuColor: NSImage] = [:]

    private init() {
        layout = MenuLayout.store().current().value
        watcher = FolderWatcher { [weak self] in self?.reload() }
        watcher?.watch([MenuLayout.store().folder])
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { n in
            let menu = (n.object as? NSMenu).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { if menu == NSApp.mainMenu.map(ObjectIdentifier.init) { MenuSettings.shared.menusClosed() } }
        }
        for name in [NSMenu.didAddItemNotification, NSMenu.didRemoveItemNotification, NSMenu.didChangeItemNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { n in
                guard Thread.isMainThread, let menu = n.object as? NSMenu else { return }
                nonisolated(unsafe) let m = menu
                MainActor.assumeIsolated { MenuSettings.shared.tidy(m) }
            }
        }
    }

    @ObservationIgnored private var tidying = false
    @ObservationIgnored private let tidied = NSHashTable<NSMenu>.weakObjects()
    /// With all between two lines hidden, one line shows. SwiftUI fills a menu item by item just before it
    /// opens, so this follows it.
    private func tidy(_ m: NSMenu) {
        guard !tidying, !layout.hidden.isEmpty || tidied.contains(m) else { return }
        var top = m
        while let up = top.supermenu { top = up }
        guard top === NSApp.mainMenu, m !== top else { return }
        tidying = true
        defer { tidying = false }
        tidied.add(m)
        var line: NSMenuItem?, some = false
        for i in m.items {
            if i.isSeparatorItem {
                let extra = !some || line != nil
                if i.isHidden != extra { i.isHidden = extra }
                if !extra { line = i }
            } else if !i.isHidden { some = true; line = nil }
        }
        line?.isHidden = true
    }

    func reload() {
        let l = MenuLayout.store().current().value
        if l != layout { layout = l }
        watcher?.watch([MenuLayout.store().folder])
    }

    /// Set once the menu it was picked in is gone, so that one closing doesn't end it.
    func showAll() { Task { @MainActor in showsAll = true } }
    func menusClosed() { if showsAll { showsAll = false } }

    func hides(_ id: String) -> Bool { !showsAll && layout.hidden.contains(id) }
    func hides(submenu title: String) -> Bool {
        guard !showsAll, !layout.hidden.isEmpty, let m = Self.menus[title] else { return false }
        return m.commands.allSatisfy(layout.hidden.contains) && m.submenus.allSatisfy { hides(submenu: $0) }
    }
    /// Whether a command or a whole submenu of this menu is hidden: Show All Menu Items is at its bottom.
    func hidesSome(in title: String) -> Bool {
        guard !showsAll, !layout.hidden.isEmpty, let m = Self.menus[title] else { return false }
        return m.commands.contains(where: layout.hidden.contains) || m.submenus.contains { hides(submenu: $0) }
    }

    private struct Contents { var commands: [String] = [], submenus: Set<String> = [] }
    /// What each menu and submenu has in it, by title.
    private static let menus: [String: Contents] = {
        var out: [String: Contents] = [:]
        for c in PSCommandTable.commands(.menus) {
            out[c.path.last!, default: Contents()].commands.append(c.id)
            for (outer, inner) in zip(c.path, c.path.dropFirst()) { out[outer, default: Contents()].submenus.insert(inner) }
        }
        return out
    }()

    func chip(_ id: String) -> NSImage? {
        guard let c = layout.colors[id] else { return nil }
        if let i = images[c] { return i }
        let i = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            NSColor(srgbRed: c.rgb.r, green: c.rgb.g, blue: c.rgb.b, alpha: 1).setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), xRadius: 3, yRadius: 3).fill()
            return true
        }
        i.isTemplate = false
        images[c] = i
        return i
    }
}

extension EnvironmentValues {
    /// Off in a panel's own menu, where Edit ▸ Menus… changes nothing.
    @Entry var isMenuBar = true
}

extension View {
    /// Not there while Edit ▸ Menus… hides the command.
    @ViewBuilder func hiddenByMenus(_ id: String) -> some View { if !MenuSettings.shared.hides(id) { self } }
}

/// A menu command's title, with its colour in front when it has one.
struct MenuLabel: View {
    let id: String, title: String
    init(_ id: String, _ title: String) { self.id = id; self.title = title }
    var body: some View {
        if let i = MenuSettings.shared.chip(id) { Label { Text(title) } icon: { Image(nsImage: i) }.labelStyle(.titleAndIcon) } else { Text(title) }
    }
}

/// A submenu of the menu bar: not there when all of it is hidden. Files with many call it `Menu`.
struct CommandSubmenu<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) { self.title = title; self.content = content }

    var body: some View {
        if !MenuSettings.shared.hides(submenu: title) {
            SwiftUI.Menu(title) {
                content()
                ShowAllMenuItems(menu: title)
            }
        }
    }
}

/// At the bottom of a menu that hides something.
struct ShowAllMenuItems: View {
    let menu: String
    var body: some View {
        if MenuSettings.shared.hidesSome(in: menu) {
            Divider()
            Button("Show All Menu Items") { MenuSettings.shared.showAll() }
        }
    }
}
