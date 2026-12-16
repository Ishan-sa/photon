import AppKit
import PhotonCore
import SwiftUI

/// Select People: finds the people on the photo (off the main thread, on its own copy of the photo),
/// shows each as a thumbnail to pick, plus the parts to mask, then makes the mask.
struct PeopleMaskSheet: View {
    @Bindable var model: LibraryModel
    let layerID: UUID
    @Environment(\.dismiss) private var dismiss

    private struct Found: Identifiable {
        let person: DetectedPerson
        let thumb: CGImage?
        var id: Int { person.index }
    }
    private enum Phase { case finding, found([Found]), failed }

    @State private var phase = Phase.finding
    @State private var everyone = true
    @State private var chosen: Set<Int> = []
    @State private var entire = true
    @State private var parts: Set<PersonPart> = [.face, .skin]
    @State private var op = 0                       // 0 replace, 1 add, 2 subtract

    private static let partOrder: [PersonPart] = [.face, .skin, .hair, .eyebrows, .eyes, .lips, .teeth, .clothes]

    private var hasMask: Bool { !(model.edit.layers.first { $0.id == layerID }?.mask?.items.isEmpty ?? true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Select People").font(.title2.bold())
            switch phase {
            case .finding:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Finding people…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
                buttons(canCreate: false)
            case .failed:
                Text("Couldn't read this photo.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
                buttons(canCreate: false)
            case .found(let people) where people.isEmpty:
                VStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.questionmark").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text("No people found in this photo.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
                HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.defaultAction) }
            case .found(let people):
                peoplePicker(people)
                Divider()
                partsPicker
                if hasMask {
                    Picker("Mask", selection: $op) {
                        Text("Replace").tag(0); Text("Add").tag(1); Text("Subtract").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
                buttons(canCreate: (everyone || !chosen.isEmpty) && (entire || !parts.isEmpty))
            }
        }
        .padding(22)
        .frame(width: 460)
        .task { await find() }
    }

    // MARK: Pieces

    private func peoplePicker(_ people: [Found]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("People").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    tile(selected: everyone, label: "All People") {
                        Image(systemName: "person.3.fill").font(.system(size: 26)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
                    } action: {
                        everyone = true; chosen = []
                    }
                    ForEach(people) { f in
                        tile(selected: !everyone && chosen.contains(f.id), label: "Person \(f.id + 1)") {
                            if let t = f.thumb {
                                Image(decorative: t, scale: 1).resizable().aspectRatio(contentMode: .fill)
                            } else {
                                Image(systemName: "person.fill").font(.system(size: 26)).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
                            }
                        } action: {
                            if everyone { everyone = false; chosen = [f.id] }
                            else if chosen.contains(f.id) { chosen.remove(f.id); if chosen.isEmpty { everyone = true } }
                            else { chosen.insert(f.id) }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func tile<C: View>(selected: Bool, label: String, @ViewBuilder content: () -> C, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                content()
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.3), lineWidth: selected ? 3 : 1))
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Color.accentColor).padding(4)
                        }
                    }
                Text(label).font(.caption).foregroundStyle(selected ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
    }

    private var partsPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Parts").font(.headline)
            Toggle(PersonPart.body.label, isOn: $entire)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 6) {
                ForEach(Self.partOrder, id: \.self) { p in
                    Toggle(p.label, isOn: Binding(get: { parts.contains(p) }, set: { if $0 { parts.insert(p) } else { parts.remove(p) } }))
                }
            }
            .disabled(entire)
            .opacity(entire ? 0.5 : 1)
            .padding(.leading, 18)
        }
        .toggleStyle(.checkbox)
    }

    private func buttons(canCreate: Bool) -> some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Create Mask") { create() }
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreate)
        }
    }

    // MARK: Work

    private func create() {
        let sel = PeopleSelection(people: everyone ? nil : chosen.sorted(),
                                  parts: entire ? [.body] : Self.partOrder.filter(parts.contains))
        model.selectPeople(sel, [nil, MaskOp.add, MaskOp.subtract][hasMask ? op : 0], layer: layerID)
        dismiss()
    }

    /// Detects people on a separate copy of the photo, developed like the preview, with the same cache
    /// key the renderer uses: the mask then reuses this detection and its person numbering.
    private func find() async {
        guard let item = model.current else { phase = .failed; return }
        let e = model.edit
        let result: (people: [DetectedPerson], thumbs: [CGImage?])? = await Task.detached(priority: .userInitiated) {
            guard let src = try? SourceImage(url: item.master, isRAW: item.isRAW) else { return nil }
            let base = Pipeline.develop(src, e, maxDimension: LibraryModel.proxyEdge)
            var h = Hasher(); h.combine(src.url); h.combine(e.quarterTurns); h.combine(e.transform)
            let people = AIMasks.detectPeople(in: base, key: "\(h.finalize())")
            let ctx = CIContext(options: [.cacheIntermediates: false])
            let ext = base.extent
            let thumbs: [CGImage?] = people.map { p in
                // a square around the person, leaning to the top (where the face usually is)
                let b = p.bounds
                let side = max(b.width * ext.width, min(b.height * ext.height, b.width * ext.width * 1.4)) * 1.1
                let cx = ext.minX + b.midX * ext.width
                let topY = ext.maxY - b.minY * ext.height                      // CI is y-up
                var r = CGRect(x: cx - side / 2, y: topY - side + side * 0.05, width: side, height: side).intersection(ext)
                if r.isNull || r.isEmpty { r = ext }
                let s = 160 / max(r.width, r.height)
                let img = base.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
                    .transformed(by: CGAffineTransform(scaleX: s, y: s))
                return ctx.createCGImage(img, from: img.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            }
            return (people, thumbs)
        }.value
        guard model.current?.id == item.id else { return }
        guard let result else { phase = .failed; return }
        phase = .found(zip(result.people, result.thumbs).map { Found(person: $0, thumb: $1) })
    }
}
