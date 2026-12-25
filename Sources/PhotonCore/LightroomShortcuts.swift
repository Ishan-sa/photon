import Foundation

// Lightroom mode's keyboard: every row of the Lightroom section of docs/shortcuts.md, as a table
// the app dispatches from, the ⌘/ help lists and the tests check against the doc.

/// Where a binding applies. More specific scopes win over less specific ones when both are active
/// (X rejects a photo, but in the crop overlay it swaps the crop's orientation).
public enum LRScope: String, CaseIterable, Sendable {
    /// A brush tool is in use (mask brush, eraser, Remove, heal, clone).
    case brush
    /// The Remove tool is in use.
    case remove
    /// The crop overlay is up.
    case crop
    /// A mask (layer) is selected.
    case masking
    /// Library module, Grid view.
    case grid
    /// Library module, any view.
    case library
    /// Map module.
    case map
    /// Book module.
    case book
    /// Slideshow module.
    case slideshow
    /// Print module.
    case print
    /// Web module.
    case web
    /// Anywhere in Lightroom mode.
    case global

    /// Lookup order: the most specific first.
    public static let priority: [LRScope] = [.brush, .remove, .crop, .masking, .grid, .library, .map, .book, .slideshow, .print, .web, .global]
}

/// A key with its modifiers, by hardware key code (Lightroom's keys sit in the same places
/// whatever the keyboard layout prints on them, and ⇧ doesn't change which key it is).
public struct LRKey: Hashable, Sendable, CustomStringConvertible {
    public var code: UInt16
    public var command = false
    public var option = false
    public var shift = false
    public var control = false

    public init(_ code: UInt16, command: Bool = false, option: Bool = false, shift: Bool = false, control: Bool = false) {
        self.code = code; self.command = command; self.option = option; self.shift = shift; self.control = control
    }

    public static func cmd(_ code: UInt16) -> LRKey { LRKey(code, command: true) }
    public static func shift(_ code: UInt16) -> LRKey { LRKey(code, shift: true) }
    public static func opt(_ code: UInt16) -> LRKey { LRKey(code, option: true) }

    public var description: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + (LRKeyCode.names[code] ?? "#\(code)")
    }
}

/// ANSI key codes used by the table.
public enum LRKeyCode {
    public static let a: UInt16 = 0, s: UInt16 = 1, d: UInt16 = 2, f: UInt16 = 3, h: UInt16 = 4, g: UInt16 = 5
    public static let z: UInt16 = 6, x: UInt16 = 7, c: UInt16 = 8, v: UInt16 = 9, b: UInt16 = 11, q: UInt16 = 12
    public static let w: UInt16 = 13, e: UInt16 = 14, r: UInt16 = 15, y: UInt16 = 16, t: UInt16 = 17
    public static let equal: UInt16 = 24, minus: UInt16 = 27, rightBracket: UInt16 = 30, o: UInt16 = 31
    public static let u: UInt16 = 32, leftBracket: UInt16 = 33, i: UInt16 = 34, p: UInt16 = 35, returnKey: UInt16 = 36
    public static let l: UInt16 = 37, j: UInt16 = 38, quote: UInt16 = 39, k: UInt16 = 40, backslash: UInt16 = 42
    public static let comma: UInt16 = 43, slash: UInt16 = 44, n: UInt16 = 45, m: UInt16 = 46, period: UInt16 = 47
    public static let tab: UInt16 = 48, space: UInt16 = 49, grave: UInt16 = 50, delete: UInt16 = 51, escape: UInt16 = 53
    public static let keypadPlus: UInt16 = 69, keypadMinus: UInt16 = 78, keypadEnter: UInt16 = 76
    public static let f5: UInt16 = 96, f6: UInt16 = 97, f7: UInt16 = 98, f8: UInt16 = 100, f12: UInt16 = 111
    public static let home: UInt16 = 115, end: UInt16 = 119, forwardDelete: UInt16 = 117
    public static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    /// Top-row and keypad digits.
    public static let digits: [UInt16] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
    public static let keypadDigits: [UInt16] = [82, 83, 84, 85, 86, 87, 88, 89, 91, 92]

    public static let names: [UInt16: String] = {
        var out: [UInt16: String] = [
            a: "A", s: "S", d: "D", f: "F", h: "H", g: "G", z: "Z", x: "X", c: "C", v: "V", b: "B", q: "Q", w: "W", e: "E",
            r: "R", y: "Y", t: "T", equal: "=", minus: "−", rightBracket: "]", o: "O", u: "U", leftBracket: "[", i: "I",
            p: "P", returnKey: "Return", l: "L", j: "J", quote: "'", k: "K", backslash: "\\", comma: ",", slash: "/",
            n: "N", m: "M", period: ".", tab: "Tab", space: "Space", grave: "`", delete: "Delete", escape: "Esc",
            keypadPlus: "+ (keypad)", keypadMinus: "− (keypad)", f5: "F5", f6: "F6", f7: "F7", f8: "F8", f12: "F12",
            home: "Home", end: "End", forwardDelete: "⌦", left: "←", right: "→", down: "↓", up: "↑",
        ]
        for (i, c) in digits.enumerated() { out[c] = "\(i)" }
        for (i, c) in keypadDigits.enumerated() { out[c] = "\(i) (keypad)" }
        return out
    }()
}

