import PhotonCore
import SwiftUI

// Lightroom mode's Library menu items. Their keys (0–9, P, X, U, ⌘↑…) are shown in the titles
// rather than set as key equivalents, so typing in a text field never fires them; the keys
// themselves are handled in LibraryKeys.

/// Photo ▸ Set Rating / Set Flag / Set Color Label (also the filmstrip's context menu).
struct LibraryPhotoMenus: View {
    let model: LibraryModel
    /// Runs first (the filmstrip's context menu selects the photo it was opened on).
    var prepare: () -> Void = {}

    var body: some View {
        LRMenuContent(items: LRContextMenu.ratingFlagLabel(model, prepare: prepare))
    }
}

/// The Library menu: filters on and off, and the filter's criteria.
struct LibraryFilterMenu: View {
    let model: LibraryModel
    private var catalog: LibraryCatalog { model.catalog }
    private var f: LibraryFilter { catalog.filter }

    var body: some View {
        Button(catalog.filtersEnabled ? "✓ Enable Filters" : "Enable Filters") { model.toggleFilters() }
            .keyboardShortcut("l")
        Button("Find…") { catalog.focusSearch += 1 }.keyboardShortcut("f")
        Divider()
        Menu("Filter by Flag") {
            ForEach([PhotoFlag.pick, .none, .reject], id: \.self) { flag in
                Button(check(f.flags.contains(flag)) + (flag == .pick ? "Flagged" : flag.label)) {
                    model.updateFilter { $0.flags.formSymmetricDifference([flag]) }
                }
            }
            Divider()
            Button("Picks Only") { model.updateFilter { $0.flags = [.pick] } }
            Button("Picks and Unflagged") { model.updateFilter { $0.flags = [.pick, .none] } }
            Button("Any Flag") { model.updateFilter { $0.flags = [] } }
        }
        Menu("Filter by Rating") {
            ForEach(RatingOperator.allCases, id: \.self) { op in
                Button(check(f.ratingOperator == op && f.rating != nil) + "Rating \(op.symbol)") {
                    model.updateFilter { $0.ratingOperator = op; if $0.rating == nil { $0.rating = op == .atMost ? 5 : 1 } }
                }
            }
            Divider()
            ForEach(1...5, id: \.self) { n in
                Button(check(f.rating == n) + "\(f.ratingOperator.symbol) \(String(repeating: "★", count: n))") { model.updateFilter { $0.rating = n } }
            }
            Button(check(f.rating == 0 && f.ratingOperator == .exactly) + "Unrated") {
                model.updateFilter { $0.rating = 0; $0.ratingOperator = .exactly }
            }
            Divider()
            Button("Any Rating") { model.updateFilter { $0.rating = nil } }
        }
        Menu("Filter by Color Label") {
            ForEach(ColorLabel.allCases.filter { $0 != .none } + [.none], id: \.self) { l in
                Button(check(f.labels.contains(l)) + l.label) { model.updateFilter { $0.labels.formSymmetricDifference([l]) } }
            }
            Divider()
            Button("Any Label") { model.updateFilter { $0.labels = [] } }
        }
        Menu("Filter by Kind") {
            ForEach(PhotoKind.allCases, id: \.self) { k in
                Button(check(f.kinds.contains(k)) + k.label) { model.updateFilter { $0.kinds.formSymmetricDifference([k]) } }
            }
            Divider()
            Button("All Kinds") { model.updateFilter { $0.kinds = [] } }
        }
        Button("Clear Filter") { model.clearFilter() }.disabled(!f.hasCriteria)
    }

    private func check(_ on: Bool) -> String { on ? "✓ " : "" }
}

/// Edit ▸ Select by Flag / Rating / Color Label (among the photos the filter shows).
struct LibrarySelectMenus: View {
    let model: LibraryModel

    var body: some View {
        Menu("Select by Flag") {
            Button("Flagged") { model.selectWhere { $0.flag == .pick } }
            Button("Unflagged") { model.selectWhere { $0.flag == .none } }
            Button("Rejected") { model.selectWhere { $0.flag == .reject } }
        }
        Menu("Select by Rating") {
            ForEach(1...5, id: \.self) { n in
                Button("≥ \(String(repeating: "★", count: n))") { model.selectWhere { $0.rating >= n } }
            }
            Button("Unrated") { model.selectWhere { $0.rating == 0 } }
        }
        Menu("Select by Color Label") {
            ForEach(ColorLabel.allCases.filter { $0 != .none } + [.none], id: \.self) { l in
                Button(l.label) { model.selectWhere { $0.label == l } }
            }
        }
    }
}
