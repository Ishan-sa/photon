import AppKit
import PhotonCore
import SwiftUI

// Photoshop's Timeline panel (Window ▸ Timeline), across the bottom of the document: Create Video
// Timeline (VideoTimelineView.swift) or Create Frame Animation, then the frames with their delays, Looping, the playback buttons, Tween, Duplicate and
// Delete, and the panel menu at the right.

struct TimelinePanel: View {
    @Bindable var doc: DocumentModel
    private var height: CGFloat { doc.document.video != nil ? 236 : 176 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Timeline").font(.system(size: 11, weight: .semibold))
                Spacer()
                if doc.document.animation != nil { FrameMenu(doc: doc) } else { VideoTimelineMenu(doc: doc) }
                Button { TimelineUI.toggle() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("Close the Timeline").accessibilityLabel("Close Timeline")
            }
            .padding(.horizontal, 10).frame(height: 26).background(PSLook.bar)
            Rectangle().fill(PSLook.line).frame(height: 1)
            if doc.document.animation != nil { FrameStrip(doc: doc) } else if doc.document.video != nil { VideoTimelineView(doc: doc) } else { start }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .background(PSLook.dock)
    }

    private var start: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button("Create Video Timeline") { doc.createVideoTimeline() }.disabled(doc.canvas.isFlat)
                Button("Create Frame Animation") { doc.createFrameAnimation() }.disabled(doc.canvas.isFlat)
            }
            .disabled(doc.document.layers.isEmpty)
            Text("A video timeline has a bar for each layer, with keyframes, clips and sound. A frame animation has frames, for a GIF.").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FrameStrip: View {
    @Bindable var doc: DocumentModel
    @State private var thumbs = FrameThumbs()
    private var player: FramePlayer { .shared }

    var body: some View {
        if let a = doc.document.animation {
            let picked = doc.pickedFrames, playing = player.isPlaying(doc)
            VStack(spacing: 0) {
                ScrollViewReader { to in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 6) {
                            ForEach(Array(a.frames.enumerated()), id: \.element.id) { i, f in
                                cell(i, f, on: playing ? player.frame == f.id : picked.contains(f.id), current: (playing ? player.frame : a.current) == f.id)
                                    .id(f.id)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: a.current) { _, id in to.scrollTo(id) }
                }
                .frame(maxHeight: .infinity)
                Rectangle().fill(PSLook.line).frame(height: 1)
                bar(a, playing: playing, picked: picked)
            }
            .task(id: doc.revision) { await thumbs.update(doc) }
            .onDisappear { if player.isPlaying(doc) { player.stop() } }
        }
    }

    private func cell(_ i: Int, _ f: FrameAnimation.Frame, on: Bool, current: Bool) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 0) {
                Text("\(i + 1)").font(.system(size: 9)).monospacedDigit()
                Spacer()
                if f.disposal != .automatic { Image(systemName: f.disposal == .dispose ? "trash" : "square.stack").font(.system(size: 8)).help("Disposal: \(f.disposal.label)") }
            }
            .frame(width: FrameThumbs.size)
            ZStack {
                Color(white: 0.8)
                if let img = thumbs.images[f.id] { Image(decorative: img, scale: 2).resizable().aspectRatio(contentMode: .fit) }
            }
            .frame(width: FrameThumbs.size, height: 62)
            .overlay(Rectangle().stroke(current ? Color.white : .black.opacity(0.6), lineWidth: current ? 2 : 1))
            .contentShape(Rectangle())
            .onTapGesture {
                let k = NSEvent.modifierFlags
                doc.selectFrame(f.id, adding: k.contains(.command), range: k.contains(.shift))
            }
            .draggable(f.id.uuidString)
            Menu {
                ForEach([0, 0.1, 0.2, 0.5, 1, 2, 5, 10], id: \.self) { s in Button(s == 0 ? "No delay" : FrameDelay.label(s)) { target(f.id); doc.setFrameDelay(s) } }
                Divider()
                Button("Other…") { target(f.id); FrameDelay.present(doc, start: f.delay) }
            } label: { Text(FrameDelay.label(f.delay)).font(.system(size: 10)).monospacedDigit() }
            .menuStyle(.borderlessButton).fixedSize().help("Selects frame delay time")
        }
        .padding(4)
        .background(on ? PSLook.accent.opacity(0.75) : PSLook.card, in: RoundedRectangle(cornerRadius: 4))
        .contextMenu {
            Picker("Disposal", selection: Binding(get: { f.disposal }, set: { target(f.id); doc.setFrameDisposal($0) })) {
                ForEach(FrameAnimation.Disposal.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
        }
        .dropDestination(for: String.self) { ids, at in
            guard let from = ids.first.flatMap(UUID.init), let a = doc.document.animation, a.frame(from) != nil else { return false }
            let moving = doc.pickedFrames.contains(from) ? doc.pickedFrames : [from]
            doc.moveFrames(moving, to: at.x > 42 ? i + 1 : i)
            return true
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Frame \(i + 1)")
    }

    /// A frame's own menus work on the selection when it's in it, else on that frame.
    private func target(_ id: UUID) { if !doc.pickedFrames.contains(id) { doc.selectFrame(id) } }

    private func bar(_ a: FrameAnimation, playing: Bool, picked: Set<UUID>) -> some View {
        HStack(spacing: 10) {
            LoopMenu(doc: doc)
            tool("backward.end.fill", "Selects first frame", false) { doc.goToFrame(first: true) }
            tool("backward.frame.fill", "Selects previous frame", a.frames.count < 2) { doc.stepFrame(-1) }
            tool(playing ? "stop.fill" : "play.fill", playing ? "Stops animation" : "Plays animation", a.frames.count < 2) { FramePlayer.shared.toggle(doc) }
            tool("forward.frame.fill", "Selects next frame", a.frames.count < 2) { doc.stepFrame(1) }
            Divider().frame(height: 14)
            tool("square.on.square.dashed", "Tweens animation frames", a.tweenChoices(picked).isEmpty) { TweenDialog.present(doc) }
            tool("plus.square", "Duplicates selected frames", false) { doc.newFrame() }
            tool("trash", "Deletes selected frames", a.frames.count < 2) { doc.deletePickedFrames() }
            Spacer()
            Text("\(a.frames.count) frame\(a.frames.count == 1 ? "" : "s"), \(a.duration.formatted(.number.precision(.fractionLength(0...2)))) s").font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.horizontal, 10).frame(height: 28).background(PSLook.bar)
    }

    private func tool(_ icon: String, _ help: String, _ off: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: icon).font(.system(size: 11)).frame(minWidth: 18, minHeight: 20).contentShape(Rectangle()) }
            .buttonStyle(.borderless).help(help).accessibilityLabel(help).disabled(off)
    }
}

