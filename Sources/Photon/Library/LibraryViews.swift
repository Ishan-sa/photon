import AppKit
import PhotonCore
import SwiftUI

extension ColorLabel {
    /// Lightroom's label colours, a little muted for the dark filmstrip.
    var color: Color {
        switch self {
        case .none: Color(white: 0.45)
        case .red: Color(red: 0.86, green: 0.25, blue: 0.24)
        case .yellow: Color(red: 0.93, green: 0.78, blue: 0.22)
        case .green: Color(red: 0.33, green: 0.70, blue: 0.33)
        case .blue: Color(red: 0.27, green: 0.52, blue: 0.90)
        case .purple: Color(red: 0.62, green: 0.40, blue: 0.82)
        }
    }
}

extension PhotoFlag {
    var symbol: String {
        switch self {
        case .pick: "flag.fill"
        case .none: "flag"
        case .reject: "flag.slash.fill"
        }
    }
}

/// Lightroom's on-canvas message after a rating, flag or label change.
struct LibraryToastView: View {
    let catalog: LibraryCatalog

    var body: some View {
        ZStack {
            if let t = catalog.toast {
                Text(t.text)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.12), lineWidth: 1))
                    .id(t.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: catalog.toast)
        .allowsHitTesting(false)
    }
}

/// A thumbnail's rating, flag and label, drawn over and under it like Lightroom's filmstrip.
struct LibraryBadges: ViewModifier {
    let metadata: LibraryMetadata
    let compact: Bool
    /// The stars move right, out of the way of a virtual copy's corner badge.
    var starsTrailing = false

    func body(content: Content) -> some View {
        content
            .opacity(metadata.flag == .reject ? 0.35 : 1)
            .overlay(alignment: .topLeading) {
                if metadata.flag != .none {
                    // pick: a white flag; rejected: Lightroom's black badge with a cross
                    Image(systemName: metadata.flag == .pick ? "flag.fill" : "xmark")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(metadata.flag == .pick ? Color.white : Color(red: 1, green: 0.45, blue: 0.4))
                        .frame(width: 9, height: 9)
                        .padding(3)
                        .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 3))
                        .padding(3)
                        .help(metadata.flag.label)
                }
            }
            .overlay(alignment: starsTrailing ? .bottomTrailing : .bottom) {
                if metadata.rating > 0 {
                    StarsView(rating: metadata.rating, size: compact ? 6 : 7)
                        .padding(.horizontal, 4).padding(.vertical, 2)
                        .background(Color.black.opacity(0.55), in: Capsule())
                        .padding(.bottom, 3).padding(.trailing, starsTrailing ? 3 : 0)
                }
            }
            .overlay(alignment: .bottom) {
                if metadata.label != .none {
                    Rectangle().fill(metadata.label.color).frame(height: 3)
                }
            }
    }
}

struct StarsView: View {
    let rating: Int
    var size: CGFloat = 7
    var body: some View {
        HStack(spacing: 1) {
            ForEach(0..<rating, id: \.self) { _ in
                Image(systemName: "star.fill").font(.system(size: size, weight: .bold))
            }
        }
        .foregroundStyle(.white)
    }
}

/// The filter bar above the filmstrip, Lightroom's "Filter:": flags, rating, colour labels, kind and
/// a file name text, with how many photos it shows. ⌘L turns it on and off; it's kept per folder.
struct LibraryFilterBar: View {
    @Bindable var model: LibraryModel
    @FocusState private var searching: Bool

    private var catalog: LibraryCatalog { model.catalog }
    private var f: LibraryFilter { catalog.filter }

