import AppKit
import PhotonCore
import SwiftUI

// The Layer Style dialog's right-hand panes, one per style, with Photoshop's groups and labels.

/// Blending Options: General Blending, Advanced Blending (Fill, Channels, Knockout, the five
/// checkboxes), Blend If, as in Photoshop.
struct BlendingOptionsPane: View {
    @Bindable var editor: LayerStyleEditor
    @State private var channel: BlendIfChannel = .gray

    var body: some View {
        let isGroup = editor.work.isGroup, gray = editor.doc.document.canvas.isGray, ink = editor.doc.document.canvas.isCMYK, lab = editor.doc.document.canvas.isLab
        let channel = lab && channel == .gray ? BlendIfChannel.red : channel          // Lightness: there is no Gray
        VStack(alignment: .leading, spacing: 14) {
            Text("Blending Options").font(.headline)
            FXSection(title: "General Blending") {
                FXRow(label: "Blend Mode:") {
                    if isGroup && DocumentLayerOps.isPassThroughGroup(editor.work) {
                        Text("Pass Through").foregroundStyle(.secondary)
                    } else {
                        FXModePopup(mode: binding(\.blend))
                    }
                }
                FXPercent(label: "Opacity:", value: binding(\.opacity))
            }
            FXSection(title: "Advanced Blending") {
                FXPercent(label: "Fill Opacity:", value: binding(\.fill))
                FXRow(label: "Channels:") {
                    if gray {
                        Toggle("Gray", isOn: .constant(true)).toggleStyle(.checkbox).disabled(true)       // the only one
                    } else if ink {
                        Toggle("C", isOn: adv(\.red)).toggleStyle(.checkbox)
                        Toggle("M", isOn: adv(\.green)).toggleStyle(.checkbox)
                        Toggle("Y", isOn: adv(\.blue)).toggleStyle(.checkbox)
                        Toggle("K", isOn: Binding(get: { editor.work.blending.black != false }, set: { adv(\.black).wrappedValue = $0 ? nil : false })).toggleStyle(.checkbox)
                    } else if lab {
                        Toggle("L", isOn: adv(\.red)).toggleStyle(.checkbox)
                        Toggle("a", isOn: adv(\.green)).toggleStyle(.checkbox)
                        Toggle("b", isOn: adv(\.blue)).toggleStyle(.checkbox)
                    } else {
                        Toggle("R", isOn: adv(\.red)).toggleStyle(.checkbox)
                        Toggle("G", isOn: adv(\.green)).toggleStyle(.checkbox)
                        Toggle("B", isOn: adv(\.blue)).toggleStyle(.checkbox)
                    }
                }
                FXRow(label: "Knockout:") {
                    Picker("", selection: adv(\.knockout)) {
                        ForEach(AdvancedBlending.Knockout.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().frame(width: 100)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Blend Interior Effects as Group", isOn: adv(\.blendInteriorAsGroup))
                    Toggle("Blend Clipped Layers as Group", isOn: adv(\.blendClippedAsGroup))
                    Toggle("Transparency Shapes Layer", isOn: adv(\.transparencyShapesLayer))
                    Toggle("Layer Mask Hides Effects", isOn: adv(\.layerMaskHidesEffects))
                    Toggle("Vector Mask Hides Effects", isOn: adv(\.vectorMaskHidesEffects))
                }
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .padding(.leading, FXLayout.label + 8)
            }
            FXSection(title: "Blend If") {
                FXRow(label: "Blend If:") {
                    Picker("", selection: Binding(get: { channel }, set: { self.channel = $0 })) {
                        ForEach(gray ? [.gray] : lab ? [.red, .green, .blue] : ink ? BlendIfChannel.inkCases : BlendIfChannel.allCases) { Text(lab ? $0.labLabel : ink ? $0.inkLabel : $0.label).tag($0) }
                    }
                    .labelsHidden().frame(width: 100)
                }
                BlendIfSlider(title: "This Layer:", channel: channel, range: blendIf(\.this, channel), ink: ink, lab: lab)
                BlendIfSlider(title: "Underlying Layer:", channel: channel, range: blendIf(\.underlying, channel), ink: ink, lab: lab)
                Text("⌥-drag a slider to split it and fade the blend.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func binding<T>(_ kp: WritableKeyPath<DocLayer, T>) -> Binding<T> {
        Binding(get: { editor.work[keyPath: kp] }, set: { editor.work[keyPath: kp] = $0; editor.push() })
    }

    /// One Advanced Blending option (stored only when it differs from Photoshop's defaults).
    private func adv<T>(_ kp: WritableKeyPath<AdvancedBlending, T>) -> Binding<T> {
        Binding(get: { editor.work.blending[keyPath: kp] },
                set: { v in
                    var b = editor.work.blending
                    b[keyPath: kp] = v
                    editor.work.blending = b
                    editor.push()
                })
    }

    private func blendIf(_ kp: WritableKeyPath<BlendIf.Pair, BlendIfRange>, _ ch: BlendIfChannel) -> Binding<BlendIfRange> {
        return Binding(get: { (editor.work.blendIf ?? BlendIf())[ch][keyPath: kp] },
                       set: { v in
                           var b = editor.work.blendIf ?? BlendIf()
                           b[ch][keyPath: kp] = v
                           editor.work.blendIf = b.isDefault ? nil : b
                           editor.push()
                       })
    }
}

/// One style's pane.
struct StylePane: View {
    @Bindable var editor: LayerStyleEditor
    let index: Int

    var body: some View {
        let st = editor.styles[index]
        VStack(alignment: .leading, spacing: 14) {
            Text(st.kind.label).font(.headline)
            switch st {
            case .dropShadow, .innerShadow: shadow(st.kind == .dropShadow)
            case .outerGlow, .innerGlow: glow(st.kind == .outerGlow)
            case .stroke: stroke
            case .colorOverlay: colorOverlay
            case .gradientOverlay: gradientOverlay
            case .bevel: bevel
            case .satin: satin
            case .patternOverlay: patternOverlay
            }
            HStack {
                Spacer()
                Button("Reset to Default") { editor.resetToDefault(index) }
            }
        }
    }

    /// A binding to the style's payload, writing back through the editor.
    private func payload<T>(_ get: @escaping (LayerStyle) -> T?, _ make: @escaping (T) -> LayerStyle, _ fallback: T) -> Binding<T> {
        let i = index
        return Binding(get: { editor.styles.indices.contains(i) ? get(editor.styles[i]) ?? fallback : fallback },
                       set: { v in
                           var s = make(v)
                           if editor.styles.indices.contains(i) { s.enabled = editor.styles[i].enabled }
                           editor.setStyle(i, s)
                       })
    }

    /// The light angle: the document's Global Light when the style uses it, as in Photoshop.
    private func lightAngle(_ own: Binding<Double>, uses: Bool) -> Binding<Double> {
        Binding(get: { uses ? editor.lightAngle : own.wrappedValue },
                set: { if uses { editor.setLight(angle: $0) } else { own.wrappedValue = $0 } })
    }

    // MARK: Shadows

    @ViewBuilder private func shadow(_ drop: Bool) -> some View {
        let x = payload({ if case .dropShadow(let v) = $0 { v } else if case .innerShadow(let v) = $0 { v } else { nil } },
                        { drop ? .dropShadow($0) : .innerShadow($0) }, StyleShadow())
        FXSection(title: "Structure") {
            FXRow(label: "Blend Mode:") { FXModePopup(mode: x.blend); FXColorWell(color: x.color) }
            FXPercent(label: "Opacity:", value: x.opacity)
            FXAngle(label: "Angle:", angle: lightAngle(x.angle, uses: x.wrappedValue.useGlobalLight), global: x.useGlobalLight)
            FXSlider(label: "Distance:", value: x.distance, range: 0...300)
            FXSlider(label: drop ? "Spread:" : "Choke:", value: x.spread, range: 0...100, unit: "%")
            FXSlider(label: "Size:", value: x.size, range: 0...250)
        }
        FXSection(title: "Quality") {
            FXContourPicker(contour: x.contour, antiAlias: x.antiAlias)
            FXPercent(label: "Noise:", value: x.noise)
            if drop {
                FXRow(label: "") { Toggle("Layer Knocks Out Drop Shadow", isOn: x.knocksOut).toggleStyle(.checkbox) }
            }
        }
    }

    // MARK: Glows

    @ViewBuilder private func glow(_ outer: Bool) -> some View {
        let x = payload({ if case .outerGlow(let v) = $0 { v } else if case .innerGlow(let v) = $0 { v } else { nil } },
                        { outer ? .outerGlow($0) : .innerGlow($0) }, StyleGlow())
        FXSection(title: "Structure") {
            FXRow(label: "Blend Mode:") { FXModePopup(mode: x.blend) }
            FXPercent(label: "Opacity:", value: x.opacity)
            FXPercent(label: "Noise:", value: x.noise)
            FXRow(label: "Fill:") {
                Picker("", selection: Binding(get: { x.wrappedValue.gradient != nil },
                                              set: { on in
                                                  if !on { x.wrappedValue.gradient = nil; return }
                                                  guard x.wrappedValue.gradient == nil else { return }
                                                  var g = GradientFill()
                                                  g.stops = [GradientStop(0, x.wrappedValue.color), GradientStop(1, x.wrappedValue.color)]
                                                  g.opacities = [1, 0]
                                                  x.wrappedValue.gradient = g
                                              })) {
                    Text("Color").tag(false)
                    Text("Gradient").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 140)
            }
            FXRow(label: "") {
                if x.wrappedValue.gradient == nil {
                    FXColorWell(color: x.color)
                } else {
                    FXGradientPicker(gradient: Binding(get: { x.wrappedValue.gradient ?? GradientFill() }, set: { x.wrappedValue.gradient = $0 }))
                }
            }
        }
        FXSection(title: "Elements") {
            FXRow(label: "Technique:") {
                Picker("", selection: x.technique) { ForEach(GlowTechnique.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .labelsHidden().frame(width: 110)
            }
            if !outer {
                FXRow(label: "Source:") {
                    Picker("", selection: x.source) { ForEach(GlowSource.allCases, id: \.self) { Text($0.label).tag($0) } }
                        .pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden()
                }
            }
            FXSlider(label: outer ? "Spread:" : "Choke:", value: x.spread, range: 0...100, unit: "%")
            FXSlider(label: "Size:", value: x.size, range: 0...250)
        }
        FXSection(title: "Quality") {
            FXContourPicker(contour: x.contour, antiAlias: x.antiAlias)
            FXSlider(label: "Range:", value: x.range, range: 1...100, unit: "%")
        }
    }

    // MARK: Stroke

    @ViewBuilder private var stroke: some View {
        let x = payload({ if case .stroke(let v) = $0 { v } else { nil } }, { .stroke($0) }, StyleStroke())
        FXSection(title: "Structure") {
            FXSlider(label: "Size:", value: x.width, range: 1...250)
            FXRow(label: "Position:") {
                Picker("", selection: x.position) {
                    Text("Outside").tag(StrokeAlignment.outside)
                    Text("Inside").tag(StrokeAlignment.inside)
                    Text("Center").tag(StrokeAlignment.center)
                }
                .labelsHidden().frame(width: 110)
            }
            FXRow(label: "Blend Mode:") { FXModePopup(mode: x.blend) }
            FXPercent(label: "Opacity:", value: x.opacity)
        }
        FXSection(title: "Fill") {
            FXRow(label: "Fill Type:") {
                Picker("", selection: Binding(get: { x.wrappedValue.fillType },
                                              set: { t in
                                                  var v = x.wrappedValue
                                                  if t == .gradient, v.gradient == nil { v.gradient = GradientFill() }
                                                  if t == .pattern, v.pattern == nil { v.pattern = PatternFill(.checker) }
                                                  v.fillType = t
                                                  x.wrappedValue = v
                                              })) {
                    ForEach(StrokeFillType.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().frame(width: 110)
            }
            switch x.wrappedValue.fillType {
            case .color:
                FXRow(label: "Color:") { FXColorWell(color: x.color) }
            case .gradient:
                FXGradientFields(gradient: Binding(get: { x.wrappedValue.gradient ?? GradientFill() }, set: { x.wrappedValue.gradient = $0 }),
                                 align: x.alignWithLayer, shapeBurst: x.shapeBurst)
            case .pattern:
                FXPatternFields(pattern: Binding(get: { x.wrappedValue.pattern ?? PatternFill(.checker) }, set: { x.wrappedValue.pattern = $0 }))
            }
        }
    }

    // MARK: Overlays

    @ViewBuilder private var colorOverlay: some View {
        let x = payload({ if case .colorOverlay(let v) = $0 { v } else { nil } }, { .colorOverlay($0) }, StyleColorOverlay())
        FXSection(title: "Color") {
            FXRow(label: "Blend Mode:") { FXModePopup(mode: x.blend); FXColorWell(color: x.color) }
            FXPercent(label: "Opacity:", value: x.opacity)
        }
    }

    @ViewBuilder private var gradientOverlay: some View {
        let x = payload({ if case .gradientOverlay(let v) = $0 { v } else { nil } }, { .gradientOverlay($0) }, StyleGradientOverlay())
        FXSection(title: "Gradient") {
            FXRow(label: "Blend Mode:") { FXModePopup(mode: x.blend) }
            FXPercent(label: "Opacity:", value: x.opacity)
            FXGradientFields(gradient: x.gradient, align: x.alignWithLayer)
        }
    }

    // MARK: Satin

    @ViewBuilder private var satin: some View {
        let x = payload({ if case .satin(let v) = $0 { v } else { nil } }, { .satin($0) }, StyleSatin())
        FXSection(title: "Structure") {
            FXRow(label: "Blend Mode:") { FXModePopup(mode: x.blend); FXColorWell(color: x.color) }
            FXPercent(label: "Opacity:", value: x.opacity)
            FXAngle(label: "Angle:", angle: x.angle)
            FXSlider(label: "Distance:", value: x.distance, range: 1...250)
            FXSlider(label: "Size:", value: x.size, range: 0...250)
            FXContourPicker(contour: x.contour, antiAlias: x.antiAlias)
            FXRow(label: "") { Toggle("Invert", isOn: x.invert).toggleStyle(.checkbox) }
        }
    }

    // MARK: Pattern Overlay

    @ViewBuilder private var patternOverlay: some View {
        let x = payload({ if case .patternOverlay(let v) = $0 { v } else { nil } }, { .patternOverlay($0) }, StylePatternOverlay())
        FXSection(title: "Pattern") {
            FXRow(label: "Blend Mode:") { FXModePopup(mode: x.blend) }
            FXPercent(label: "Opacity:", value: x.opacity)
            FXPatternFields(pattern: x.pattern)
        }
    }

    // MARK: Bevel & Emboss

    @ViewBuilder private var bevel: some View {
        let x = payload({ if case .bevel(let v) = $0 { v } else { nil } }, { .bevel($0) }, StyleBevel())
        FXSection(title: "Structure") {
            FXRow(label: "Style:") {
                Picker("", selection: x.style) { ForEach(BevelStyle.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .labelsHidden().frame(width: 130)
            }
            FXRow(label: "Technique:") {
                Picker("", selection: x.technique) { ForEach(BevelTechnique.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .labelsHidden().frame(width: 130)
            }
            FXSlider(label: "Depth:", value: x.depth, range: 1...1000, unit: "%")
            FXRow(label: "Direction:") {
                Picker("", selection: x.up) { Text("Up").tag(true); Text("Down").tag(false) }
                    .pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden()
            }
            FXSlider(label: "Size:", value: x.size, range: 0...250)
            FXSlider(label: "Soften:", value: x.soften, range: 0...16)
        }
        FXSection(title: "Shading") {
            let uses = x.wrappedValue.useGlobalLight
            FXAngle(label: "Angle:", angle: lightAngle(x.angle, uses: uses), global: x.useGlobalLight)
            FXSlider(label: "Altitude:", value: Binding(get: { uses ? editor.lightAltitude : x.wrappedValue.altitude },
                                                        set: { if uses { editor.setLight(altitude: $0) } else { x.wrappedValue.altitude = $0 } }),
                     range: 0...90, unit: "°")
            FXContourPicker(label: "Gloss Contour:", contour: x.glossContour, antiAlias: x.glossAntiAlias)
            FXRow(label: "Highlight Mode:") { FXModePopup(mode: x.highlightBlend); FXColorWell(color: x.highlightColor) }
            FXPercent(label: "Opacity:", value: x.highlightOpacity)
            FXRow(label: "Shadow Mode:") { FXModePopup(mode: x.shadowBlend); FXColorWell(color: x.shadowColor) }
            FXPercent(label: "Opacity:", value: x.shadowOpacity)
        }
        FXSection(title: "Contour") {
            FXRow(label: "") { Toggle("Contour", isOn: x.contourEnabled).toggleStyle(.checkbox) }
            if x.wrappedValue.contourEnabled {
                FXContourPicker(contour: x.contour, antiAlias: x.contourAntiAlias)
                FXSlider(label: "Range:", value: x.contourRange, range: 1...100, unit: "%")
            }
        }
        FXSection(title: "Texture") {
            FXRow(label: "") { Toggle("Texture", isOn: x.textureEnabled).toggleStyle(.checkbox) }
            if x.wrappedValue.textureEnabled {
                FXPatternFields(pattern: x.texture, angle: false)
                FXSlider(label: "Depth:", value: x.textureDepth, range: -1000...1000, unit: "%")
                FXRow(label: "") { Toggle("Invert", isOn: x.textureInvert).toggleStyle(.checkbox) }
            }
        }
    }
}
