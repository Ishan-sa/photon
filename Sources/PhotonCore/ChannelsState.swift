import Foundation

/// Which channels are selected (what the tools and commands change) and which show on the canvas:
/// the Channels panel's highlight and eyes. It belongs to the open document, not to its file.
///
/// Photoshop's rules: a click selects one channel and shows only it; ⇧ adds and removes others;
/// the composite row brings the colours back; an eye shows or hides its channel whatever is
/// selected. An alpha channel shown with colours lies over them in its own colour.
public struct ChannelsState: Equatable, Hashable, Sendable {
    public enum Row: Hashable, Sendable {
        /// RGB, or Gray in a Grayscale document.
        case composite
        /// Red, Green or Blue.
        case color(ColorChannels)
        case alpha(UUID)
    }

    /// The selected colour channels; `.all` is the composite.
    public private(set) var colors: ColorChannels = .all
    /// The selected alpha channels, in the order they were selected.
    public private(set) var alphas: [UUID] = []
    /// The colour channels that show.
    public private(set) var shownColors: ColorChannels = .all
    /// The alpha channels that show.
    public private(set) var shownAlphas: Set<UUID> = []

    /// A CMYK document's: Black is a channel beside the three (`follow`).
    public private(set) var ink = false

    /// The document's spot channels: they show unless their eye is off.
    public private(set) var spots: Set<UUID> = []

    public init(ink: Bool = false, spots: Set<UUID> = []) { self.ink = ink; self.spots = spots; shownAlphas = spots }
    public init(_ doc: PhotonDocument) {
        self.init(ink: doc.canvas.isCMYK, spots: Set(doc.spots.map(\.id)))
        if doc.canvas.isMultichannel, let first = doc.savedSelections.first { select(.alpha(first.id)) }        // it has no composite
    }
    /// Knows the channels `doc` has, when nothing is selected (`follow` otherwise).
    public func fits(_ doc: PhotonDocument) -> Bool { isDefault && ink == doc.canvas.isCMYK && spots == Set(doc.spots.map(\.id)) }

    /// Everything as a document opens: the composite selected and nothing else showing.
    public var isDefault: Bool { self == ChannelsState(ink: ink, spots: spots) }
    /// The picture is shown and edited as a whole (alpha overlays may still be on).
    public var isComposite: Bool { colors == .all && alphas.isEmpty }
    /// Some but not all colour channels are selected, and nothing else: edits go to those only.
    public var partialColors: ColorChannels? { alphas.isEmpty && colors != .all && !colors.isEmpty ? colors : nil }
    /// Only alpha channels are selected.
    public var targetsAlpha: Bool { colors.isEmpty && !alphas.isEmpty }
    /// The one alpha channel commands work on.
    public var alpha: UUID? { colors.isEmpty && alphas.count == 1 ? alphas[0] : nil }

    private func has(_ all: ColorChannels, _ c: ColorChannels) -> Bool { ink ? all.hasInk(c) : all.isSuperset(of: c) }
    private func toggled(_ all: ColorChannels, _ c: ColorChannels) -> ColorChannels { ink ? all.toggled(ink: c) : all.symmetricDifference(c) }

    public func isSelected(_ r: Row) -> Bool {
        switch r {
        case .composite: colors == .all
        case .color(let c): has(colors, c)
        case .alpha(let id): alphas.contains(id)
        }
    }

    public func isShown(_ r: Row) -> Bool {
        switch r {
        case .composite: shownColors == .all
        case .color(let c): has(shownColors, c)
        case .alpha(let id): shownAlphas.contains(id)
        }
    }

    /// A click on a row (its key does the same).
    public mutating func select(_ r: Row) {
        // the picture with a channel over it: selecting either leaves both eyes on
        let over = shownColors == .all && !shownAlphas.isEmpty
        switch r {
        case .composite:
            colors = .all; alphas = []
            if !over { shownColors = .all; shownAlphas = spots }
        case .color(let c):
            colors = c; alphas = []
            shownColors = c; shownAlphas = []
        case .alpha(let id):
            colors = []; alphas = [id]
            if !(over && shownAlphas.contains(id)) { shownColors = []; shownAlphas = [id] }
        }
    }

