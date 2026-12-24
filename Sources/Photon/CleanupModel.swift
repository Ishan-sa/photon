import AppKit
import PhotonCore
import SwiftUI

/// Remove ▸ Distraction Removal in Develop: what was found on each photo, and what's switched on to go.
@MainActor @Observable
final class CleanupModel {
    /// Where found things sit follows these; when they change, what was found no longer fits.
    struct Place: Equatable {
        var turns: Int, lens: LensParams, transform: TransformParams
        init(_ e: EditSettings) { turns = e.quarterTurns; lens = e.lens; transform = e.transform }
    }
    struct Dust { var spots: [DustSpot]; var off: Set<Int> = []; var place: Place; var on: [DustSpot] { spots.indices.filter { !off.contains($0) }.map { spots[$0] } } }
    struct People { var all: [FoundPerson]; var chosen: Set<Int>; var outlines: [Int: Path]; var place: Place }

    var dust: [URL: Dust] = [:]
    var people: [URL: People] = [:]
    /// Finding or healing: how far, and of how many photos.
    var dustWork: (done: Int, of: Int, word: String)?
    var peopleWork: String?
    var reflectionWork = false
    var sensitivity = DustDetector.defaultSensitivity
    /// Visualize Spots (A), and its threshold.
    var visualize = false
    var threshold = VisualizeSpots.defaultThreshold
    /// The engines for Reflections: none unless one is installed, and then the section isn't shown.
    var reflectionEngines = ReflectionEngines.available()

    fileprivate final class Stop: @unchecked Sendable {
        private let lock = NSLock(); private var on = false
        var isOn: Bool { lock.lock(); defer { lock.unlock() }; return on }
        func set() { lock.lock(); on = true; lock.unlock() }
    }
    @ObservationIgnored fileprivate var stop: Stop?
    @ObservationIgnored fileprivate var again: DispatchWorkItem?

    func cancel() { stop?.set() }
}

extension LibraryModel {
    /// The photos Dust works on: the selected ones when the current photo is one of several, else the current one.
    var dustTargets: [PhotoItem] {
        guard let current else { return [] }
        return selection.count > 1 && selection.contains(current.id) ? items.filter { selection.contains($0.id) && !$0.isVideo } : current.isVideo ? [] : [current]
    }
    /// What was found on the current photo, if it still sits where it was found.
    var foundDust: CleanupModel.Dust? { currentID.flatMap { cleanup.dust[$0] }.flatMap { $0.place == .init(edit) ? $0 : nil } }
    var foundPeople: CleanupModel.People? { currentID.flatMap { cleanup.people[$0] }.flatMap { $0.place == .init(edit) ? $0 : nil } }

    // MARK: Dust

    func findDust() {
        let targets = dustTargets, c = cleanup
        guard c.dustWork == nil, !targets.isEmpty else { return }
        if isChanging { endChange() }
        c.again?.cancel()
        for t in targets { c.dust[t.id] = nil }
        let stop = CleanupModel.Stop(), sensitivity = c.sensitivity, jobs = targets.map { ($0, settings(for: $0.id)) }
        c.stop = stop
        c.dustWork = (0, jobs.count, "Finding dust")
        Task.detached(priority: .userInitiated) {
            var frames: [DustDetector.Frame] = [], unread: [String] = []
            for (n, (item, e)) in jobs.enumerated() where !stop.isOn {
                autoreleasepool {
                    if let src = try? SourceImage(url: item.master, isRAW: item.isRAW) { frames.append(.init(id: item.id, src, e, sensitivity: sensitivity)) } else { unread.append(item.id.lastPathComponent) }
                }
                await MainActor.run { c.dustWork?.done = n + 1 }
            }
            let spots = stop.isOn ? [] : DustDetector.confirm(frames)
            let found = zip(frames.map(\.id), spots).map { ($0, $1) }, bad = unread
            await MainActor.run {
                c.dustWork = nil
                guard !stop.isOn else { return }
                let place = Dictionary(jobs.map { ($0.0.id, CleanupModel.Place($0.1)) }, uniquingKeysWith: { a, _ in a })
                for (id, s) in found { c.dust[id] = .init(spots: s, place: place[id]!) }
                if !bad.isEmpty { self.alert = "Can't read \(bad.joined(separator: ", "))." }
                if c.sensitivity != sensitivity { self.findDust() }          // moved meanwhile
            }
        }
    }

