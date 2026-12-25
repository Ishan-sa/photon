import AppKit
import CoreImage
import PhotonCore
import SwiftUI

@main
struct PhotonApp: App {
    private let harnessGuard: Void = HarnessGuard.check()       // first: the ones below read settings
    private let quietRun: Void = QuietRun.start()                // before the app object can bring itself to the front
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = LibraryModel()

    var body: some Scene {
        // one main window, like Lightroom: every window would share the same photos and view state
        Window("Photon", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 1000, minHeight: 640)
                .onAppear {
                    AppDelegate.model = model
                    model.refreshEngines()
                    NotificationCenter.default.addObserver(forName: .photonEnginesChanged, object: nil, queue: .main) { _ in
                        MainActor.assumeIsolated { model.refreshEngines() }
                    }
                    DocumentSession.shared.library = model
                    if !AppDelegate.pendingURLs.isEmpty {
                        model.open(urls: AppDelegate.pendingURLs); AppDelegate.pendingURLs = []
                    } else if !Debug.run(model) {
                        model.reopenLast()
                    }
                    DispatchQueue.main.async { DocumentSession.shared.offerRecovery() }
                }
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            StudioCommands(model: model)
            WorkspaceCommands()
        }
        Settings { SettingsView() }
    }

}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var model: LibraryModel?
    /// Files handed over by Finder (Open With, dropped on the Dock icon) before the window was up.
    @MainActor static var pendingURLs: [URL] = []

    @MainActor func application(_ application: NSApplication, open urls: [URL]) {
        let urls = DocumentSession.shared.takeOpened(urls)          // .photon documents (and photos in Photoshop mode)
        guard !urls.isEmpty else { return }
        if let model = AppDelegate.model { model.open(urls: urls) } else { AppDelegate.pendingURLs += urls }
    }

    var harnessWindow: NSWindow?

    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(QuietRun.on ? .accessory : .regular)
        // --subject-engine vision|model|fal|…|cloud|device: Select Subject's engine for this run only
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--subject-engine"), i + 1 < args.count { SubjectSettings.sessionOverride = SubjectEngineChoice(args[i + 1]) }
        // Automated runs (harness, or PHOTON_WINDOW_SCREEN set) must not steal focus from the person
        // working: they stay in the background on the screen named by PHOTON_WINDOW_SCREEN.
        let quiet = QuietRun.on
        LibraryFile.onKept = { file, copy in
            let s = "“\(file.lastPathComponent)” couldn't all be read (it's damaged, or from a newer version of Photon). A copy of it was kept as “\(copy.lastPathComponent)” in the same folder."
            DispatchQueue.main.async { if CommandLine.arguments.contains("--harness") { print("kept:", s) }; AppDelegate.model?.alert = s }
        }
        if !quiet { NSApp.activate(ignoringOtherApps: true) }
        if !quiet || (args.contains("--perf-photos-smooth") && !args.contains("--no-warm-up")) {
            Task.detached(priority: .userInitiated) {
                let t = ContinuousClock.now
                let timing = CommandLine.arguments.contains("--perf-photos-smooth")
                PipelineWarmUp.run { if timing { print("perf: photos-warmup-\($0) seconds=\($1)") } }
                if timing { print("perf: photos-warmup seconds=\(t.duration(to: .now))") }
            }
        }
        if Self.screenMissing {
            // The named screen isn't connected (a laptop on its own): the run happens with every
            // window invisible and click-through, so nothing shows up on the person's screen.
            // Views still lay out and draw, so snapshots and checks work the same.
            NSWindow.photonMakeInvisible()                 // each new one from its first moment
            Self.hideWindows()
            NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Self.hideWindows() }
            }
        }
        if Self.targetScreen != nil {
            // SwiftUI opens its window a moment later; move every window once it exists
            for delay in [0.3, 1.0, 2.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { Self.moveWindowsToTargetScreen() }
            }
            // an automated run's dialogs and panels go there too, whichever screen they were made for
            if CommandLine.arguments.contains("--harness") {
                NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { Self.moveWindowsToTargetScreen(panels: true) }
                }
            }
        }
        if CommandLine.arguments.contains("--harness") {
            // Automated check: host the real UI in a plain AppKit window (works even when
            // SwiftUI scenes don't open, e.g. with the display asleep) and run the debug flow.
            let model = LibraryModel()
            // PHOTON_HARNESS_SIZE=1000x700 sets the window's size
            let dims = (ProcessInfo.processInfo.environment["PHOTON_HARNESS_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) }
            let size = dims.count == 2 ? NSSize(width: dims[0], height: dims[1]) : NSSize(width: 1440, height: 900)
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
            w.contentView = NSHostingView(rootView: ContentView(model: model).frame(width: size.width, height: size.height))
            if let screen = Self.targetScreen {
                w.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 20, y: screen.visibleFrame.maxY - w.frame.height - 20))
            }
            w.orderFrontRegardless()                     // shown, but without taking focus
            harnessWindow = w
            AppDelegate.model = model
            _ = Debug.run(model)
            SettingsHarness.run(CommandLine.arguments)
        }
        if let log = ProcessInfo.processInfo.environment["IS_DEBUG_LOG"] ?? CommandLine.arguments.firstIndex(of: "--log").map({ CommandLine.arguments[$0 + 1] }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                let info = NSApp.windows.map { "\($0.className) visible=\($0.isVisible) alpha=\($0.alphaValue) clickThrough=\($0.ignoresMouseEvents) frame=\($0.frame) title=\($0.title)" }.joined(separator: "\n")
                try? "screens=\(NSScreen.screens.count) active=\(NSApp.isActive)\n\(info)\n".write(toFile: log, atomically: true, encoding: .utf8)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// `PHOTON_WINDOW_SCREEN=LG` puts the app's windows on the display whose name contains "LG".
    @MainActor static var targetScreen: NSScreen? {
        guard let want = wantedScreen else { return nil }
        return NSScreen.screens.first { $0.localizedName.localizedCaseInsensitiveContains(want) }
    }

    static var wantedScreen: String? {
        guard let want = ProcessInfo.processInfo.environment["PHOTON_WINDOW_SCREEN"], !want.isEmpty else { return nil }
        return want
    }

    /// A screen was named for this run and it isn't connected.
    @MainActor static var screenMissing: Bool { wantedScreen != nil && targetScreen == nil }

    @MainActor private static func hideWindows() {
        for w in NSApp.windows where w.alphaValue != 0 || !w.ignoresMouseEvents {
            w.alphaValue = 0
            w.ignoresMouseEvents = true
            w.hasShadow = false
        }
    }

    @MainActor static func moveWindowsToTargetScreen(panels: Bool = false) {
        guard let screen = targetScreen else { return }
        let v = screen.visibleFrame
        for w in NSApp.windows where w.isVisible && !w.frame.intersects(v) && (panels || !(w is NSPanel)) {
            let size = NSSize(width: min(w.frame.width, v.width - 40), height: min(w.frame.height, v.height - 40))
            w.setFrame(NSRect(x: v.minX + 20, y: v.maxY - size.height - 20, width: size.width, height: size.height), display: true)
        }
    }

    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        WorkspaceController.shared.saveNow()
        guard DocumentSession.shared.closeAllForQuit() else { return .terminateCancel }
        // previews of documents just saved are still being rendered: let them land first
        PackagePreviews.shared.waitForPending(timeout: 30)
        guard let model = AppDelegate.model else { return .terminateNow }
        model.flushSaves()
        if PhotoMergeController.shared.running > 0 {
            let a = NSAlert()
            a.messageText = "Photos are still being merged"
            a.informativeText = "If you quit now, the merge is lost. The photos themselves aren't touched."
            a.addButton(withTitle: "Don't Quit")
            a.addButton(withTitle: "Quit Anyway")
            if a.runModal() != .alertSecondButtonReturn { return .terminateCancel }
        }
        guard model.hasUnsavedEdits else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "Some edits couldn't be saved"
        a.informativeText = "The folder is read-only or the drive was unplugged. If you quit now, those edits are lost. Plug the drive back in and try again, or quit anyway."
        a.addButton(withTitle: "Don't Quit")
        a.addButton(withTitle: "Quit Anyway")
        return a.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

struct StudioCommands: Commands {
    @Bindable var model: LibraryModel

    private var editingText: Bool { NSApp.keyWindow?.firstResponder is NSTextView }

    /// Each mode has its own menu bar: Photoshop mode's comes from `PSCommands`.
    var body: some Commands {
        if WorkspaceController.shared.mode == .photoshop {
            PSCommands()
            PSMenus()
        } else {
            lightroom
        }
    }

    // Lightroom mode's menus, with Lightroom Classic's keys (docs/shortcuts.md). The keys are handled
    // by LRKeys before the menus see them; ⌘ keys are also set here so the menus show them, single
    // keys are only shown in the titles so typing in a field never fires them.
    @CommandsBuilder private var lightroom: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open…") { model.choose() }.keyboardShortcut("o")
            Button("Open Folder…") { model.chooseFolder() }.keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Import Photos…") { model.importPhotos() }.keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Import from Lightroom Catalog…") { model.importLightroomCatalog() }
            TetherMenus(model: model)
            Button("Sync Through a Folder…") { FolderSyncController.shared.show(model) }
            Divider()
            Button("Export…") { model.exportSheet = true }.keyboardShortcut("e", modifiers: [.command, .shift]).disabled(model.items.isEmpty)
            Button("Export with Previous") { model.exportWithPrevious() }.keyboardShortcut("e", modifiers: [.command, .option, .shift])
                .disabled(model.items.isEmpty)
            Button("Export Picks…") { model.exportPicks() }.disabled(model.items.isEmpty)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") {
                if editingText { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) } else { model.undoLast() }
            }.keyboardShortcut("z")
            Button("Redo") {
                if editingText { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) } else { model.redoLast() }
            }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) }.keyboardShortcut("x")
            Button("Copy Settings") {
                if editingText { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) } else { model.copySettings() }
            }.keyboardShortcut("c")
            Button("Copy Settings…") { model.settingsSheet = .copy }.keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model.current == nil)
            Button("Paste Settings") {
                if editingText { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) } else { model.pasteSettings() }
            }.keyboardShortcut("v")
            Button("Paste Settings from Previous") { model.pasteFromPrevious() }.keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(model.previousID == nil)
            Divider()
            Button("Select All Photos") {
                if editingText { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
                else { model.selection = Set(model.visibleItems.map(\.id)) }
            }.keyboardShortcut("a")
            Button("Select None") { model.selection = [] }.keyboardShortcut("d")
            Divider()
            LibrarySelectMenus(model: model)
        }
        CommandGroup(after: .toolbar) {
            Section {
                Button(check(model.module == .library) + "Library Module") { model.goToLibrary() }.keyboardShortcut("1", modifiers: [.command, .option])
                Button(check(model.module == .develop) + "Develop Module") { model.goToDevelop() }.keyboardShortcut("2", modifiers: [.command, .option])
                Button(check(model.module == .map) + "Map Module") { model.goToMap() }.keyboardShortcut("3", modifiers: [.command, .option])
                Button(check(model.module == .book) + "Book Module") { model.goToBook() }.keyboardShortcut("4", modifiers: [.command, .option])
                Button(check(model.module == .slideshow) + "Slideshow Module") { model.goToSlideshow() }.keyboardShortcut("5", modifiers: [.command, .option])
                Button(check(model.module == .print) + "Print Module") { model.goToPrint() }.keyboardShortcut("6", modifiers: [.command, .option])
                Button(check(model.module == .web) + "Web Module") { model.goToWeb() }.keyboardShortcut("7", modifiers: [.command, .option])
                Button("Impromptu Slideshow") { SlideshowSession.shared.play(model) }.keyboardShortcut(.return, modifiers: .command).disabled(model.items.isEmpty)
            }
            Section {
                Button(check(model.viewLayout == .grid) + "Grid  (G)") { model.goToGrid() }
                Button(check(model.module == .library && model.viewLayout == .single) + "Loupe  (E)") { model.goToLoupe() }
                Button(check(model.viewLayout == .compare) + "Compare  (C)") { model.goToCompare() }
                Button(check(model.viewLayout == .survey) + "Survey  (N)") { model.goToSurvey() }
                Button(check(model.viewLayout == .people) + "People  (O)") { model.goToPeople() }
                Button(check(model.people.showsRegions) + "Face Regions") { model.showFaceRegions() }
                Button(check(model.viewLayout == .reference) + "Reference View") { model.goToDevelop(); model.viewLayout = .reference }
                    .disabled(model.source == nil)
                Button("Develop  (D)") { model.goToDevelop() }
                Menu("Sort") { SortMenuItems(model: model) }.disabled(model.items.isEmpty)
            }
            Section {
                Menu("Before / After") {
                    Button("Left / Right  (Y)") { model.beforeAfter(split: false, leftRight: true) }
                    Button("Top / Bottom  (⌥Y)") { model.beforeAfter(split: false, leftRight: false) }
                    Button("Split Screen  (⇧Y)") { model.beforeAfter(split: true, leftRight: true) }
                    Divider()
                    Button("Before Only  (\\)") { model.toggleBefore() }
                }
                .disabled(model.source == nil)
                Button(check(model.showClipping) + "Clipping Indicators  (J)") { model.showClipping.toggle() }.disabled(model.source == nil)
                Menu("Target Adjustment") {
                    Button(check(model.targeted == .toneCurve) + "Tone Curve") { model.toggleTargeted(.toneCurve) }
                        .keyboardShortcut("t", modifiers: [.command, .option, .shift])
                    Button(check(model.targeted == .hue) + "Hue") { model.toggleTargeted(.hue) }
                        .keyboardShortcut("h", modifiers: [.command, .option, .shift])
                    Button(check(model.targeted == .saturation) + "Saturation") { model.toggleTargeted(.saturation) }
                        .keyboardShortcut("s", modifiers: [.command, .option, .shift])
                    Button(check(model.targeted == .luminance) + "Luminance") { model.toggleTargeted(.luminance) }
                        .keyboardShortcut("l", modifiers: [.command, .option, .shift])
                    Button(check(model.targeted == .bwMix) + "Black & White Mix") { model.toggleTargeted(.bwMix) }
                        .keyboardShortcut("g", modifiers: [.command, .option, .shift])
                    Divider()
                    Button("None") { model.targeted = nil }.keyboardShortcut("n", modifiers: [.command, .option, .shift])
                }
                .disabled(model.source == nil)
                Menu("Info Overlay") {
                    Button(check(model.infoOverlay == .info1) + "Info 1") { model.infoOverlay = .info1; model.lastInfoOverlay = .info1 }
                    Button(check(model.infoOverlay == .info2) + "Info 2") { model.infoOverlay = .info2; model.lastInfoOverlay = .info2 }
                    Divider()
                    Button("Cycle  (I)") { model.cycleInfoOverlay() }
                    Button(model.infoOverlay == .off ? "Show Info Overlay" : "Hide Info Overlay") { model.toggleInfoOverlay() }
                        .keyboardShortcut("i")
                }
                Button(model.showGrid ? "Hide Loupe Grid" : "Show Loupe Grid") { model.showGrid.toggle() }
                    .keyboardShortcut("o", modifiers: [.command, .option])
                Button(model.softProof == nil ? "Soft Proofing" : "✓ Soft Proofing") {
                    model.softProof = model.softProof == nil ? SoftProofSettings() : nil
                }
                .keyboardShortcut("p", modifiers: [.command, .option]).disabled(model.source == nil)
            }
            Section {
                Menu("Lights Out") {
                    Button(check(model.lightsOut == .on) + "Lights On") { model.lightsOut = .on }
                    Button(check(model.lightsOut == .dim) + "Lights Dim") { model.lightsOut = .dim }
                    Button(check(model.lightsOut == .off) + "Lights Off") { model.lightsOut = .off }
                    Divider()
                    Button("Next Light Mode  (L)") { model.lightsOut = model.lightsOut.cycled }
                }
                Button(check(model.fullPreview) + "Full Screen Preview  (F)") { model.fullPreview.toggle() }
                Button("Next Screen Mode  (⇧F)") { model.cycleScreenMode() }
                Button(model.topPanelHidden ? "Show Top Panel  (F5)" : "Hide Top Panel  (F5)") { model.toggleTopPanel() }
                Button("Toolbar  (T)") { WorkspaceController.shared.update(animated: false) { $0.optionsBarVisible.toggle() } }
                Button("Photos Shortcuts") { model.showShortcutsHelp.toggle() }.keyboardShortcut("/")
            }
            Section {
                Button("Zoom In") { model.lrZoom(1) }.keyboardShortcut("=", modifiers: .command).disabled(model.source == nil)
                Button("Zoom Out") { model.lrZoom(-1) }.keyboardShortcut("-", modifiers: .command).disabled(model.source == nil)
                Button("Toggle Zoom  (Z, Space)") { model.lrToggleZoom() }.disabled(model.source == nil)
                Button("Fit on Screen") { model.fitOnScreen() }.keyboardShortcut("0", modifiers: .command).disabled(model.source == nil)
                Button("100%") { model.actualPixels() }.keyboardShortcut("1", modifiers: .command).disabled(model.source == nil)
                Button("Reset View Rotation") { model.resetViewRotation() }
                    .keyboardShortcut(.escape, modifiers: .shift).disabled(model.viewRotation == 0)
            }
        }
        Group {                                                    // (one list holds ten at most)
            MapMenu(model: model)                                      // in the Map module (Map/)
            BookMenu(model: model)                                     // in the Book module (Book/)
            SlideshowMenu(model: model)                                // in the Slideshow module (Slideshow/)
            PrintMenu(model: model)                                    // in the Print module (Print/)
            WebMenu(model: model)                                      // in the Web module (Web/)
        }
        CommandMenu("Photo") {
            EditInMenu(model: model)                                   // Edit in Compose, Edit In ▸ (Lightroom/ExternalEditing/)
            Button("Show in Finder") { model.showInFinder() }.keyboardShortcut("r").disabled(model.current == nil)
            Button("Enhance…") { model.openEnhance() }.keyboardShortcut("i", modifiers: [.control, .option]).disabled(model.current == nil)
            Menu("Photo Merge") { PhotoMergeMenu(model: model) }
            Divider()
            LibraryPhotoMenus(model: model)
            Divider()
            Button("Add to Quick Collection  (B)") { model.applyLibrary(.toggleQuickCollection) }.disabled(model.current == nil)
            Button(model.catalog.showingQuickCollection ? "Show All Photographs" : "Show Quick Collection") { model.toggleShowQuickCollection() }
                .keyboardShortcut("b")
            QuickCollectionMenuItems(model: model)
            Button("Add Keywords…") { model.keywordSheet = .add }.keyboardShortcut("k").disabled(model.current == nil)
            Button("Edit Keywords…") { model.keywordSheet = .edit }.keyboardShortcut("k", modifiers: [.command, .shift]).disabled(model.current == nil)
            Menu("Keyword List") { KeywordListMenu(model: model) }
            Menu("Stacking") {
                Button("Group into Stack") { model.stack(.group) }.keyboardShortcut("g").disabled(!model.canStack(.group))
                Button("Unstack") { model.stack(.unstack) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(!model.canStack(.unstack))
                Button("Remove from Stack") { model.stack(.remove) }.disabled(!model.canStack(.remove))
                Button("Split Stack") { model.stack(.split) }.disabled(!model.canStack(.split))
                Divider()
                Button("Collapse / Expand Stack  (S)") { model.stack(.toggle) }.disabled(!model.canStack(.toggle))
                Button("Collapse All Stacks") { model.stack(.collapseAll) }.disabled(!model.canStack(.collapseAll))
                Button("Expand All Stacks") { model.stack(.expandAll) }.disabled(!model.canStack(.expandAll))
                Divider()
                Button("Move to Top of Stack  (⇧S)") { model.stack(.moveToTop) }.disabled(!model.canStack(.moveToTop))
                Button("Move Up in Stack  (⇧[)") { model.stack(.moveUp) }.disabled(!model.canStack(.moveUp))
                Button("Move Down in Stack  (⇧])") { model.stack(.moveDown) }.disabled(!model.canStack(.moveDown))
                Divider()
                Button("Auto-Stack by Capture Time…") { model.openAutoStack() }.disabled(!model.canStack || model.items.count < 2)
            }
            Button("Remove Photo…  (Delete)") { model.confirmRemovePhotos() }.disabled(model.current == nil)
            Divider()
            Button("Previous Photo  (←)") { model.step(-1) }
            Button("Next Photo  (→)") { model.step(1) }
            Divider()
            Button("Sync Settings…") { model.settingsSheet = .sync }.keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(model.selection.count < 2)
            Button("Sync Settings") { model.syncToSelected() }.keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(model.selection.count < 2)
            Button(model.autoSync ? "Turn Off Auto Sync" : "Enable Auto Sync") { model.toggleAutoSync() }.keyboardShortcut("a", modifiers: [.command, .option, .shift])
            Button("Create Virtual Copy") { model.createVirtualCopy() }.keyboardShortcut("'", modifiers: .command).disabled(model.source == nil)
            Button("New Snapshot") { model.newSnapshot() }.keyboardShortcut("n").disabled(model.source == nil)
            Button("New Preset…") { model.presetSheet = true }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(model.source == nil)
            Divider()
            Button("Auto Tone") { model.autoTone() }.keyboardShortcut("u").disabled(model.source == nil)
            Button("Auto White Balance") { model.autoWhiteBalance() }.keyboardShortcut("u", modifiers: [.command, .shift])
            Button(model.edit.light.isMonochrome ? "Convert to Color  (V)" : "Convert to Black & White  (V)") { model.toggleBlackAndWhite() }
                .disabled(model.source == nil)
            Button("White Balance Selector  (W)") { model.whiteBalanceSelector() }.disabled(model.source == nil)
            Button("Rotate Left") { model.rotate(clockwise: false) }.keyboardShortcut("[", modifiers: .command)
                .disabled(model.current == nil)
            Button("Rotate Right") { model.rotate(clockwise: true) }.keyboardShortcut("]", modifiers: .command)
                .disabled(model.current == nil)
            Button("Reset All Edits") { model.resetAll() }.keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            Button("Guided Upright  (⇧T)") { model.goToDevelop(); model.mode = model.mode == .guides ? .normal : .guides }
            Menu("Upright") {
                ForEach(UprightMode.allCases, id: \.self) { m in
                    Button((model.edit.transform.upright.mode == m ? "✓ " : "") + m.label) { model.goToDevelop(); model.setUpright(m) }
                }
                Divider()
                Button("Update") { model.updateUpright() }.disabled(!Upright.needsUpdate(model.edit))
            }
            .disabled(model.source == nil)
            Button("Crop Overlay  (R)") { model.toggleCropOverlay() }
            Button("Auto Straighten  (⇧A in Crop)") { model.autoStraighten() }.disabled(model.source == nil)
            Button("Remove Tool  (Q)") { model.toggleTool(.remove) }
            Menu("Masking") {
                Button("Masks Panel  (⇧W)") { model.toggleMaskingPanel() }
                Button("Brush  (K)") { model.toggleTool(.brush) }
                Button("Linear Gradient  (M)") { model.toggleTool(.gradient) }
                Button("Radial Gradient  (⇧M)") { model.toggleTool(.radial) }
                Button("Range Mask  (⇧J)") { model.addRangeMask() }.disabled(model.selectedLayer == nil)
                Divider()
                Button("Mask Overlay  (O)") { model.toggleMaskOverlay() }.disabled(model.selectedLayer?.mask == nil)
                Button("Overlay Colour  (⇧O)") { model.cycleMaskOverlayColor() }
                Button(model.showPins ? "Hide Pins  (H)" : "Show Pins  (H)") { model.showPins.toggle() }
                Menu("Show Pins") {
                    ForEach(PinVisibility.allCases, id: \.self) { v in
                        Button((model.pinVisibility == v ? "✓ " : "") + v.label) { model.pinVisibility = v }
                    }
                }
            }
        }
        CommandMenu("Metadata") { KeywordMetadataMenu(model: model) }      // Lightroom/KeywordSetPanel.swift
        CommandMenu("Library") { LibraryCollectionMenu(model: model); Divider(); LibraryFilterMenu(model: model) }
        CommandMenu("Layer") {
            Menu("New Adjustment Layer") {
                ForEach(Array(Adjustment.Kind.groups.enumerated()), id: \.offset) { i, group in
                    if i > 0 { Divider() }
                    ForEach(group, id: \.self) { k in Button(k.label) { model.addLayer(k) } }
                }
            }
            .disabled(model.source == nil)
            Button("Duplicate Layer") { model.duplicateSelectedLayer() }.keyboardShortcut("j", modifiers: .command)
                .disabled(model.selectedLayer == nil)
            Button("Delete Layer") { model.deleteSelectedLayer() }.disabled(model.selectedLayer == nil)
            Button("Move Layer Up") { model.moveSelectedLayer(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(model.selectedLayer == nil)
            Button("Move Layer Down") { model.moveSelectedLayer(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(model.selectedLayer == nil)
            Divider()
            Button("Select Subject") { if let l = model.selectedLayer { model.selectSubject(nil, layer: l.id) } }
                .disabled(model.selectedLayer == nil)
            Button("Invert Mask") { if let l = model.selectedLayer { model.setMask(l.id) { $0.invert.toggle() } } }
                .disabled(model.selectedLayer == nil)          // ⌘I is Lightroom's info overlay
            Button("Delete Mask") { if let l = model.selectedLayer { model.removeMask(l.id) } }
                .disabled(model.selectedLayer?.mask == nil)
            Button("Show Mask Overlay  (O)") { model.showMaskOverlay.toggle() }.disabled(model.selectedLayer?.mask == nil)
        }
    }

    private func check(_ on: Bool) -> String { on ? "✓ " : "" }
}

/// Launch arguments used for automated checks:
///   --set path.to.field=v sets any settings field (lens.distortion=20, effects.grainAmount=40, lens.profile=1)
///   --clipping, --auto-tone
///   --open <folder> [--select <file>] [--set k=v ...] [--mode guides|crop] [--snapshot out.png] [--quit]
///   --subject-engine vision|model|fal|replicate|leonardo|custom|cloud|device  Select Subject's engine for this run
enum Debug {
    @MainActor static func run(_ model: LibraryModel) -> Bool {
        let a = CommandLine.arguments
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        guard let folder = value("--open") else { return false }
        applyWorkspaceFlags(a)
        let openStart = CACurrentMediaTime()
        model.open(URL(fileURLWithPath: folder))
        PerfHarness.firstOpen = CACurrentMediaTime() - openStart
        if let name = value("--select"), let item = model.items.first(where: { $0.master.lastPathComponent == name }) {
            model.select(item.id)
        }
        Task { @MainActor in
            for _ in 0..<100 where model.source == nil { try? await Task.sleep(for: .milliseconds(100)) }
            var e = model.edit
            for (i, arg) in a.enumerated() where arg == "--set" && i + 1 < a.count {
                let kv = a[i + 1].split(separator: "=")
                guard kv.count == 2, let v = Double(kv[1]) else { continue }
                switch kv[0] {
                case "vertical": e.transform.vertical = v
                case "horizontal": e.transform.horizontal = v
                case "rotate": e.transform.rotate = v
                case "exposure": e.light.exposure = v
                case "contrast": e.light.contrast = v
                case "temperature": e.light.temperature = v
                case "shadows": e.light.shadows = v
                case "highlights": e.light.highlights = v
                case "cropw": e.crop.w = v; e.crop.ratio = .free
                case "sharpen": e.detail.sharpenAmount = v
                case "masking": e.detail.sharpenMasking = v
                case "lumnr": e.detail.noiseLuminance = v
                case "colornr": e.detail.noiseColor = v
                case let k where k.contains(".") && !k.hasPrefix("hsl."):
                    // any dotted path into the settings JSON, e.g. lens.distortion=20, effects.grainAmount=40,
                    // light.clarity=50, lens.profile=1 (1/0 for booleans)
                    if let data = try? JSONEncoder().encode(e),
                       var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        let path = k.split(separator: ".").map(String.init)
                        func set(_ o: [String: Any], _ p: ArraySlice<String>) -> [String: Any] {
                            var o = o
                            guard let head = p.first else { return o }
                            if p.count == 1 {
                                let isBool = o[head].map { CFGetTypeID($0 as CFTypeRef) == CFBooleanGetTypeID() } ?? false
                                o[head] = isBool ? (v != 0) as Any : v as Any
                            } else {
                                o[head] = set(o[head] as? [String: Any] ?? [:], p.dropFirst())
                            }
                            return o
                        }
                        obj = set(obj, path[...])
                        if let d2 = try? JSONSerialization.data(withJSONObject: obj),
                           let e2 = try? JSONDecoder().decode(EditSettings.self, from: d2) { e = e2 }
                    }
                default:
                    // hsl.<hue|sat|lum>.<band> = v, e.g. hsl.sat.blue=-100
                    let parts = kv[0].split(separator: ".")
                    if parts.count == 3, parts[0] == "hsl",
                       let band = ColorBand.allCases.first(where: { $0.label.lowercased() == parts[2] }) {
                        switch parts[1] {
                        case "hue": e.hsl.hue[band.rawValue] = v
                        case "sat": e.hsl.saturation[band.rawValue] = v
                        case "lum": e.hsl.luminance[band.rawValue] = v
                        default: break
                        }
                    }
                }
            }
            for (i, arg) in a.enumerated() where arg == "--guide" && i + 1 < a.count {
                let n = a[i + 1].split(separator: ",").compactMap { Double($0) }
                if n.count == 4 { e.guides.append(Guide(x1: n[0], y1: n[1], x2: n[2], y2: n[3])) }
            }
            if a.contains("--set") || a.contains("--guide") { model.edit = e }
            if a.contains("--straighten") { model.straighten() }
            // --upright auto|level|vertical|full|guided|off : the Transform panel's button (waits for it)
            if let m = value("--upright").flatMap(UprightMode.init(rawValue:)) {
                model.setUpright(m)
                for _ in 0..<200 where !model.uprightBusy.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
                let u = model.edit.transform.upright
                print("upright: \(u.mode.rawValue) \(u.noLines ? "no strong lines" : u.isIdentity ? "nothing to do" : "corrected")")
            }
            if let r = value("--rotate") { model.rotate(clockwise: r != "ccw") }
            if value("--mode") == "guides" { model.mode = .guides }
            if value("--mode") == "crop" { model.mode = .crop }
            if a.contains("--grid") { model.showGrid = true }
            if a.contains("--clipping") { model.showClipping = true }
            if a.contains("--auto-tone") { model.autoTone() }
            // --layout single|beforeAfter|reference|compare|survey (compare/reference use the 2nd photo)
            if let l = value("--layout").flatMap(ViewLayout.init(rawValue:)) {
                if model.items.count > 1 { model.compareID = model.items[1].id; model.referenceID = model.items[1].id }
                model.viewLayout = l
            }
            // --soft-proof srgb|p3|adobe|<icc path> [--gamut]
            if let p = value("--soft-proof") {
                var sp = SoftProofSettings()
                sp.profile = p == "srgb" ? .sRGB : p == "p3" ? .displayP3 : p == "adobe" ? .adobeRGB : .icc(path: p)
                sp.gamutWarning = a.contains("--gamut")
                model.softProof = sp
            }
            if a.contains("--virtual-copy") { model.createVirtualCopy() }
            if let n = value("--new-snapshot") { model.newSnapshot(named: n) }
            // --pick x,y / --pick-rect x,y,w,h answer a pending canvas pick (normalised mask coordinates)
            if let p = value("--pick") {
                let n = p.split(separator: ",").compactMap { Double($0) }
                if n.count == 2, case .point(_, let done)? = model.pendingPick { model.pendingPick = nil; done(CGPoint(x: n[0], y: n[1])) }
            }
            if let p = value("--pick-rect") {
                let n = p.split(separator: ",").compactMap { Double($0) }
                if n.count == 4, case .rect(_, let done)? = model.pendingPick { model.pendingPick = nil; done(CGRect(x: n[0], y: n[1], width: n[2], height: n[3])) }
            }
            for (i, arg) in a.enumerated() where arg == "--layer" && i + 1 < a.count {
                if let k = Adjustment.Kind(rawValue: a[i + 1]) { model.addLayer(k) }
            }
            // --ai-mask sky|background|people[:face+hair]|object:x,y,w,h  (on the selected layer, e.g. after --layer exposure)
            for (i, arg) in a.enumerated() where arg == "--ai-mask" && i + 1 < a.count {
                guard let layer = model.selectedLayer else { break }
                let spec = a[i + 1], parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
                switch parts[0] {
                case "sky": model.selectSky(nil, layer: layer.id)
                case "background": model.selectBackground(nil, layer: layer.id)
                case "people":
                    let ps = parts.count > 1 ? parts[1].split(separator: "+").compactMap { PersonPart(rawValue: String($0)) } : [.body]
                    model.selectPeople(PeopleSelection(parts: ps), nil, layer: layer.id)
                case "object":
                    let n = parts.count > 1 ? parts[1].split(separator: ",").compactMap { Double($0) } : []
                    if n.count == 4 { model.selectObject(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), nil, layer: layer.id) }
                default: break
                }
            }
            if a.contains("--people-sheet"), let l = model.selectedLayer { model.peopleSheetLayer = l.id }
            if a.contains("--subject"), let l = model.selectedLayer { model.selectSubject(nil, layer: l.id) }
            if a.contains("--develop") { model.selectedLayerID = nil }
            if let t = value("--tool").flatMap(Tool.init(rawValue:)) { model.tool = t }
            if let id = value("--engine") {
                model.removeEngineID = id
                model.refreshEngines()
                for _ in 0..<300 where !model.engines.contains(where: { $0.id == id }) { try? await Task.sleep(for: .milliseconds(100)) }
                print("engine:", model.currentEngine?.name ?? "none")
            }
            if a.contains("--overlay") { model.showMaskOverlay = true }
            if let b = value("--brush").flatMap(Double.init) { model.brushSize = b }
            if a.contains("--export-sheet") { model.exportSheet = true }
            // --history-steps n : n small edits, for a long History
            if let n = value("--history-steps").flatMap(Int.init) {
                for i in 0..<n { model.change { $0.light.exposure = Double(i % 40) / 20 - 1 } }
            }
            // --select-layer <index> (0 = bottom) / --develop selects Develop again
            if let i = value("--select-layer").flatMap(Int.init), i < model.edit.layers.count { model.selectedLayerID = model.edit.layers[i].id }
            // --intersect brush|gradient|radial : Intersect Mask With, on the selected layer
            if let t = value("--intersect").flatMap(Tool.init(rawValue:)), let l = model.selectedLayer { model.intersectMask(l.id, with: t) }
            try? await Task.sleep(for: .milliseconds(500))
            if let d = value("--view-rotate").flatMap(Double.init) { model.setViewRotation(d * .pi / 180) }
            // --zoom <percent>[@x,y] : zoom anchored at a preview point
            if let z = value("--zoom") {
                let parts = z.split(separator: "@"), n = parts.count > 1 ? parts[1].split(separator: ",").compactMap { Double($0) } : []
                if let pct = Double(parts[0]) { model.setZoom(pct / 100, anchor: n.count == 2 ? CGPoint(x: n[0], y: n[1]) : nil) }
            }
            try? await Task.sleep(for: .milliseconds(300))
            // --resize-at x,y : show the ⌥-drag resize ring at a preview point (stays up)
            if let r = value("--resize-at") {
                let n = r.split(separator: ",").compactMap { Double($0) }
                if n.count == 2 { model.brushResize = BrushResize(anchor: CGPoint(x: n[0], y: n[1]), startSize: model.brushSize, startHardness: model.brushHardness) }
            }
            // --move x,y : a pointer move in window points (hover)
            if let m = value("--move"), let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) {
                let n = m.split(separator: ",").compactMap { Double($0) }
                let h = w.contentView?.bounds.height ?? 0
                if n.count == 2 {
                    for k in 0..<6 {
                        let e = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: n[0] + Double(k), y: h - n[1]), modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
                        w.sendEvent(e)
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                    try? await Task.sleep(for: .milliseconds(600))
                }
            }
            // --drag x1,y1,x2,y2 : a mouse drag in window points (top-left origin)
            for (i, arg) in a.enumerated() where arg == "--drag" && i + 1 < a.count {
                let n = a[i + 1].split(separator: ",").compactMap { Double($0) }
                guard n.count == 4, let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else { continue }
                let h = w.contentView?.bounds.height ?? 0
                // --drag-mods opt|ctrlopt : hold modifiers; such drags go through the app's event queue (and its monitors)
                let mods: NSEvent.ModifierFlags = switch value("--drag-mods") {
                case "opt": [.option]
                case "ctrlopt": [.control, .option]
                default: []
                }
                func ev(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: h - y), modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                func send(_ e: NSEvent) { if mods.isEmpty { w.sendEvent(e) } else { NSApp.postEvent(e, atStart: false) } }
                w.makeKey()                         // SwiftUI controls ignore a first click in a window that isn't key
                if ProcessInfo.processInfo.environment["PHOTON_TRACE_MOUSE"] != nil, let cv = w.contentView {
                    let hit = cv.hitTest(cv.convert(NSPoint(x: n[0], y: h - n[1]), from: nil))
                    print("hit:", hit.map { "\(type(of: $0)) \($0.frame)" } ?? "nil", "super:", hit?.superview.map { "\(type(of: $0))" } ?? "")
                }
                send(ev(.leftMouseDown, n[0], n[1]))
                for t in stride(from: 0.1, through: 1.0, by: 0.1) {
                    try? await Task.sleep(for: .milliseconds(16))
                    send(ev(.leftMouseDragged, n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t))
                }
                if a.contains("--hold") { try? await Task.sleep(for: .milliseconds(300)); print("brush:", Int(model.brushSize), Int(model.brushHardness), "resizing:", model.brushResize != nil); if let out = value("--snapshot") { snapshot(model, to: URL(fileURLWithPath: out).deletingPathExtension().appendingPathExtension("hold.png")) } }
                send(ev(.leftMouseUp, n[2], n[3]))
                try? await Task.sleep(for: .milliseconds(200))
            }
            await ImportHarness.run(a, model: model)
            await LibraryHarness.run(a, model: model)
            await KeywordsHarness.run(a, model: model)          // --lr-kw-* (Library/KeywordsHarness.swift)
            await CollectionsHarness.run(a, model: model)       // --lr-col-* (Library/CollectionsHarness.swift)
            await PublishHarness.run(a, model: model)          // --lr-publish-suite (Library/PublishHarness.swift)
            await StacksHarness.run(a, model: model)           // --lr-stacks-suite (Library/StacksHarness.swift)
            await MapHarness.run(a, model: model)              // --lr-map-suite (Map/)
            await SlideshowHarness.run(a, model: model)        // --lr-slideshow-suite (Slideshow/)
            await PrintHarness.run(a, model: model)            // --lr-print-suite (Print/)
            await WebHarness.run(a, model: model)              // --lr-web-suite (Web/)
            await BookHarness.run(a, model: model)             // --lr-book-suite (Book/)
            await PhotoMergeHarness.run(a, model: model)   // Photo ▸ Photo Merge (--lr-photo-merge, --lr-merge-suite)
            await PhotosAuditHarness.run(a, model: model)  // --lr-audit-suite: Photos features together
            await LightroomCatalogHarness.run(a, model: model)   // --lr-catalog-suite: Import from Lightroom Catalog…
            await LensBlurHDRHarness.run(a, model: model)  // --lr-lensblur-hdr-suite: the Lens Blur panel, HDR editing
            await VideoHarness.run(a, model: model)        // --lr-video-suite: clips (Video/)
            await ListingHarness.run(a, model: model)      // --lr-listing-suite: Auto-Stack, HDR on many stacks, Export presets
            await CleanupHarness.run(a, model: model)      // --lr-cleanup-suite: Remove ▸ Distraction Removal
            await PeopleHarness.run(a, model: model)       // --lr-people-suite: Library ▸ People
            await TetherHarness.run(a, model: model)       // --lr-tether-suite: Tethered Capture and Auto Import
            await FolderSyncHarness.run(a, model: model)   // --lr-sync-suite: Sync Through a Folder
            await ExternalEditHarness.run(a, model: model) // --lr-external-suite: Photo ▸ Edit In
            await LRMouseHarness.run(a, model: model)
            await PSHarness.run(a, library: model)
            await PerfHarness.run(a, model: model)             // --perf-* measurements (PerfHarness.swift)
            if a.contains("--ps-dump-menus") == false, a.contains("--dump-menus") { PSHarness.dumpMenus() }
            try? await Task.sleep(for: .milliseconds(1500))
            if a.contains("--dblclick-sliders"), let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) {
                let before = model.edit.light
                let n = DoubleClickReset.harnessDoubleClickAll(in: w)
                try? await Task.sleep(for: .milliseconds(800))
                print("dblclick sliders:", n, "shadows", before.shadows, "→", model.edit.light.shadows,
                      "exposure", before.exposure, "→", model.edit.light.exposure, "contrast", before.contrast, "→", model.edit.light.contrast,
                      "undo steps:", model.currentID.flatMap { model.history[$0]?.undo.map(\.label) } ?? [])
            }
            for _ in 0..<600 where model.removing || model.subjectBusy != nil { try? await Task.sleep(for: .milliseconds(100)) }
            if let a = model.alert { print("ALERT:", a) }
            if let t = model.catalog.toast { print("toast:", t.text) }
            print("layers:", model.edit.layers.map(\.name), "pending strokes:", model.removeStrokes.count,
                  "zoom:", model.zoom.map { Int($0 * 100) } ?? -1, "rot:", model.viewRotationDegrees, "brush:", Int(model.brushSize), Int(model.brushHardness),
                  "strokes:", model.edit.layers.compactMap(\.mask).map(\.items.count))
            if let out = value("--snapshot") { snapshot(model, to: URL(fileURLWithPath: out)) }
            if a.contains("--quit-check") { PSHarness.quitCheck(); return }
            if a.contains("--quit") { model.exportSheet = false; model.flushSaves(); exit(0) }
        }
        return true
    }

    /// Workspace flags, applied before the photo loads:
    ///   --mode lightroom|photoshop  --workspace <name>  --hide-docks  --hide-all
    ///   --dock-width n (right)  --left-width n  --filmstrip-height n
    ///   --float <id>  --close <id>  --show <id>  --collapse <id>  --move <id>:left|right[:<beforeId>]  (repeatable)
    @MainActor static func applyWorkspaceFlags(_ a: [String]) {
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        func values(_ flag: String) -> [String] { a.indices.filter { a[$0] == flag && $0 + 1 < a.count }.map { a[$0 + 1] } }
        let ws = WorkspaceController.shared
        if let m = value("--mode").flatMap(WorkspaceMode.init(rawValue:)) { ws.switchMode(m) }
        if let n = value("--workspace") { ws.switchTo(n, mode: value("--mode").flatMap(WorkspaceMode.init(rawValue:))) }
        ws.update(animated: false) { l in
            if let w = value("--dock-width").flatMap(Double.init) { l.setWidth(.right, w) }
            if let w = value("--left-width").flatMap(Double.init) { l.setWidth(.left, w) }
            if let h = value("--filmstrip-height").flatMap(Double.init) { l.setFilmstripHeight(h) }
            for id in values("--close") { l.close(id) }
            for id in values("--show") { l.show(id) }
            for id in values("--collapse") where !l.collapsed.contains(id) { l.toggleCollapsed(id) }
            for spec in values("--move") {
                let p = spec.split(separator: ":").map(String.init)
                if p.count >= 2, let side = DockSide(rawValue: p[1]) { l.move(p[0], to: side, before: p.count > 2 ? p[2] : nil) }
            }
        }
        for id in values("--float") where ws.layout.placement(of: id) != .floating { ws.float(id) }
        if a.contains("--hide-docks") { ws.chrome = .docksHidden }
        if a.contains("--hide-all") { ws.chrome = .allHidden }
        print("workspace:", ws.mode.rawValue, ws.current, "left:", ws.layout.left.panels, "right:", ws.layout.right.panels,
              "floating:", ws.layout.floating.map(\.id))
    }

    /// Writes the window (controls) and the rendered preview as PNGs.
    @MainActor static func snapshot(_ model: LibraryModel, to url: URL) {
        if WorkspaceController.shared.mode == .photoshop {
            writeSheetAndPanels(to: url)
            PSHarness.snapshot(to: url)
            return
        }
        writeSheetAndPanels(to: url)
        // --snapshot-window also writes the whole main window, title bar and toolbar included
        if CommandLine.arguments.contains("--snapshot-window"),
           let frameView = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) })?.contentView?.superview,
           let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) {
            frameView.cacheDisplay(in: frameView.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url.deletingPathExtension().appendingPathExtension("window.png"))
        }
        writeWindow(model, to: url)
    }

    /// The sheet over the window as `<name>.sheet.png`, and each floating panel as `<name>.panel-<id>.png`.
    @MainActor static func writeSheetAndPanels(to url: URL) {
        if let sheet = NSApp.windows.compactMap(\.attachedSheet).first, let v = sheet.contentView,
           let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url.deletingPathExtension().appendingPathExtension("sheet.png"))
        }
        // floating panels: each window (title bar included) as <name>.panel-<id>.png
        for (id, w) in FloatingPanels.shared.windows where w.isVisible {
            if let v = w.contentView?.superview ?? w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                let name = url.deletingPathExtension().lastPathComponent + ".panel-\(id).png"
                try? rep.representation(using: .png, properties: [:])?.write(to: url.deletingLastPathComponent().appendingPathComponent(name))
            }
        }
    }

    /// Lightroom mode: the window with the Metal preview drawn in, and the preview itself.
    @MainActor static func writeWindow(_ model: LibraryModel, to url: URL) {
        if let view = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.contentView?.className.contains("Hosting") == true })?.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            // cacheDisplay can't see Metal content: put the preview frame underneath and blend the
            // window picture over it with "lighten" so the dark backdrop drops out but the grid,
            // guides and panels stay.
            var output = rep.cgImage
            if let (mtk, coord) = MetalPreview.current, mtk.window === view.window, let ui = rep.cgImage {
                let backing = CGFloat(rep.pixelsWide) / view.bounds.width
                let r = mtk.convert(mtk.bounds, to: view)
                let size = CGSize(width: r.width * backing, height: r.height * backing)
                let frame = coord.compose(drawableSize: size, backing: backing)
                if let cg = CIContext().createCGImage(frame, from: frame.extent),
                   let ctx = CGContext(data: nil, width: rep.pixelsWide, height: rep.pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    let y = view.isFlipped ? view.bounds.height - r.maxY : r.minY
                    ctx.draw(cg, in: CGRect(x: r.minX * backing, y: y * backing, width: size.width, height: size.height))
                    ctx.setBlendMode(.lighten)
                    ctx.draw(ui, in: CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
                    output = ctx.makeImage()
                }
            }
            // a clip's picture is Metal's too
            if let v = VideoScreenView.current, v.window === view.window, v.window != nil, let ui = output {
                let backing = CGFloat(rep.pixelsWide) / view.bounds.width, r = v.convert(v.bounds, to: view)
                let size = CGSize(width: (r.width * backing).rounded(), height: (r.height * backing).rounded()), frame = v.screen.snapshot(size: size)
                if let cg = CIContext().createCGImage(frame, from: CGRect(origin: .zero, size: size)),
                   let ctx = CGContext(data: nil, width: rep.pixelsWide, height: rep.pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    let y = view.isFlipped ? view.bounds.height - r.maxY : r.minY
                    ctx.draw(ui, in: CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
                    ctx.setFillColor(.black); ctx.fill(CGRect(x: r.minX * backing, y: y * backing, width: size.width, height: size.height))
                    ctx.draw(cg, in: CGRect(x: r.minX * backing, y: y * backing, width: size.width, height: size.height))
                    ctx.setBlendMode(.lighten)
                    ctx.draw(ui, in: CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
                    output = ctx.makeImage()
                }
            }
            if let output { try? NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:])?.write(to: url) }
        }
        if let p = model.previewImage() {
            let ctx = CIContext()
            let png = url.deletingPathExtension().appendingPathExtension("preview.png")
            try? ctx.writePNGRepresentation(of: p.image, to: png, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
    }
}

extension Notification.Name {
    /// Posted by Settings when an engine is installed, removed or (re)configured.
    static let photonEnginesChanged = Notification.Name("PhotonEnginesChanged")
}

extension NSWindow {
    /// Runs with no screen to show themselves on: every window made from now on is invisible and
    /// click-through before it can be ordered in (`hideWindows` alone lets one show for a frame).
    static func photonMakeInvisible() {
        guard let a = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.init(contentRect:styleMask:backing:defer:))),
              let b = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.photonInvisibleInit(_:_:_:_:))) else { return }
        method_exchangeImplementations(a, b)
    }

    @objc(photonInvisibleInitWithContentRect:styleMask:backing:defer:)
    private func photonInvisibleInit(_ r: NSRect, _ m: NSWindow.StyleMask, _ b: NSWindow.BackingStoreType, _ d: Bool) -> NSWindow {
        let w = photonInvisibleInit(r, m, b, d)              // exchanged: the real initialiser
        w.alphaValue = 0
        w.ignoresMouseEvents = true
        w.hasShadow = false
        return w
    }
}