/// Everything a Lightroom-mode key does.
public enum LRAction: String, CaseIterable, Sendable {
    // views and panels
    case gridView, loupeView, compareView, surveyView, peopleView, develop, libraryModule, developModule, slideshowModule
    case mapModule, mapHybrid, mapRoad, mapSatellite, mapLight, mapDark, mapNextStyle, mapZoomIn, mapZoomOut, mapLock, mapFilterBar, mapInfo
    case mapSavedLocations, mapSearch, mapNextTrack, mapPreviousTrack, mapDelete
    case impromptuSlideshow, slideshowPlay, slideshowPreview, slideshowPDF, slideshowJPEG, slideshowVideo, slideshowGuides
    case printModule, print, printPhotos, printOne, pageSetup, printGuides, printRulers, printBleed, printMargins, printCells, printDimensions
    case firstPage, previousPage, nextPage, lastPage
    case webModule, webReload, webBrowser, webExport
    case bookModule, bookSave, bookMulti, bookSpread, bookSingle, bookGuides, bookAddPage, bookAddBlank, bookRemovePage, bookFirst, bookPrevious, bookNext, bookLast
    case toggleSidePanels, toggleAllPanels, toggleTopPanel, toggleFilmstrip, toggleLeftPanel, toggleRightPanel
    case toggleToolbar, lightsOut, fullScreenPreview, cycleScreenMode, cycleInfoOverlay, toggleInfoOverlay, shortcutsHelp
    // zoom and navigation
    case toggleZoom, spaceZoom, zoomIn, zoomOut, previousPhoto, nextPhoto, firstPhoto, lastPhoto
    // rating, flags, labels: handled by LibraryEdit.forKey (⇧ / Caps Lock move on)
    case libraryKey
    case quickCollection, showQuickCollection
    case saveQuickCollection, clearQuickCollection, quickCollectionTarget, newCollection
    // selection and library
    case selectAll, selectNone, virtualCopy, groupStack, unstack, toggleStack, stackTop, stackUp, stackDown, showInFinder, saveMetadata, find, filterBar
    case toggleFilters, addKeywords, editKeywords, rotateLeft, rotateRight, importPhotos, removePhoto
    case enhance
    case triggerCapture, toggleTetherBar, newShot
    // keyword sets and the keyword shortcut
    case keywordFromSet, nextKeywordSet, previousKeywordSet, toggleKeywordShortcut, setKeywordShortcut, enablePainting
    // develop
    case beforeAfter, beforeAfterLeftRight, beforeAfterTopBottom, beforeAfterSplit, clipping
    case copyAfterToBefore, copyBeforeToAfter, swapBeforeAfter
    case nextSlider, previousSlider, sliderUp, sliderDown, sliderUpLarge, sliderDownLarge
    case blackAndWhite, whiteBalanceSelector, autoTone, autoWhiteBalance, resetAll
    case cropOverlay, cropLockAspect, cropSwapOrientation, cropAutoStraighten, cropCycleGuide, cropCycleGuideOrientation
    case guidedUpright, removeTool, visualizeSpots, togglePins, maskingPanel, brushMask, linearMask, radialMask, rangeMask
    case maskOverlay, maskOverlayColor, brushSmaller, brushLarger, featherSmaller, featherLarger
    case newSnapshot, newPreset, copySettings, copySettingsDialog, pasteSettings, pasteFromPrevious
    case syncSettingsDialog, syncSettings, autoSync, undo, redo
    case targetToneCurve, targetHue, targetSaturation, targetLuminance, targetBWMix, targetOff
    // export and other apps
    case export, exportWithPrevious, editInPhotoshop, editInOtherApp
    // Photo ▸ Photo Merge (⇧: no dialog, the last settings)
    case photoMergeHDR, photoMergeHDRHeadless, photoMergePano, photoMergePanoHeadless

    /// Holding the key repeats it (steps); everything else fires once per press.
    public var repeats: Bool {
        [.zoomIn, .zoomOut, .mapZoomIn, .mapZoomOut, .previousPhoto, .nextPhoto, .previousPage, .nextPage, .sliderUp, .sliderDown, .sliderUpLarge, .sliderDownLarge,
         .brushSmaller, .brushLarger, .featherSmaller, .featherLarger, .undo, .redo, .libraryKey].contains(self)
    }
}

/// One binding: a key, what it does, and where.
public struct LRBinding: Hashable, Sendable {
    public var key: LRKey
    public var action: LRAction
    public var scope: LRScope
    /// ⇧ (and Caps Lock) don't change it: the rating, flag and label keys (⇧ moves on to the next photo).
    public var anyShift: Bool