    /// The Sensitivity slider: looks again once it rests, if anything had been looked for.
    func dustSensitivityChanged() {
        let c = cleanup
        guard c.dustWork == nil, currentID.map({ c.dust[$0] != nil }) == true else { return }
        c.again?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.findDust() } }
        c.again = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    /// Heals the spots that are on, on every photo they were found on: one step in History, Remove spots on a Dust layer.
    func removeDust() {
        let c = cleanup
        guard c.dustWork == nil else { return }
        if isChanging { endChange() }
        let jobs = dustTargets.compactMap { item -> (PhotoItem, EditSettings, [DustSpot])? in
            let e = settings(for: item.id)
            guard let d = c.dust[item.id], d.place == .init(e), !d.on.isEmpty else { return nil }
            return (item, e, d.on)
        }
        guard !jobs.isEmpty else { return }
        let stop = CleanupModel.Stop()
        c.stop = stop
        c.dustWork = (0, jobs.count, "Removing dust")
        Task.detached(priority: .userInitiated) {
            var made: [URL: [RetouchStroke]] = [:]
            for (n, (item, e, spots)) in jobs.enumerated() where !stop.isOn {
                autoreleasepool {
                    guard let src = try? SourceImage(url: item.master, isRAW: item.isRAW) else { return }
                    made[item.id] = DustDetector.strokes(for: spots, on: src, e)
                }
                await MainActor.run { c.dustWork?.done = n + 1 }
            }
            let strokes = made
            await MainActor.run {
                c.dustWork = nil
                guard !stop.isOn, !strokes.isEmpty else { return }
                let apply = {
                    self.changeEach(Set(strokes.keys), label: "Remove Dust") { id, e in DustDetector.healing(strokes[id] ?? [], e) }
                    for id in strokes.keys { c.dust[id] = nil }
                    let n = strokes.values.reduce(0) { $0 + $1.count }
                    self.catalog.showToast("\(n) dust spot\(n == 1 ? "" : "s") removed" + (strokes.count > 1 ? " on \(strokes.count) photos" : ""), seconds: 2.5)
                }
                if self.isChanging { self.afterGesture.append(apply) } else { apply() }
            }
        }
    }

    // MARK: People

    func findPeople() {
        guard let item = current, cleanup.peopleWork == nil else { return }
        let e = edit, c = cleanup, id = item.id
        c.peopleWork = "Finding people…"
        Task.detached(priority: .userInitiated) {
            let all = (try? SourceImage(url: item.master, isRAW: item.isRAW)).map { PeopleCleanup.find($0, e) }
            let outlines = Dictionary((all ?? []).map { ($0.id, Path($0.outline())) }, uniquingKeysWith: { a, _ in a })
            await MainActor.run {
                c.peopleWork = nil
                guard let all else { self.alert = "Can't read \(id.lastPathComponent)."; return }
                c.people[id] = .init(all: all, chosen: Set(all.filter { !$0.isSubject }.map(\.id)), outlines: outlines, place: .init(e))
            }
        }
    }

    /// Fills where the chosen people are, on a People layer: one step in History.
    func removePeople() {
        let c = cleanup
        guard let item = current, let found = foundPeople, !found.chosen.isEmpty, c.peopleWork == nil, !removing, let engine = currentEngine else { return }
        if isChanging { endChange() }
        let e = edit, id = item.id, gone = found.all.filter { found.chosen.contains($0.id) }
        c.peopleWork = "Removing \(gone.count == 1 ? "1 person" : "\(gone.count) people")…"
        removing = true
        Task.detached(priority: .userInitiated) {
            let result: Result<EditSettings, Error>
            do {
                let src = try SourceImage(url: item.master, isRAW: item.isRAW)
                result = .success(try await PeopleCleanup.remove(gone, of: found.all, from: src, e, photo: item.master, engine: engine))
            } catch { result = .failure(error) }
            await MainActor.run {
                self.removing = false
                c.peopleWork = nil
                switch result {
                case .failure(let error): self.alert = error.localizedDescription
                case .success(let after):
                    let apply = {
                        self.changeEach([id], label: "Remove People") { _, now in PeopleCleanup.adding(after, to: now) }
                        c.people[id] = nil
                    }
                    if self.isChanging { self.afterGesture.append(apply) } else { apply() }
                }
            }
        }
    }

    // MARK: Reflections (when an engine is there)

    func removeReflections() {
        let c = cleanup
        guard let item = current, let engine = c.reflectionEngines.first, !c.reflectionWork else { return }
        let e = edit, id = item.id
        c.reflectionWork = true
        Task.detached(priority: .userInitiated) {
            let result: Result<EditSettings, Error>
            do { result = .success(try await ReflectionCleanup.remove(from: SourceImage(url: item.master, isRAW: item.isRAW), e, photo: item.master, engine: engine)) } catch { result = .failure(error) }
            await MainActor.run {
                c.reflectionWork = false
                switch result {
                case .failure(let error): self.alert = error.localizedDescription
                case .success(let after): self.changeEach([id], label: "Remove Reflections") { _, now in ReflectionCleanup.adding(after, to: now) }
                }
            }
        }
    }

    // MARK: On the photo

    /// What was found under a place on the photo (normalised, uncropped): a dust spot, then a person.
    enum CleanupHit { case dust(Int), person(Int) }
    func cleanupHit(_ p: CGPoint, slack: Double) -> CleanupHit? {
        guard showPins, let src = source else { return nil }
        let z = edit.workingSize(src.size), aspect = Double(z.height / max(z.width, 1))
        if let d = foundDust, let i = d.spots.indices.min(by: { a, b in distance(d.spots[a], p, aspect) < distance(d.spots[b], p, aspect) }),
           distance(d.spots[i], p, aspect) <= max(d.spots[i].radius * 1.35, slack) { return .dust(i) }
        if let f = foundPeople, let i = f.all.filter({ $0.contains(p) }).min(by: { $0.area < $1.area })?.id { return .person(i) }
        return nil
    }
    private func distance(_ s: DustSpot, _ p: CGPoint, _ aspect: Double) -> Double { hypot(s.x - p.x, (s.y - p.y) * aspect) }

    func toggle(_ h: CleanupHit) {
        guard let id = currentID else { return }
        switch h {
        case .dust(let i): cleanup.dust[id]?.off.formSymmetricDifference([i])
        case .person(let i): cleanup.people[id]?.chosen.formSymmetricDifference([i])
        }
    }

    func toggleVisualizeSpots() {
        if tool != .remove { toggleTool(.remove); cleanup.visualize = true } else { cleanup.visualize.toggle() }
    }
}

