import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

struct NeuralView: View {
    @Bindable var session: NeuralSession
    let ok: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    NeuralPicture(session: session)
                    strip
                }
                Divider()
                list.frame(width: 250)
                Divider()
                settings.frame(width: 345)
            }
            Divider()
            bottom
        }
        .background(Color(white: 0.17))
        .font(.system(size: 12))
    }

    // MARK: Filters

    private var groups: [(String, [NeuralKind])] {
        NeuralKind.allCases.reduce(into: []) { g, k in if g.last?.0 == k.group { g[g.count - 1].1.append(k) } else { g.append((k.group, [k])) } }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(groups, id: \.0) { g in
                    Text(g.0).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
                    ForEach(g.1, id: \.self) { row($0) }
                }
            }
            .padding(.bottom, 10)
        }
    }

    private func row(_ k: NeuralKind) -> some View {
        let why = session.cannot(k), missing = session.missing(k) != nil
        return HStack(spacing: 8) {
            Text(k.label).foregroundStyle(why == nil ? Color.primary : Color.secondary).lineLimit(1)
            Spacer(minLength: 4)
            if why == nil {
                Toggle(k.label, isOn: Binding(get: { session.on.contains(k) }, set: { session.setOn(k, $0) })).toggleStyle(.switch).controlSize(.mini).labelsHidden()
            } else {
                Text(missing ? "Needs a model" : "Not in Grayscale").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12).frame(height: 28)
        .background(session.selected == k ? Color.accentColor.opacity(0.3) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { session.selected = k }
        .help(why ?? k.about)
        .accessibilityAddTraits(session.selected == k ? .isSelected : [])
    }

    // MARK: Settings

    private var settings: some View {
        let k = session.selected
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(k.label).font(.headline)
                    Spacer()
                    if !k.params.isEmpty {
                        Button { session.reset(k) } label: { Image(systemName: "arrow.counterclockwise") }.buttonStyle(.borderless).help("Reset \(k.label)")
                    }
                }
                Text(k.about).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let m = session.missing(k) { needs(k, m) }
                if !k.isWaiting {
                    Group {
                        if k.takesReference { reference(k) }
                        ForEach(k.params, id: \.key) { p in
                            SmartFilterParamRow(param: p, value: Binding(get: { session[k][p.key] }, set: { session.set(k, p.key, $0) }))
                                .disabled(k == .depthBlur && session[k]["subject"] >= 0.5 && (p.key == "distance" || p.key == "range"))
                        }
                    }
                    .disabled(session.cannot(k) != nil && !partly(k))
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Only some of its settings need the model that isn't there: they can be put back.
    private func partly(_ k: NeuralKind) -> Bool { k == .photoRestoration || k == .superZoom }

    private func needs(_ k: NeuralKind, _ m: NeuralModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(k.isWaiting ? "It can't be run yet: Photon has no model for it." : "The model isn't installed.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Grid(alignment: .topLeading, horizontalSpacing: 8, verticalSpacing: 4) {
                ForEach([("Needs", m.name), ("From", m.source), ("License", m.license), ("Size", m.size)], id: \.0) { r in
                    GridRow { Text(r.0).foregroundStyle(.secondary); Text(r.1).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                }
            }
            if let i = m.install { Text(i).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
        }
        .font(.system(size: 11)).padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.12)))
    }

    private func reference(_ k: NeuralKind) -> some View {
        HStack {
            Text("Reference:").frame(width: 80, alignment: .leading)
            Menu(session[k].reference?.name ?? "None") {
                ForEach(session.references) { l in Button(l.name) { session.useReference(layer: l.id) } }
                if !session.references.isEmpty { Divider() }
                Button("Picture…") { choosePicture() }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func choosePicture() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        guard p.runModal() == .OK, let u = p.url else { return }
        session.useReference(file: u)
    }

    // MARK: Under the picture

    private var strip: some View {
        HStack(spacing: 10) {
            Picker("", selection: $session.fit) { Text("Fit").tag(true); Text("100%").tag(false) }.pickerStyle(.segmented).labelsHidden().frame(width: 120)
            Toggle("Preview", isOn: $session.preview).toggleStyle(.checkbox)
            if session.rendering && !session.committing { ProgressView().controlSize(.small) }
            if let p = session.problem { Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow).lineLimit(2).help(p) }
            else { Text(session.note).foregroundStyle(.secondary).lineLimit(2) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).frame(height: 40)
        .disabled(session.committing)
    }

    private var bottom: some View {
        HStack(spacing: 10) {
            Text("Nothing leaves this Mac.").foregroundStyle(.secondary)
            Spacer()
            if session.committing {
                ProgressView(value: session.progress).frame(width: 220)
                Button("Stop", action: cancel)
            }
            Text("Output:")
            Picker("", selection: $session.output) {
                ForEach(NeuralOutput.allCases, id: \.self) { o in Text(o.label).tag(o).disabled(session.blocked(o)) }
            }
            .labelsHidden().frame(width: 170).disabled(session.committing || session.editing != nil)
            PSCancelButton(cancel: cancel, reset: { session.resetAll() }).disabled(session.committing)
            Button("OK", action: ok).keyboardShortcut(.defaultAction).disabled(session.committing || session.cannotRun != nil).help(session.cannotRun ?? "")
        }
        .padding(12)
    }
}

/// The preview: the whole layer, or at 100% a part of it that a drag moves.
struct NeuralPicture: View {
    let session: NeuralSession
    @Environment(\.displayScale) private var scale
    @State private var from: CGPoint?

    var body: some View {
        GeometryReader { g in
            let r = area(g.size)
            ZStack(alignment: .topLeading) {
                Color(white: 0.11)
                if let i = session.shown {
                    Image(decorative: i, scale: 1).resizable().interpolation(session.fit ? .high : .none).frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                }
                if session.fit, let z = session.zoomFrame {
                    Rectangle().stroke(Color.white, lineWidth: 1.5).shadow(color: .black, radius: 1)
                        .frame(width: z.width * r.width, height: z.height * r.height).offset(x: r.minX + z.minX * r.width, y: r.minY + z.minY * r.height)
                }
            }
            .clipped().contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { d in drag(d, r) }.onEnded { _ in from = nil })
            .onAppear { measure(g.size) }
            .onChange(of: g.size) { _, n in measure(n) }
            .onChange(of: scale) { measure(g.size) }
        }
    }

    private func measure(_ s: CGSize) { session.viewport = CGSize(width: (s.width * scale).rounded(.down), height: (s.height * scale).rounded(.down)) }

    private func area(_ s: CGSize) -> CGRect {
        guard session.size.width > 0, session.size.height > 0 else { return .zero }
        var w = session.part.width / scale, h = session.part.height / scale
        if session.fit {
            let k = min((s.width - 24) / session.size.width, (s.height - 24) / session.size.height, 1 / scale * max(1, 400 / max(session.size.width, session.size.height)))
            w = session.size.width * k; h = session.size.height * k
        }
        return CGRect(x: ((s.width - w) / 2).rounded(), y: ((s.height - h) / 2).rounded(), width: w, height: h)
    }

    private func drag(_ d: DragGesture.Value, _ r: CGRect) {
        if session.fit {
            guard let z = session.zoomFrame, r.width > 0, r.height > 0 else { return }
            let s = from ?? CGPoint(x: z.midX, y: z.midY)
            from = s
            session.moveZoom(to: CGPoint(x: s.x + d.translation.width / r.width, y: s.y + d.translation.height / r.height))
        } else {
            let p = session.part, s = from ?? CGPoint(x: p.midX / session.size.width, y: p.midY / session.size.height)
            from = s
            session.look(at: CGPoint(x: s.x - d.translation.width * scale / session.size.width, y: s.y - d.translation.height * scale / session.size.height))
        }
    }
}
