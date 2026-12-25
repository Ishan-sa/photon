import PhotonCore
import SwiftUI

/// The Menus side of the Keyboard Shortcuts and Menus dialog: an eye and a colour for each command.
@MainActor @Observable final class MenusModel {
    let sets = NamedSetModel(store: MenuLayout.store())
    var search = ""
    var open: Set<String> = ["File"]

    enum Row: Identifiable {
        case menu(String), submenu([String]), command(PSCommand)
        var id: String {
            switch self {
            case .menu(let t): "menu " + t
            case .submenu(let p): "submenu " + p.joined(separator: "/")
            case .command(let c): c.id
            }
        }
    }

    private var query: String { search.trimmingCharacters(in: .whitespaces).lowercased() }
    func isOpen(_ menu: String) -> Bool { !query.isEmpty || open.contains(menu) }

    var rows: [Row] {
        let q = query
        var out: [Row] = [], menu = "", sub: [String] = [], seen: Set<String> = []
        for c in PSCommandTable.commands(.menus) where q.isEmpty || c.place.lowercased().contains(q) {
            if c.path[0] != menu { menu = c.path[0]; sub = [menu]; out.append(.menu(menu)) }
            guard isOpen(menu) else { continue }
            if c.path != sub {
                sub = c.path
                let r = Row.submenu(sub)
                if sub.count > 1, seen.insert(r.id).inserted { out.append(r) }
            }
            out.append(.command(c))
        }
        return out
    }

    /// true: all of them show; nil: some.
    func shows(_ ids: [String]) -> Bool? {
        let n = ids.filter { !sets.value.hidden.contains($0) }.count
        return n == 0 ? false : n == ids.count ? true : nil
    }
    func flip(_ ids: [String]) { let on = shows(ids) != true; sets.change { $0.show(on, ids) } }
}

struct MenusPane: View {
    @Bindable var model: MenusModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Menu For: Compose's Menus")
                Spacer()
                TextField("Search commands", text: $model.search).textFieldStyle(.roundedBorder).frame(width: 220)
            }
            NamedSetRow(model: model.sets)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    let rows = model.rows
                    Section {
                        ForEach(rows) { row($0) }
                        if rows.isEmpty { Text("Nothing matches “\(model.search)”.").foregroundStyle(.secondary).padding(12) }
                    } header: { heading }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(Rectangle().strokeBorder(Color(nsColor: .separatorColor)))
            .frame(height: 400)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let p = model.sets.problem {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(p).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("A hidden command keeps its shortcut. Show All Menu Items, at the bottom of its menu, brings it back for the next look.").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
        }
    }

    private var heading: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Application Menu Command")
                Spacer()
                Text("Visibility").frame(width: 70)
                Text("Color").frame(width: 130, alignment: .leading)
            }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 5)
            Divider()
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    @ViewBuilder private func row(_ r: MenusModel.Row) -> some View {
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
        case .submenu(let p):
            let ids = MenuLayout.commands(in: p).map(\.id)
            line(p.dropFirst().joined(separator: " ▸ "), indent: 26, ids) { EmptyView() }.foregroundStyle(.secondary)
        case .command(let c):
            line(c.title, indent: c.path.count > 1 ? 42 : 26, [c.id]) { color(c.id) }
        }
    }

    private func line(_ title: String, indent: CGFloat, _ ids: [String], @ViewBuilder _ color: () -> some View) -> some View {
        let on = model.shows(ids)
        return HStack(spacing: 0) {
            Text(title).foregroundStyle(on == false ? .secondary : .primary)
            Spacer(minLength: 12)
            Button { model.flip(ids) } label: {
                Image(systemName: on == false ? "eye.slash" : "eye").foregroundStyle(on == true ? Color.primary : Color.secondary)
                    .frame(width: 70, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(on == false ? "Show it in the menu" : "Hide it from the menu")
            .accessibilityLabel(title).accessibilityValue(on == false ? "Hidden" : on == nil ? "Partly hidden" : "Visible")
            HStack { color() }.frame(width: 130, alignment: .leading)
        }
        .padding(.leading, indent).padding(.trailing, 10).frame(height: 24)
    }

    private func color(_ id: String) -> some View {
        let now = model.sets.value.colors[id]
        return HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(now.map { Color(.sRGB, red: $0.rgb.r, green: $0.rgb.g, blue: $0.rgb.b) } ?? .clear)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.secondary.opacity(now == nil ? 0.35 : 0), lineWidth: 1))
                .frame(width: 12, height: 12)
            Picker("", selection: Binding(get: { now }, set: { c in model.sets.change { $0.color(c, [id]) } })) {
                Text("None").tag(MenuColor?.none)
                ForEach(MenuColor.allCases, id: \.self) { Text($0.label).tag(MenuColor?.some($0)) }
            }
            .labelsHidden().controlSize(.small).fixedSize()
        }
    }
}