/// Distraction Removal, under the tools while Remove is the tool.
struct DistractionRemovalView: View {
    @Bindable var model: LibraryModel
    @AppStorage("cleanup.open") private var open = "dust people reflections"

    private var cleanup: CleanupModel { model.cleanup }

    private func section<C: View>(_ key: String, _ title: String, _ symbol: String, @ViewBuilder content: () -> C) -> some View {
        let isOpen = open.contains(key)
        return VStack(alignment: .leading, spacing: 6) {
            Button { open = isOpen ? open.replacingOccurrences(of: key, with: "") : open + " " + key } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold)).frame(width: 10)
                    Image(systemName: symbol).frame(width: 16)
                    Text(title)
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(title)
            if isOpen { content().padding(.leading, 16) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Distraction Removal").font(.callout.weight(.medium))
            if !cleanup.reflectionEngines.isEmpty {
                section("reflections", "Reflections", "square.on.square.dashed") {
                    HStack(spacing: 6) {
                        Button("Remove") { model.removeReflections() }.controlSize(.small).disabled(cleanup.reflectionWork)
                        if cleanup.reflectionWork { ProgressView().controlSize(.mini) }
                    }
                }
            }
            section("people", "People", "person.2") { people }
            section("dust", "Dust", "circle.dotted") { dust }
        }
        .font(.callout)
        .disabled(!model.hasCurrent)
    }

    @ViewBuilder private var people: some View {
        if let work = cleanup.peopleWork {
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text(work).foregroundStyle(.secondary) }
        } else if let f = model.foundPeople {
            if f.all.isEmpty { Text("Nobody found.").foregroundStyle(.secondary) } else {
                ForEach(f.all) { p in
                    Toggle(isOn: Binding(get: { f.chosen.contains(p.id) }, set: { _ in model.toggle(.person(p.id)) })) {
                        Text("Person \(p.id + 1)" + (p.isSubject ? " (main subject)" : ""))
                    }.toggleStyle(.checkbox).controlSize(.small)
                }
            }
            HStack {
                Button("Remove") { model.removePeople() }.disabled(f.chosen.isEmpty || model.removing)
                Button("Find Again") { model.findPeople() }
            }.controlSize(.small)
        } else {
            Button("Find People") { model.findPeople() }.controlSize(.small)
                .help("Finds people in the background. Whoever the photo is of is left out.")
        }
    }

    @ViewBuilder private var dust: some View {
        @Bindable var cleanup = cleanup
        let several = model.dustTargets.count
        if let w = cleanup.dustWork {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(w.done), total: Double(max(w.of, 1))).controlSize(.small)
                HStack { Text(w.of > 1 ? "\(w.word): \(min(w.done + 1, w.of)) of \(w.of)" : "\(w.word)…").foregroundStyle(.secondary); Spacer(); Button("Cancel") { cleanup.cancel() }.controlSize(.small) }
            }
        } else {
            HStack(spacing: 6) {
                Text("Sensitivity")
                Slider(value: $cleanup.sensitivity, in: 0...100) { on in if !on { model.dustSensitivityChanged() } }.controlSize(.small).accessibilityLabel("Dust sensitivity")
                Text("\(Int(cleanup.sensitivity))").monospacedDigit().foregroundStyle(.secondary).frame(width: 26, alignment: .trailing)
            }
            if let d = model.foundDust {
                let photos = model.dustTargets.compactMap { cleanup.dust[$0.id] }, total = photos.reduce(0) { $0 + $1.on.count }
                Text(d.spots.isEmpty ? (photos.count > 1 ? "No dust on this photo." : "No dust found.") : "\(d.on.count) of \(d.spots.count) spot\(d.spots.count == 1 ? "" : "s") on" + (photos.count > 1 ? " · \(total) on \(photos.count) photos" : ""))
                    .foregroundStyle(.secondary)
                if !d.spots.isEmpty { Text("Click a circle on the photo to leave a spot in or take it out.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Button("Remove") { model.removeDust() }.disabled(total == 0)
                    Button("Find Again") { model.findDust() }
                }.controlSize(.small)
            } else {
                Button(several > 1 ? "Find Dust on \(several) Photos" : "Find Dust") { model.findDust() }.controlSize(.small)
                    .help("Finds sensor dust. With several photos selected they check each other: dust sits at the same place in every frame.")
            }
        }
    }
}