/// Selects looping options: Once, 3 Times, Forever, Other….
struct LoopMenu: View {
    @Bindable var doc: DocumentModel
    var body: some View {
        Menu {
            Button("Once") { doc.setLooping(1) }
            Button("3 times") { doc.setLooping(3) }
            Button("Forever") { doc.setLooping(0) }
            Divider()
            Button("Other…") { LoopCount.present(doc) }
        } label: { Text(doc.document.animation?.loopsLabel ?? "").font(.system(size: 11)) }
        .menuStyle(.borderlessButton).fixedSize().help("Selects looping options")
    }
}

/// The panel menu.
private struct FrameMenu: View {
    @Bindable var doc: DocumentModel
    var body: some View {
        if let a = doc.document.animation {
            let one = a.frames.count < 2
            Menu {
                Button("New Frame") { doc.newFrame() }
                Button("Delete Frame") { doc.deletePickedFrames() }.disabled(one)
                Button("Delete Animation") { doc.deleteFrameAnimation() }
                Divider()
                Button(doc.pickedFrames.count > 1 ? "Copy Frames" : "Copy Frame") { doc.copyFrames() }
                Button(TimelineUI.shared.copied.count > 1 ? "Paste Frames…" : "Paste Frame…") { PasteFramesDialog.present(doc) }.disabled(TimelineUI.shared.copied.isEmpty)
                Button("Select All Frames") { doc.selectAllFrames() }
                Menu("Go To") {
                    Button("Next Frame") { doc.stepFrame(1) }
                    Button("Previous Frame") { doc.stepFrame(-1) }
                    Button("First Frame") { doc.goToFrame(first: true) }
                    Button("Last Frame") { doc.goToFrame(first: false) }
                }
                Divider()
                Button("Tween…") { TweenDialog.present(doc) }.disabled(a.tweenChoices(doc.pickedFrames).isEmpty)
                Button("Reverse Frames") { doc.reversePickedFrames() }.disabled(one)
                Button("Optimize Animation…") { OptimizeAnimationDialog.present(doc) }
                Divider()
                Button("Make Frames From Layers") { doc.makeFramesFromLayers() }
                Button("Flatten Frames Into Layers") { doc.flattenFramesIntoLayers() }
                Button("Convert to Video Timeline") { doc.convertToVideoTimeline() }
                Button("Match Layer Across Frames…") { MatchLayersDialog.present(doc) }.disabled(one || doc.selectedLayerIDs.isEmpty)
                Divider()
                Toggle("Create New Layer for Each New Frame", isOn: Binding(get: { a.newLayerPerFrame }, set: { _ in doc.frameOption("Create New Layer for Each New Frame", \.newLayerPerFrame) }))
                Toggle("New Layers Visible in All Frames", isOn: Binding(get: { a.newLayersInAllFrames }, set: { _ in doc.frameOption("New Layers Visible in All Frames", \.newLayersInAllFrames) }))
                Toggle("Propagate Frame 1", isOn: Binding(get: { a.propagateFrame1 }, set: { _ in doc.frameOption("Propagate Frame 1", \.propagateFrame1) }))
            } label: { Image(systemName: "line.3.horizontal") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22).help("Timeline panel menu").accessibilityLabel("Timeline panel menu")
        }
    }
}