    /// ⇧-click: adds the row to the selection or takes it out (never the last one). What it adds
    /// shows; what it takes out goes from view with it.
    public mutating func extend(_ r: Row) {
        var s = self
        switch r {
        case .composite:
            if s.colors == .all { s.colors = []; s.shownColors = [] } else { s.colors = .all; s.shownColors = .all }
        case .color(let c):
            let out = has(s.colors, c)
            s.colors = toggled(s.colors, c)
            if has(s.shownColors, c) == out { s.shownColors = toggled(s.shownColors, c) }
        case .alpha(let id):
            if let i = s.alphas.firstIndex(of: id) { s.alphas.remove(at: i); s.shownAlphas.remove(id) } else { s.alphas.append(id); s.shownAlphas.insert(id) }
        }
        guard !s.colors.isEmpty || !s.alphas.isEmpty else { return }
        if s.shownColors.isEmpty, s.shownAlphas.isEmpty { return }
        self = s
    }

    /// A click in the eye column. The last channel that shows stays.
    public mutating func toggleEye(_ r: Row) {
        var s = self
        switch r {
        case .composite: s.shownColors = s.shownColors == .all ? [] : .all
        case .color(let c): s.shownColors = toggled(s.shownColors, c)
        case .alpha(let id): if s.shownAlphas.remove(id) == nil { s.shownAlphas.insert(id) }
        }
        guard !s.shownColors.isEmpty || !s.shownAlphas.isEmpty else { return }
        self = s
    }

    /// Back to the composite when alpha channels were selected (a layer was clicked).
    public mutating func selectPicture() { if !alphas.isEmpty { select(.composite) } }

    /// Forgets channels the document no longer has (deleted, undone; no Red in a Grayscale one).
    public mutating func follow(_ doc: PhotonDocument) {
        let there = Set(doc.savedSelections.map(\.id))
        let lost = !Set(alphas).isSubset(of: there)
        alphas.removeAll { !there.contains($0) }
        shownAlphas.formIntersection(there)
        let now = Set(doc.spots.map(\.id))
        if now != spots {
            if !shownColors.isEmpty { shownAlphas.formUnion(now.subtracting(spots)) }       // a new ink shows
            shownAlphas.subtract(spots.subtracting(now))
            spots = now
        }
        if ink != doc.canvas.isCMYK {                     // another mode: other channels
            ink = doc.canvas.isCMYK
            if !colors.isEmpty { colors = .all }
            if !shownColors.isEmpty { shownColors = .all }
        }
        if doc.canvas.isGray {
            if !colors.isEmpty { colors = .all }
            if !shownColors.isEmpty { shownColors = .all }
        }
        if colors.isEmpty, alphas.isEmpty { colors = .all }
        if lost, colors == .all, shownAlphas.isEmpty { shownColors = .all }
        if shownColors.isEmpty, shownAlphas.isEmpty { shownColors = colors.isEmpty ? .all : colors }
    }

    /// What the canvas draws: alpha channels in the document's order.
    public func view(in doc: PhotonDocument) -> ChannelsView {
        let on = doc.savedSelections.filter { shownAlphas.contains($0.id) }
        if shownColors.isEmpty, on.count == 1 { return ChannelsView(colors: [], grey: on[0], overlays: []) }
        return ChannelsView(colors: shownColors, grey: nil, overlays: on.filter { !$0.shown.isSpot }, spots: on.filter { $0.shown.isSpot })
    }
}

/// How the canvas shows a document's channels.
public struct ChannelsView: Equatable, Hashable, Sendable {
    public var colors: ColorChannels = .all
    /// One alpha channel on its own, in grey.
    public var grey: NamedSelection?
    /// Alpha channels in their colours, over the picture.
    public var overlays: [NamedSelection] = []
    /// Spot channels, printed over the picture (SpotChannels.swift).
    public var spots: [NamedSelection] = []
    public init(colors: ColorChannels = .all, grey: NamedSelection? = nil, overlays: [NamedSelection] = [], spots: [NamedSelection] = []) {
        self.colors = colors; self.grey = grey; self.overlays = overlays; self.spots = spots
    }
    /// The picture as it is.
    public var isPlain: Bool { colors == .all && grey == nil && overlays.isEmpty && spots.isEmpty }
}