    var body: some View {
        HStack(spacing: 10) {
            Text("Filter:").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            criteria.opacity(catalog.filtersEnabled ? 1 : 0.45)
            Spacer(minLength: 6)
            Text(countText).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                .fixedSize()
            if f.hasCriteria {
                Button { model.clearFilter() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Clear the filter")
            }
            Button { model.toggleFilters() } label: {
                Image(systemName: catalog.isFiltering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(catalog.isFiltering ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .help(catalog.filtersEnabled ? "Filters on: click or press ⌘L to show every photo" : "Filters off: click or press ⌘L to turn them on")
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .frame(minWidth: 0, maxWidth: .infinity)
        .background(Color(white: 0.1))
        .onChange(of: catalog.focusSearch) { searching = true }
    }

    private var countText: String {
        let all = model.items.count
        let shown = model.visibleItems.count
        let base = shown == all ? "\(all) photo\(all == 1 ? "" : "s")" : "\(shown) of \(all) photos"
        return catalog.showingQuickCollection ? "Quick Collection: " + base : base
    }

    @ViewBuilder private var criteria: some View {
        HStack(spacing: 2) {
            ForEach([PhotoFlag.pick, .none, .reject], id: \.self) { flag in
                chip(on: f.flags.contains(flag), help: flagHelp(flag)) {
                    model.updateFilter { $0.flags.formSymmetricDifference([flag]) }
                } label: {
                    Image(systemName: flag.symbol).font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(flag == .reject ? Color(white: 0.7) : .white)
                }
            }
        }
        separator
        HStack(spacing: 3) {
            Menu {
                ForEach(RatingOperator.allCases, id: \.self) { op in
                    Button(label(op)) { model.updateFilter { $0.ratingOperator = op; if $0.rating == nil { $0.rating = op == .atMost ? 5 : 1 } } }
                }
            } label: {
                Text(f.ratingOperator.symbol).font(.system(size: 11, weight: .semibold))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Rating is at least, at most or exactly")
            HStack(spacing: 1) {
                ForEach(1...5, id: \.self) { n in
                    Button {
                        model.updateFilter { $0.rating = $0.rating == n ? nil : n }
                    } label: {
                        Image(systemName: (f.rating ?? 0) >= n ? "star.fill" : "star")
                            .font(.system(size: 10))
                            .foregroundStyle((f.rating ?? 0) >= n ? Color.white : Color(white: 0.5))
                            .frame(width: 13, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Rating \(f.ratingOperator.symbol) \(n) star\(n == 1 ? "" : "s") (click again for any rating)")
                }
            }
            if f.rating == 0 {
                Text("unrated").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .contextMenu { Button("Unrated Only") { model.updateFilter { $0.rating = 0; $0.ratingOperator = .exactly } } }
        separator
        HStack(spacing: 4) {
            ForEach([ColorLabel.red, .yellow, .green, .blue, .purple, .none], id: \.self) { l in
                Button {
                    model.updateFilter { $0.labels.formSymmetricDifference([l]) }
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 2).fill(l == .none ? Color.clear : l.color).frame(width: 11, height: 11)
                        if l == .none {
                            RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.55), lineWidth: 1).frame(width: 10, height: 10)
                        }
                        if f.labels.contains(l) {
                            RoundedRectangle(cornerRadius: 3).stroke(Color.white, lineWidth: 1.5).frame(width: 15, height: 15)
                        }
                    }
                    .frame(width: 16, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(l == .none ? "Photos with no colour label" : "\(l.label) label")
            }
        }
        separator
        Menu {
            ForEach(PhotoKind.allCases, id: \.self) { k in
                Toggle(k.label, isOn: Binding(get: { f.kinds.contains(k) },
                                              set: { on in model.updateFilter { if on { $0.kinds.insert(k) } else { $0.kinds.remove(k) } } }))
            }
            if !f.kinds.isEmpty {
                Divider()
                Button("All Kinds") { model.updateFilter { $0.kinds = [] } }
            }
        } label: {
            Text(kindTitle).font(.system(size: 11))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("RAW, JPEG and other files, virtual copies or Photoshop-mode documents")
        TextField("File name", text: Binding(get: { f.text }, set: { v in model.updateFilter { $0.text = v } }))
            .textFieldStyle(.roundedBorder).controlSize(.small).font(.system(size: 11))
            .frame(width: 130)
            .focused($searching)
            .onSubmit { searching = false }
            .help("Show photos whose file name contains this (⌘F)")
    }

    private var kindTitle: String {
        f.kinds.isEmpty ? "Kind: All" : "Kind: " + PhotoKind.allCases.filter(f.kinds.contains).map(\.label).joined(separator: ", ")
    }

    private var separator: some View { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 14) }

    private func label(_ op: RatingOperator) -> String {
        switch op {
        case .atLeast: "Rating is greater than or equal to"
        case .atMost: "Rating is less than or equal to"
        case .exactly: "Rating is equal to"
        }
    }

    private func flagHelp(_ flag: PhotoFlag) -> String {
        switch flag {
        case .pick: "Picks"
        case .none: "Unflagged photos"
        case .reject: "Rejected photos"
        }
    }

    private func chip<L: View>(on: Bool, help: String, action: @escaping () -> Void, @ViewBuilder label: () -> L) -> some View {
        Button(action: action) {
            label()
                .frame(width: 20, height: 18)
                .background(on ? Color.accentColor.opacity(0.55) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