    public init(_ key: LRKey, _ action: LRAction, _ scope: LRScope = .global, anyShift: Bool = false) {
        self.key = key; self.action = action; self.scope = scope; self.anyShift = anyShift
    }

    public func matches(_ k: LRKey) -> Bool {
        k.code == key.code && k.command == key.command && k.option == key.option && k.control == key.control
            && (anyShift || k.shift == key.shift)
    }

    /// Two bindings a key press couldn't tell apart in the same scope.
    public func collides(with o: LRBinding) -> Bool {
        scope == o.scope && key.code == o.key.code && key.command == o.key.command && key.option == o.key.option
            && key.control == o.key.control && (anyShift || o.anyShift || key.shift == o.key.shift)
    }
}

/// The doc's sections, in its order.
public enum LRSection: String, CaseIterable, Sendable {
    case views = "Views and panels"
    case zoom = "Zoom and navigation"
    case rating = "Rating, flags, labels"
    case library = "Selection and library"
    case develop = "Develop"
    case map = "Map"
    case book = "Book"
    case slideshow = "Slideshow"
    case print = "Print"
    case web = "Web"
    case export = "Export and other apps"
}

/// One row of docs/shortcuts.md: the keys as the doc writes them, the action, and its bindings.
/// Gesture rows (⌥-drag, double-click…) have no key bindings; the views handle them.
public struct LRRow: Sendable {
    public var keys: String
    public var title: String
    public var section: LRSection
    public var bindings: [LRBinding]

    public init(_ keys: String, _ title: String, _ section: LRSection, _ bindings: [LRBinding]) {
        self.keys = keys; self.title = title; self.section = section; self.bindings = bindings
    }

    public var isGesture: Bool { bindings.isEmpty }
}

public enum LRShortcuts {
    private typealias K = LRKeyCode

