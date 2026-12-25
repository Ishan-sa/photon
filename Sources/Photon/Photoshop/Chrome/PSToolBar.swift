import AppKit
import PhotonCore
import SwiftUI

extension PSTool {
    /// One line for the hover card.
    @MainActor var blurb: String {
        switch self {
        case .move: "Drag to move the selected layers. Auto-Select picks the layer under the pointer. Arrows nudge, ⇧ by 10."
        case .artboard: "Drag to make an artboard. Drag its edges to resize it, the + beside it adds another (⌥ duplicates it)."
        case .slice: "Drag to draw a slice: an area Save for Web exports as its own image."
        case .sliceSelect: "Click a slice to select it, drag to move it or its handles to resize it. Double-click for Slice Options."
        case .rectMarquee, .ellipseMarquee: "Drag to select an area. ⇧ adds, ⌥ subtracts."
        case .lasso, .polygonLasso: "Draw around an area to select it."
        case .singleRowMarquee, .singleColumnMarquee: "Click to select a 1-pixel row or column across the image. ⇧ adds, ⌥ subtracts."
        case .magneticLasso: "Click, then trace along an edge: the outline snaps to it. Delete removes the last point, double-click or Return closes."
        case .objectSelection: "Drag a box around an object: it becomes the active layer's mask."
        case .quickSelection: "Paint over an area to select it."
        case .magicWand: "Click to select similar colours."
        case .crop: "Drag the box to crop the canvas. Return applies, Esc cancels."
        case .perspectiveCrop: "Click the four corners of something seen at an angle: Return squares it up into the canvas."
        case .eyedropper: "Click to pick the foreground colour from the image."
        case .colorSampler: "Click to place a colour sampler (up to 10): the Info panel\(psKeyHint("panels.info")) reads them out. Drag one to move it, ⌥-click to delete."
        case .ruler: "Drag to measure a distance and an angle. Straighten Layer makes the line level; ⌥-drag from an end adds a second line."
        case .note: "Click to leave a note on the picture and write it in the Notes panel. Drag one to move it. Notes never export."
        case .frame: "Drag to draw a frame, then drop a photo on it. Drawn over a photo layer, it shows the photo through the frame. Double-click a frame to move the photo inside it."
        case .count: "Click things to count them: each gets a number. Drag a marker to move it, ⌥-click to delete it."
        case .historyBrush: "Paint a History state or snapshot back. Set the source in the History panel's brush column."
        case .spotHealing: "Paint over spots: it fills from around them."
        case .healing: "⌥-click a source, then paint to blend its texture in."
        case .remove: "Paint over something to make it disappear."
        case .patch: "Draw around an area, then drag it to clean texture to patch it in. Destination mode copies instead."
        case .contentAwareMove: "Select something, then drag it: it moves (or extends) and the hole fills itself."
        case .redEye: "Click a red pupil to darken it."
        case .brush: "Paint with the foreground colour: on a pixel layer, or its mask when targeted. ⌥ picks a colour."
        case .pencil: "Hard-edged, aliased painting with the foreground colour."
        case .mixerBrush: "Paints by mixing its colour with the canvas, like wet paint. ⌥-click loads paint from the image."
        case .cloneStamp: "⌥-click a source, then paint to copy it exactly."
        case .eraser: "Erase a pixel layer's paint. On a smart object it erases non-destructively."
        case .backgroundEraser: "Drag along an edge: the colour under the crosshair goes, the rest stays."
        case .magicEraser: "Click a colour: the pixels like it become transparent."
        case .gradient: "Drag to draw a foreground-to-background gradient, or to fade the targeted mask."
        case .paintBucket: "Click to fill similar colours with the foreground colour."
        case .blur: "Paint to soften edges and detail. ⌥: Sharpen."
        case .sharpen: "Paint to bring out edges and detail. ⌥: Blur."
        case .smudge: "Drag to push paint and pixels along the stroke. ⌥: Finger Painting."
        case .dodge: "Paint to lighten, on a 50% grey Overlay layer (non-destructive). ⌥: Burn."
        case .burn: "Paint to darken, on a 50% grey Overlay layer (non-destructive). ⌥: Dodge."
        case .sponge: "Paint to desaturate, through a Hue/Saturation layer's mask. ⌥: restore."
        case .pen, .freeformPen: "Draw paths with anchor points and curves."
        case .addAnchor, .deleteAnchor, .convertPoint: "Edit a path's anchor points."
        case .type, .verticalType: "Click for point text, drag for a paragraph. On a path the text runs along it, inside a closed one it fills it."
        case .typeMask, .verticalTypeMask: "Type that becomes a selection: click or drag, type, then ⌘Return."
        case .pathSelection, .directSelection: "Select and move paths and anchors."
        case .rectangle, .ellipse, .polygon, .line, .triangle, .customShape: "Drag to draw a shape layer."
        case .hand: "Drag to move around the canvas. Hold Space with any tool to do the same."
        case .rotateView: "Drag to turn the canvas on screen. ⇧ snaps to 15°, double-click resets. The document isn't rotated."
        case .zoom: "Click to zoom in, ⌥-click to zoom out, drag left or right to zoom smoothly."
        }
    }

    @MainActor var keyLabel: String { key.map { String($0).uppercased() } ?? "" }
}

/// Photoshop's tool bar: one column of tool groups, each showing its last-used tool, with a
/// flyout on long press or right-click, and the colour swatches at the bottom.
struct PSToolBar: View {
    @Bindable var session: DocumentSession
    @State private var hovered: PSTool?
    @State private var shown: PSTool?
    @State private var hoverTask: Task<Void, Never>?
    private var chrome: PSChromeState { .shared }
    private var bar: ToolBarSettings { .shared }
    /// The Extra Tools' place in `chrome.flyout` and `groupChoice`.
    private static let extras = -1
    private static let screenModes = -2

    var body: some View {
        let _ = PaintOptions.install()          // painting tools' options bars
        let _ = NewToolOptions.install()        // Magnetic Lasso, Single Row/Column, Blur/Sharpen/Smudge, Mixer Brush
        ViewThatFits(in: .vertical) {
            column
            // a low window, or a long bar: it scrolls, and a tool's card still shows beside it
            ScrollView(showsIndicators: false) { column }.scrollClipDisabled().mask(Rectangle().padding(.trailing, -300))
        }
        .frame(width: PSLook.toolBarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(PSLook.bar)
    }

    private var column: some View {
        VStack(spacing: 2) {
            ForEach(Array(bar.groups.enumerated()), id: \.offset) { i, group in
                if i > 0, section(group) != section(bar.groups[i - 1]) { line(3) }
                slot(i, group)
            }
            if bar.shows(.editToolbar) { more }
            if !bar.groups.isEmpty, bar.shows(.colors) || bar.shows(.quickMask) || bar.shows(.screenMode) { line(4) }
            if bar.shows(.colors) { PSColorSwatches(session: session).padding(.bottom, 4) }
            if bar.shows(.quickMask) { quickMask }
            if bar.shows(.screenMode) { screenMode }
        }
        .padding(.vertical, 8)
        .frame(width: PSLook.toolBarWidth)
    }

    private func section(_ g: [PSTool]) -> Int { ToolBarLayout.section(g.map(\.rawValue)) }
    private func line(_ gap: CGFloat) -> some View { Rectangle().fill(Color.white.opacity(0.08)).frame(width: 22, height: 1).padding(.vertical, gap) }

    // MARK: The widgets

    /// "…": the Extra Tools and Edit Toolbar…; it shows an extra tool while that's in use.
    private var more: some View {
        let t = bar.isExtra(session.tool) ? session.tool : nil
        return icon(t?.symbol ?? "ellipsis", on: t != nil)
            .onTapGesture { open(Self.extras) }
            .overlay { RightClickCatcher { open(Self.extras) } }
            .popover(isPresented: flyout(Self.extras), arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 0) {
                    if !bar.extras.isEmpty {
                        let tools = PSToolFlyout(group: bar.extras.flatMap { $0 }, session: session) { chrome.flyout = nil }
                        if bar.extras.flatMap({ $0 }).count > 24 { ScrollView { tools }.frame(height: 600) } else { tools }
                        Divider()
                    }
                    Button { chrome.flyout = nil; PSShortcutActions.perform("edit.toolbar") } label: {
                        Text("Edit Toolbar…").font(.system(size: 12)).padding(.horizontal, 10).frame(height: 26).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(minWidth: 150)
            }
            .help(t?.label ?? (bar.extras.isEmpty ? "Edit Toolbar" : "Extra Tools and Edit Toolbar"))
            .accessibilityLabel("Extra Tools").accessibilityAddTraits(.isButton)
    }

    private var quickMask: some View {
        let on = session.active?.quickMask == true
        return icon("rectangle.inset.filled", on: on)
            .onTapGesture { PSShortcutActions.perform("select.quickMask") }
            .opacity(session.active == nil ? 0.4 : 1)
            .help((on ? "Edit in Standard Mode" : "Edit in Quick Mask Mode") + psKeyHint("tool.quickMask"))
            .accessibilityLabel("Quick Mask Mode").accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private var screenMode: some View {
        icon("macwindow", on: false)
            .onTapGesture { PSScreenMode.cycle(forward: true) }
            .onLongPressGesture(minimumDuration: 0.35) { open(Self.screenModes) }
            .overlay { RightClickCatcher { open(Self.screenModes) } }
            .popover(isPresented: flyout(Self.screenModes), arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(PSScreenMode.allCases, id: \.self) { m in
                        Button { chrome.flyout = nil; PSScreenMode.set(m) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark").opacity(PSScreenMode.current == m ? 1 : 0).frame(width: 14)
                                Text(m.label).font(.system(size: 12))
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 6).frame(height: 24).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(5).frame(minWidth: 240)
            }
            .help("Change the screen mode" + psKeyHint("tool.screenMode"))
            .accessibilityLabel("Screen Mode").accessibilityAddTraits(.isButton)
    }

    private func icon(_ symbol: String, on: Bool) -> some View {
        Image(systemName: symbol).font(.system(size: 14)).frame(width: 30, height: 26)
            .background(on ? PSLook.accent : .clear, in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(on ? Color.white : Color.primary.opacity(0.85)).contentShape(Rectangle())
    }

    private func flyout(_ i: Int) -> Binding<Bool> { Binding(get: { chrome.flyout == i }, set: { if !$0, chrome.flyout == i { chrome.flyout = nil } }) }

    // MARK: The tools

    /// The tool a group shows: the active tool if it's in the group, else the group's last choice.
    private func shownTool(_ i: Int, _ group: [PSTool]) -> PSTool {
        if group.contains(session.tool) { return session.tool }
        return session.groupChoice[i].flatMap { group.contains($0) ? $0 : nil } ?? group[0]
    }

    private func slot(_ i: Int, _ group: [PSTool]) -> some View {
        let t = shownTool(i, group)
        let active = group.contains(session.tool)
        return ZStack(alignment: .bottomTrailing) {
            Image(systemName: t.symbol)
                .font(.system(size: 14))
                .frame(width: 30, height: 26)
                .background(active ? PSLook.accent : .clear, in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(active ? Color.white : t.isAvailable ? Color.primary.opacity(0.85) : Color.secondary.opacity(0.35))
            if group.count > 1 {
                Path { p in p.move(to: CGPoint(x: 4, y: 0)); p.addLine(to: CGPoint(x: 4, y: 4)); p.addLine(to: CGPoint(x: 0, y: 4)); p.closeSubpath() }
                    .fill(active ? Color.white.opacity(0.85) : Color.secondary.opacity(0.7))
                    .frame(width: 4, height: 4)
                    .offset(x: -2, y: -2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { pick(t) }
        .onLongPressGesture(minimumDuration: 0.35) { if group.count > 1 { open(i) } }
        .overlay { RightClickCatcher { if group.count > 1 { open(i) } } }
        .onHover { inside in hover(t, inside) }
        .popover(isPresented: flyout(i), arrowEdge: .trailing) {
            PSToolFlyout(group: group, session: session) { chrome.flyout = nil }
        }
        .overlay(alignment: .leading) {
            if shown == t, chrome.flyout == nil { PSToolCard(tool: t).offset(x: 38).fixedSize().allowsHitTesting(false).transition(.opacity) }
        }
        .zIndex(shown == t ? 1 : 0)
        .accessibilityLabel(t.label)
        .accessibilityAddTraits(.isButton)
    }

    private func open(_ i: Int) {
        shown = nil
        chrome.flyout = i
    }

    private func pick(_ t: PSTool) {
        guard t.isAvailable else { return }
        // Photoshop: double-click the Hand for Fit on Screen, the Zoom tool for 100%
        if NSApp.currentEvent?.clickCount == 2, let doc = session.active {
            if t == .hand { doc.fitOnScreen() } else if t == .zoom { doc.actualPixels() }
        }
        session.spring.cancel()
        session.tool = t
        session.remember(t)
    }

    /// Photoshop-style: the card appears after a short rest, then follows the pointer from tool to tool.
    private func hover(_ t: PSTool, _ inside: Bool) {
        hoverTask?.cancel()
        if inside {
            hovered = t
            if shown != nil { shown = t; return }
            hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                if !Task.isCancelled, hovered == t { withAnimation(.easeOut(duration: 0.12)) { shown = t } }
            }
        } else if hovered == t {
            hovered = nil
            hoverTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                if !Task.isCancelled, hovered == nil { withAnimation(.easeOut(duration: 0.1)) { shown = nil } }
            }
        }
    }
}

/// A group's flyout: every tool with its shortcut; later-phase tools show dimmed.
struct PSToolFlyout: View {
    let group: [PSTool]
    @Bindable var session: DocumentSession
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(group) { t in
                Button {
                    guard t.isAvailable else { return }
                    session.tool = t
                    session.remember(t)
                    done()
                } label: {
                    HStack(spacing: 8) {
                        Rectangle().fill(session.tool == t ? Color.white : .clear).frame(width: 3, height: 14)
                        Image(systemName: t.symbol).frame(width: 18)
                        Text(t.label).font(.system(size: 12))
                        Spacer(minLength: 16)
                        Text(t.keyLabel).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 6).frame(height: 24)
                    .background(session.tool == t ? PSLook.accent.opacity(0.9) : .clear, in: RoundedRectangle(cornerRadius: 3))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(t.isAvailable ? 1 : 0.4)
                .help(t.isAvailable ? t.blurb : "Comes in phase \(t.phase)")
            }
        }
        .padding(5)
        .frame(minWidth: 230)
    }
}

/// The hover card next to a tool: name, shortcut and what it does.
struct PSToolCard: View {
    let tool: PSTool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(tool.label).font(.system(size: 12, weight: .semibold))
                if !tool.keyLabel.isEmpty {
                    Text(tool.keyLabel).font(.system(size: 10, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
                }
            }
            Text(tool.isAvailable ? tool.blurb : "Coming in phase \(tool.phase).").font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(width: 220, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.1), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 8, y: 3)
    }
}

/// Foreground / background colour, with Photoshop's reset (D) and swap (X) icons.
struct PSColorSwatches: View {
    @Bindable var session: DocumentSession

    var body: some View {
        VStack(spacing: 3) {
            ZStack(alignment: .topLeading) {
                chip(session.background).offset(x: 9, y: 9)
                    .onTapGesture { session.sheet = .colorPicker(foreground: false) }
                    .help("Background colour: click for the Color Picker")
                chip(session.foreground)
                    .onTapGesture { session.sheet = .colorPicker(foreground: true) }
                    .help("Foreground colour: click for the Color Picker")
            }
            .frame(width: 27, height: 27, alignment: .topLeading)
            HStack(spacing: 5) {
                Button { session.resetColors() } label: {
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(.white).frame(width: 6, height: 6).offset(x: 3, y: 3)
                        Rectangle().fill(.black).frame(width: 6, height: 6).border(Color.gray, width: 0.5)
                    }.frame(width: 10, height: 10)
                }
                .buttonStyle(.plain).help("Default colours" + psKeyHint("tool.defaultColors"))
                Button { session.swapColors() } label: {
                    Image(systemName: "arrow.left.arrow.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(-45))
                }
                .buttonStyle(.plain).help("Swap colours" + psKeyHint("tool.swapColors"))
            }
            .foregroundStyle(.secondary)
        }
    }

    private func chip(_ c: RGB) -> some View {
        Rectangle().fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b))
            .frame(width: 17, height: 17)
            .overlay(Rectangle().stroke(Color.white.opacity(0.75), lineWidth: 1))
            .overlay(Rectangle().stroke(Color.black, lineWidth: 0.5).padding(-1))
    }
}

/// The system colour panel, editing the foreground or background colour.
@MainActor final class PSColorPanel: NSObject {
    static let shared = PSColorPanel()
    private var target: ReferenceWritableKeyPath<DocumentSession, RGB>?
    private weak var session: DocumentSession?

    static func edit(_ kp: ReferenceWritableKeyPath<DocumentSession, RGB>, session: DocumentSession) {
        let me = shared
        me.target = kp
        me.session = session
        let c = session[keyPath: kp]
        let p = NSColorPanel.shared
        p.setTarget(nil); p.setAction(nil)
        p.color = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
        p.setTarget(me)
        p.setAction(#selector(changed(_:)))
        p.orderFront(nil)
    }

    @objc private func changed(_ p: NSColorPanel) {
        guard let target, let session, let c = p.color.usingColorSpace(.sRGB) else { return }
        session[keyPath: target] = RGB(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    }
}

/// Catches a right-click on a SwiftUI view (and lets left clicks through).
struct RightClickCatcher: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> CatcherView { CatcherView() }
    func updateNSView(_ v: CatcherView, context: Context) { v.action = action }

    final class CatcherView: NSView {
        var action: (() -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let e = NSApp.currentEvent, e.type == .rightMouseDown || (e.type == .leftMouseDown && e.modifierFlags.contains(.control)) else { return nil }
            return super.hitTest(point)
        }
        override func rightMouseDown(with event: NSEvent) { action?() }
        override func mouseDown(with event: NSEvent) { action?() }
    }
}