    public static let rows: [LRRow] = {
        func b(_ k: LRKey, _ a: LRAction, _ s: LRScope = .global) -> LRBinding { LRBinding(k, a, s) }
        func lib(_ k: LRKey) -> LRBinding { LRBinding(k, .libraryKey, .global, anyShift: true) }
        let digits = { (r: ClosedRange<Int>) in r.flatMap { [lib(LRKey(K.digits[$0])), lib(LRKey(K.keypadDigits[$0]))] } }
        return [
            // Views and panels
            LRRow("G", "Grid view (Library)", .views, [b(LRKey(K.g), .gridView)]),
            LRRow("E", "Loupe view", .views, [b(LRKey(K.e), .loupeView)]),
            LRRow("C", "Compare view", .views, [b(LRKey(K.c), .compareView)]),
            LRRow("N", "Survey view", .views, [b(LRKey(K.n), .surveyView)]),
            LRRow("O (Library)", "People view", .views, [b(LRKey(K.o), .peopleView, .library)]),
            LRRow("D", "Develop", .views, [b(LRKey(K.d), .develop)]),
            LRRow("⌥⌘1 / ⌥⌘2", "Library / Develop module", .views,
                  [b(LRKey(K.digits[1], command: true, option: true), .libraryModule),
                   b(LRKey(K.digits[2], command: true, option: true), .developModule)]),
            LRRow("⌥⌘3", "Map module", .views, [b(LRKey(K.digits[3], command: true, option: true), .mapModule)]),
            LRRow("⌥⌘4", "Book module", .views, [b(LRKey(K.digits[4], command: true, option: true), .bookModule)]),
            LRRow("⌥⌘5", "Slideshow module", .views, [b(LRKey(K.digits[5], command: true, option: true), .slideshowModule)]),
            LRRow("⌥⌘6", "Print module", .views, [b(LRKey(K.digits[6], command: true, option: true), .printModule)]),
            LRRow("⌥⌘7", "Web module", .views, [b(LRKey(K.digits[7], command: true, option: true), .webModule)]),
            LRRow("⌘Return", "Impromptu slideshow", .views, [b(.cmd(K.returnKey), .impromptuSlideshow)]),
            LRRow("Tab", "Hide/show side panels", .views, [b(LRKey(K.tab), .toggleSidePanels)]),
            LRRow("⇧Tab", "Hide/show all panels", .views, [b(.shift(K.tab), .toggleAllPanels)]),
            LRRow("F5", "Top panel (module picker)", .views, [b(LRKey(K.f5), .toggleTopPanel)]),
            LRRow("F6", "Filmstrip", .views, [b(LRKey(K.f6), .toggleFilmstrip)]),
            LRRow("F7 / F8", "Left / right panels", .views, [b(LRKey(K.f7), .toggleLeftPanel), b(LRKey(K.f8), .toggleRightPanel)]),
            LRRow("T", "Toolbar", .views, [b(LRKey(K.t), .toggleToolbar)]),
            LRRow("L", "Lights out (cycle)", .views, [b(LRKey(K.l), .lightsOut)]),
            LRRow("F", "Full-screen preview", .views, [b(LRKey(K.f), .fullScreenPreview)]),
            LRRow("⇧F", "Cycle screen modes", .views, [b(.shift(K.f), .cycleScreenMode)]),
            LRRow("I / ⌘I", "Cycle info overlay / show info overlay", .views,
                  [b(LRKey(K.i), .cycleInfoOverlay), b(.cmd(K.i), .toggleInfoOverlay)]),
            LRRow("⌘/", "Module shortcuts help", .views, [b(.cmd(K.slash), .shortcutsHelp)]),

            // Zoom and navigation
            LRRow("Z or Space", "Toggle zoom (fit ↔ 1:1); on a video in Loupe, Space plays or pauses", .zoom, [b(LRKey(K.z), .toggleZoom), b(LRKey(K.space), .spaceZoom)]),
            LRRow("⌘= / ⌘−", "Zoom in / out", .zoom,
                  [b(.cmd(K.equal), .zoomIn), b(.cmd(K.minus), .zoomOut), b(LRKey(K.equal, command: true, shift: true), .zoomIn)]),
            LRRow("Space-drag", "Pan", .zoom, []),
            LRRow("← / →", "Previous / next photo", .zoom, [b(LRKey(K.left), .previousPhoto), b(LRKey(K.right), .nextPhoto)]),
            LRRow("⌘← / ⌘→", "Previous / next photo (Develop)", .zoom, [b(.cmd(K.left), .previousPhoto), b(.cmd(K.right), .nextPhoto)]),
            LRRow("Home / End", "First / last photo", .zoom, [b(LRKey(K.home), .firstPhoto), b(LRKey(K.end), .lastPhoto)]),

            // Rating, flags, labels (LibraryEdit.forKey has the meaning of each)
            LRRow("0–5", "Rating none–5 stars", .rating, digits(0...5)),
            LRRow("] / [", "Increase / decrease rating", .rating, [b(LRKey(K.rightBracket), .libraryKey), b(LRKey(K.leftBracket), .libraryKey)]),
            LRRow("P", "Pick", .rating, [lib(LRKey(K.p))]),
            LRRow("X", "Reject", .rating, [lib(LRKey(K.x))]),
            LRRow("U", "Unflag", .rating, [lib(LRKey(K.u))]),
            LRRow("\\`", "Toggle pick", .rating, [lib(LRKey(K.grave))]),
            LRRow("⌘↑ / ⌘↓", "Raise / lower flag status", .rating, [lib(.cmd(K.up)), lib(.cmd(K.down))]),
            LRRow("6 / 7 / 8 / 9", "Red / yellow / green / blue label", .rating, digits(6...9)),
            LRRow("⇧+rating/flag/label key", "Set and move to the next photo", .rating, []),
            LRRow("Caps Lock", "Auto-advance after rating/flagging", .rating, []),
            LRRow("B", "Add to Quick Collection (or the target collection)", .rating, [b(LRKey(K.b), .quickCollection)]),
            LRRow("⌘B", "Show Quick Collection", .rating, [b(.cmd(K.b), .showQuickCollection)]),
            LRRow("⌥⌘B", "Save Quick Collection", .rating, [b(LRKey(K.b, command: true, option: true), .saveQuickCollection)]),
            LRRow("⇧⌘B", "Clear Quick Collection", .rating, [b(LRKey(K.b, command: true, shift: true), .clearQuickCollection)]),
            LRRow("⌥⇧⌘B", "Set Quick Collection as target collection", .rating,
                  [b(LRKey(K.b, command: true, option: true, shift: true), .quickCollectionTarget)]),

            // Selection and library
            LRRow("⌘A", "Select all", .library, [b(.cmd(K.a), .selectAll)]),
            LRRow("⌘D", "Select none", .library, [b(.cmd(K.d), .selectNone)]),
            LRRow("⌘'", "Create virtual copy", .library, [b(.cmd(K.quote), .virtualCopy)]),
            LRRow("⌘G / ⇧⌘G", "Group into stack / unstack", .library,
                  [b(.cmd(K.g), .groupStack), b(LRKey(K.g, command: true, shift: true), .unstack)]),
            LRRow("S", "Collapse/expand stack", .library, [b(LRKey(K.s), .toggleStack)]),
            LRRow("⇧S", "Move to top of stack", .library, [b(.shift(K.s), .stackTop)]),
            LRRow("⇧[ / ⇧]", "Move up / down in stack", .library, [b(.shift(K.leftBracket), .stackUp), b(.shift(K.rightBracket), .stackDown)]),
            LRRow("⌘R", "Show in Finder", .library, [b(.cmd(K.r), .showInFinder)]),
            LRRow("⌘S", "Save metadata to file", .library, [b(.cmd(K.s), .saveMetadata)]),
            LRRow("⌃⌥I", "Enhance… (Denoise, Raw Details, Super Resolution)", .library, [b(LRKey(K.i, option: true, control: true), .enhance)]),
            LRRow("⌘F", "Find (library filter text)", .library, [b(.cmd(K.f), .find)]),
            LRRow("\\", "Library filter bar (Grid)", .library, [b(LRKey(K.backslash), .filterBar, .grid)]),
            LRRow("⌘L", "Enable/disable filters", .library, [b(.cmd(K.l), .toggleFilters)]),
            LRRow("⌘K / ⇧⌘K", "Add / edit keywords", .library,
                  [b(.cmd(K.k), .addKeywords), b(LRKey(K.k, command: true, shift: true), .editKeywords)]),
            LRRow("⌥1–⌥9", "Add keyword 1–9 of the keyword set (again: remove it)", .library,
                  (1...9).flatMap { [b(.opt(K.digits[$0]), .keywordFromSet, .library), b(.opt(K.keypadDigits[$0]), .keywordFromSet, .library)] }),
            LRRow("⌥0 / ⌥⇧0", "Next / previous keyword set", .library,
                  [b(.opt(K.digits[0]), .nextKeywordSet, .library), b(LRKey(K.digits[0], option: true, shift: true), .previousKeywordSet, .library)]),
            LRRow("⇧K", "Add / remove the keyword shortcut", .library, [b(.shift(K.k), .toggleKeywordShortcut, .library)]),
            LRRow("⌥⇧⌘K", "Set keyword shortcut", .library, [b(LRKey(K.k, command: true, option: true, shift: true), .setKeywordShortcut, .library)]),
            LRRow("⌥⌘K", "Enable painting (the Grid's Painter)", .library, [b(LRKey(K.k, command: true, option: true), .enablePainting, .library)]),
            LRRow("⌘[ / ⌘]", "Rotate left / right", .library, [b(.cmd(K.leftBracket), .rotateLeft), b(.cmd(K.rightBracket), .rotateRight)]),
            LRRow("⇧⌘I", "Import", .library, [b(LRKey(K.i, command: true, shift: true), .importPhotos)]),
            LRRow("F12", "Trigger tethered capture", .library, [b(LRKey(K.f12), .triggerCapture)]),
            LRRow("⌘T / ⇧⌘T", "Tethered capture: hide/show the bar / new shot", .library, [b(.cmd(K.t), .toggleTetherBar), b(LRKey(K.t, command: true, shift: true), .newShot)]),
            LRRow("⌘N", "New collection (Library)", .library, [b(.cmd(K.n), .newCollection, .grid)]),
            LRRow("Delete", "Remove photo", .library, [b(LRKey(K.delete), .removePhoto), b(LRKey(K.forwardDelete), .removePhoto)]),
            LRRow("Photo drag (Grid / filmstrip)", "Custom order: the sort becomes User Order", .library, []),

            // Develop
            LRRow("\\", "Before / after", .develop, [b(LRKey(K.backslash), .beforeAfter)]),
            LRRow("Y", "Before/after left-right", .develop, [b(LRKey(K.y), .beforeAfterLeftRight)]),
            LRRow("⌥Y", "Before/after top-bottom", .develop, [b(.opt(K.y), .beforeAfterTopBottom)]),
            LRRow("⇧Y", "Before/after split screen", .develop, [b(.shift(K.y), .beforeAfterSplit)]),
            LRRow("⌥⇧⌘← / ⌥⇧⌘→", "Copy After's settings to Before / Before's to After", .develop,
                  [b(LRKey(K.left, command: true, option: true, shift: true), .copyAfterToBefore),
                   b(LRKey(K.right, command: true, option: true, shift: true), .copyBeforeToAfter)]),
            LRRow("⌥⇧⌘↑", "Swap Before and After settings", .develop, [b(LRKey(K.up, command: true, option: true, shift: true), .swapBeforeAfter)]),
            LRRow("J", "Clipping indicators", .develop, [b(LRKey(K.j), .clipping)]),
            LRRow("⌥-drag slider", "Clipping preview (Exposure, Whites, Blacks, sharpening, masking)", .develop, []),
            LRRow("Double-click slider name", "Reset slider", .develop, []),
            LRRow("⇧-double-click slider", "Auto value (Whites/Blacks)", .develop, []),
            LRRow("Tab / ⇧Tab (after clicking a value)", "Type into the next / previous slider's value", .develop, []),
            LRRow("↑ / ↓ (after clicking a value)", "Step the value (⇧ for ten steps)", .develop, []),
            LRRow(". / ,", "Next / previous Basic slider", .develop, [b(LRKey(K.period), .nextSlider), b(LRKey(K.comma), .previousSlider)]),
            LRRow("= / − (⇧ for larger)", "Increase / decrease the selected slider", .develop,
                  [b(LRKey(K.equal), .sliderUp), b(LRKey(K.minus), .sliderDown),
                   b(.shift(K.equal), .sliderUpLarge), b(.shift(K.minus), .sliderDownLarge),
                   b(LRKey(K.keypadPlus), .sliderUp), b(LRKey(K.keypadMinus), .sliderDown),
                   b(.shift(K.keypadPlus), .sliderUpLarge), b(.shift(K.keypadMinus), .sliderDownLarge)]),
            LRRow("V", "Convert to black and white", .develop, [b(LRKey(K.v), .blackAndWhite)]),
            LRRow("W", "White balance selector", .develop, [b(LRKey(K.w), .whiteBalanceSelector)]),
            LRRow("⌥⇧⌘T", "Targeted adjustment: tone curve", .develop, [b(LRKey(K.t, command: true, option: true, shift: true), .targetToneCurve)]),
            LRRow("⌥⇧⌘H / ⌥⇧⌘S / ⌥⇧⌘L", "Targeted adjustment: hue / saturation / luminance", .develop,
                  [b(LRKey(K.h, command: true, option: true, shift: true), .targetHue),
                   b(LRKey(K.s, command: true, option: true, shift: true), .targetSaturation),
                   b(LRKey(K.l, command: true, option: true, shift: true), .targetLuminance)]),
            LRRow("⌥⇧⌘G", "Targeted adjustment: B&W mix", .develop, [b(LRKey(K.g, command: true, option: true, shift: true), .targetBWMix)]),
            LRRow("⌥⇧⌘N", "Targeted adjustment off", .develop, [b(LRKey(K.n, command: true, option: true, shift: true), .targetOff)]),
            LRRow("Double-click or ⌥-click group label", "Reset group (Tone, Presence, Sharpening…)", .develop, []),
            LRRow("⌘-click / ⌥-click panel header", "Expand or collapse all panels / solo mode", .develop, []),
            LRRow("⌘U", "Auto tone", .develop, [b(.cmd(K.u), .autoTone)]),
            LRRow("⇧⌘U", "Auto white balance", .develop, [b(LRKey(K.u, command: true, shift: true), .autoWhiteBalance)]),
            LRRow("⇧⌘R", "Reset all settings", .develop, [b(LRKey(K.r, command: true, shift: true), .resetAll)]),
            LRRow("R", "Crop overlay", .develop, [b(LRKey(K.r), .cropOverlay)]),
            LRRow("A", "Crop: lock aspect", .develop, [b(LRKey(K.a), .cropLockAspect, .crop)]),
            LRRow("X", "Crop: swap orientation", .develop, [b(LRKey(K.x), .cropSwapOrientation, .crop)]),
            LRRow("⇧A", "Crop: auto straighten", .develop, [b(.shift(K.a), .cropAutoStraighten, .crop)]),
            LRRow("⌘-drag (crop)", "Straighten tool", .develop, []),
            LRRow("O", "Crop: cycle guide overlays", .develop, [b(LRKey(K.o), .cropCycleGuide, .crop)]),
            LRRow("⇧O", "Crop: cycle guide overlay orientation", .develop, [b(.shift(K.o), .cropCycleGuideOrientation, .crop)]),
            LRRow("⇧T", "Guided Upright", .develop, [b(.shift(K.t), .guidedUpright)]),
            LRRow("Q", "Remove / spot healing", .develop, [b(LRKey(K.q), .removeTool)]),
            LRRow("A (Remove)", "Visualize Spots", .develop, [b(LRKey(K.a), .visualizeSpots, .remove)]),
            LRRow("H", "Hide/show spot pins", .develop, [b(LRKey(K.h), .togglePins)]),
            LRRow("Pin click / drag (masking)", "Select that mask / move it (right-click: Duplicate, Invert, Delete…)", .develop, []),
            LRRow("⇧W", "Masking panel", .develop, [b(.shift(K.w), .maskingPanel)]),
            LRRow("K", "Brush mask", .develop, [b(LRKey(K.k), .brushMask)]),
            LRRow("M", "Linear gradient mask", .develop, [b(LRKey(K.m), .linearMask)]),
            LRRow("⇧M", "Radial gradient mask", .develop, [b(.shift(K.m), .radialMask)]),
            LRRow("⇧J", "Range mask", .develop, [b(.shift(K.j), .rangeMask)]),
            LRRow("O (masking)", "Mask overlay", .develop, [b(LRKey(K.o), .maskOverlay, .masking)]),
            LRRow("⇧O", "Cycle mask overlay colour", .develop, [b(.shift(K.o), .maskOverlayColor, .masking)]),
            LRRow("[ / ]", "Brush size", .develop, [b(LRKey(K.leftBracket), .brushSmaller, .brush), b(LRKey(K.rightBracket), .brushLarger, .brush)]),
            LRRow("⇧[ / ⇧]", "Brush feather", .develop,
                  [b(.shift(K.leftBracket), .featherSmaller, .brush), b(.shift(K.rightBracket), .featherLarger, .brush)]),
            LRRow("⌥ (brush)", "Erase", .develop, []),
            LRRow("⌘N", "New snapshot", .develop, [b(.cmd(K.n), .newSnapshot)]),
            LRRow("⇧⌘N", "New preset", .develop, [b(LRKey(K.n, command: true, shift: true), .newPreset)]),
            LRRow("⌘C / ⇧⌘C", "Copy settings / copy settings (dialog)", .develop,
                  [b(.cmd(K.c), .copySettings), b(LRKey(K.c, command: true, shift: true), .copySettingsDialog)]),
            LRRow("⌘V", "Paste settings", .develop, [b(.cmd(K.v), .pasteSettings)]),
            LRRow("⌥⌘V", "Paste from previous", .develop, [b(LRKey(K.v, command: true, option: true), .pasteFromPrevious)]),
            LRRow("⇧⌘S", "Sync settings (dialog)", .develop, [b(LRKey(K.s, command: true, shift: true), .syncSettingsDialog)]),
            LRRow("⌥⌘S", "Sync settings (no dialog)", .develop, [b(LRKey(K.s, command: true, option: true), .syncSettings)]),
            LRRow("⌥⇧⌘A", "Auto Sync on / off", .develop, [b(LRKey(K.a, command: true, option: true, shift: true), .autoSync)]),
            LRRow("⌘Z / ⇧⌘Z", "Undo / redo", .develop, [b(.cmd(K.z), .undo), b(LRKey(K.z, command: true, shift: true), .redo)]),

            // Map
            LRRow("⌘1 / ⌘2 / ⌘3", "Hybrid / Road Map / Satellite", .map, [b(.cmd(K.digits[1]), .mapHybrid, .map), b(.cmd(K.digits[2]), .mapRoad, .map), b(.cmd(K.digits[3]), .mapSatellite, .map)]),
            LRRow("⌘5 / ⌘6", "Light / Dark", .map, [b(.cmd(K.digits[5]), .mapLight, .map), b(.cmd(K.digits[6]), .mapDark, .map)]),
            LRRow("S", "Next map style", .map, [b(LRKey(K.s), .mapNextStyle, .map)]),
            LRRow("⌘= / ⌘−", "Zoom in / out", .map, [b(.cmd(K.equal), .mapZoomIn, .map), b(.cmd(K.minus), .mapZoomOut, .map)]),
            LRRow("⌘K", "Lock markers", .map, [b(.cmd(K.k), .mapLock, .map)]),
            LRRow("Delete", "Remove the location (never the photo)", .map, [b(LRKey(K.delete), .mapDelete, .map), b(LRKey(K.forwardDelete), .mapDelete, .map)]),
            LRRow("\\", "Location Filter", .map, [b(LRKey(K.backslash), .mapFilterBar, .map)]),
            LRRow("⌘F", "Search Map", .map, [b(.cmd(K.f), .mapSearch, .map)]),
            LRRow("I", "Map Info", .map, [b(LRKey(K.i), .mapInfo, .map)]),
            LRRow("O", "Saved location overlay", .map, [b(LRKey(K.o), .mapSavedLocations, .map)]),
            LRRow("⌥⌘T / ⌥⇧⌘T", "Next / previous track of a tracklog", .map, [b(LRKey(K.t, command: true, option: true), .mapNextTrack, .map), b(LRKey(K.t, command: true, option: true, shift: true), .mapPreviousTrack, .map)]),

            // Book
            LRRow("⌘E / ⌘R / ⌘T", "Multi-page / spread / single page view", .book, [b(.cmd(K.e), .bookMulti, .book), b(.cmd(K.r), .bookSpread, .book), b(.cmd(K.t), .bookSingle, .book)]),
            LRRow("⌘← / ⌘→", "Previous / next page", .book, [b(.cmd(K.left), .bookPrevious, .book), b(.cmd(K.right), .bookNext, .book)]),
            LRRow("⇧⌘← / ⇧⌘→", "First / last page", .book, [b(LRKey(K.left, command: true, shift: true), .bookFirst, .book), b(LRKey(K.right, command: true, shift: true), .bookLast, .book)]),
            LRRow("⇧⌘N", "Add page", .book, [b(LRKey(K.n, command: true, shift: true), .bookAddPage, .book)]),
            LRRow("⌥⇧⌘N", "Add blank page", .book, [b(LRKey(K.n, command: true, option: true, shift: true), .bookAddBlank, .book)]),
            LRRow("⇧⌘Delete", "Remove page", .book, [b(LRKey(K.delete, command: true, shift: true), .bookRemovePage, .book)]),
            LRRow("⌘S", "Create saved book", .book, [b(.cmd(K.s), .bookSave, .book)]),
            LRRow("⇧⌘H", "Hide/show guides", .book, [b(LRKey(K.h, command: true, shift: true), .bookGuides, .book)]),

            // Slideshow
            LRRow("Return", "Play slideshow", .slideshow, [b(LRKey(K.returnKey), .slideshowPlay, .slideshow)]),
            LRRow("⌥Return", "Preview slideshow", .slideshow, [b(.opt(K.returnKey), .slideshowPreview, .slideshow)]),
            LRRow("⌘J", "Export PDF slideshow", .slideshow, [b(.cmd(K.j), .slideshowPDF, .slideshow)]),
            LRRow("⇧⌘J", "Export JPEG slideshow", .slideshow, [b(LRKey(K.j, command: true, shift: true), .slideshowJPEG, .slideshow)]),
            LRRow("⌥⌘J", "Export video slideshow", .slideshow, [b(LRKey(K.j, command: true, option: true), .slideshowVideo, .slideshow)]),
            LRRow("⇧⌘H", "Hide/show guides", .slideshow, [b(LRKey(K.h, command: true, shift: true), .slideshowGuides, .slideshow)]),

            // Print
            LRRow("⌘P", "Print: opens the module, and in it the print dialog", .print, [b(.cmd(K.p), .printPhotos), b(.cmd(K.p), .print, .print)]),
            LRRow("⌥⌘P", "Print one copy, no dialog", .print, [b(LRKey(K.p, command: true, option: true), .printOne, .print)]),
            LRRow("⇧⌘P", "Page Setup", .print, [b(LRKey(K.p, command: true, shift: true), .pageSetup, .print)]),
            LRRow("⌘← / ⌘→", "Previous / next page", .print, [b(.cmd(K.left), .previousPage, .print), b(.cmd(K.right), .nextPage, .print)]),
            LRRow("⇧⌘← / ⇧⌘→", "First / last page", .print, [b(LRKey(K.left, command: true, shift: true), .firstPage, .print), b(LRKey(K.right, command: true, shift: true), .lastPage, .print)]),
            LRRow("⇧⌘H", "Hide/show guides", .print, [b(LRKey(K.h, command: true, shift: true), .printGuides, .print)]),
            LRRow("⌘R", "Hide/show rulers", .print, [b(.cmd(K.r), .printRulers, .print)]),
            LRRow("⇧⌘J", "Hide/show page bleed", .print, [b(LRKey(K.j, command: true, shift: true), .printBleed, .print)]),
            LRRow("⇧⌘M", "Hide/show margins and gutters", .print, [b(LRKey(K.m, command: true, shift: true), .printMargins, .print)]),
            LRRow("⇧⌘K", "Hide/show image cells", .print, [b(LRKey(K.k, command: true, shift: true), .printCells, .print)]),
            LRRow("⇧⌘U", "Hide/show dimensions", .print, [b(LRKey(K.u, command: true, shift: true), .printDimensions, .print)]),

            // Web
            LRRow("⌘R", "Reload the web gallery", .web, [b(.cmd(K.r), .webReload, .web)]),
            LRRow("⌥⌘P", "Preview in browser", .web, [b(LRKey(K.p, command: true, option: true), .webBrowser, .web)]),
            LRRow("⌘J", "Export web gallery", .web, [b(.cmd(K.j), .webExport, .web)]),

            // Export and other apps
            LRRow("⇧⌘E", "Export", .export, [b(LRKey(K.e, command: true, shift: true), .export)]),
            LRRow("⌥⇧⌘E", "Export with previous", .export, [b(LRKey(K.e, command: true, option: true, shift: true), .exportWithPrevious)]),
            LRRow("⌘E", "Edit in Photoshop (here: Compose)", .export, [b(.cmd(K.e), .editInPhotoshop)]),
            LRRow("⌥⌘E", "Edit in other application", .export, [b(LRKey(K.e, command: true, option: true), .editInOtherApp)]),
            LRRow("⌃H", "Photo Merge ▸ HDR", .export, [b(LRKey(K.h, control: true), .photoMergeHDR)]),
            LRRow("⇧⌃H", "Photo Merge ▸ HDR (no dialog, last settings)", .export, [b(LRKey(K.h, shift: true, control: true), .photoMergeHDRHeadless)]),
            LRRow("⌃M", "Photo Merge ▸ Panorama", .export, [b(LRKey(K.m, control: true), .photoMergePano)]),
            LRRow("⇧⌃M", "Photo Merge ▸ Panorama (no dialog, last settings)", .export, [b(LRKey(K.m, shift: true, control: true), .photoMergePanoHeadless)]),
        ]
    }()

    public static var bindings: [LRBinding] { rows.flatMap(\.bindings) }

    /// The binding a key press means where `active` scopes apply (the most specific wins).
    public static func binding(for key: LRKey, active: Set<LRScope>) -> LRBinding? {
        for scope in LRScope.priority where active.contains(scope) || scope == .global {
            if let hit = table[scope]?.first(where: { $0.matches(key) }) { return hit }
        }
        return nil
    }

    public static func action(for key: LRKey, active: Set<LRScope>) -> LRAction? { binding(for: key, active: active)?.action }

    private static let table: [LRScope: [LRBinding]] = Dictionary(grouping: bindings, by: \.scope)

    /// Pairs of bindings a key press couldn't tell apart (the tests want none).
    public static func collisions() -> [(LRBinding, LRBinding)] {
        let all = bindings
        var out: [(LRBinding, LRBinding)] = []
        for i in all.indices { for j in all.indices where j > i && all[i].collides(with: all[j]) { out.append((all[i], all[j])) } }
        return out
    }
}
