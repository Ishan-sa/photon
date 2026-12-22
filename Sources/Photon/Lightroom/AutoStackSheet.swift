import AppKit
import PhotonCore
import SwiftUI

/// Photo ▸ Stacking ▸ Auto-Stack by Capture Time… on the photos open: the time between stacks, or
/// the exposure brackets, with the count of what it would make.
@MainActor @Observable final class AutoStackSession: Identifiable {
    let id = UUID()
    let items: [PhotoItem]
    let stacks: [URL: PhotoStack]
    var method: AutoStack.Method { didSet { if method != oldValue { replan() } } }
    var seconds: Int { didSet { if seconds != oldValue { replan() } } }
    var keepStacks: Bool { didSet { if keepStacks != oldValue { replan() } } }
    private(set) var plan: AutoStack.Plan?
    /// Photos read so far (their capture times and exposures).
    private(set) var read = 0
    private(set) var working = true
    @ObservationIgnored private var photos: [AutoStack.Photo]?
    @ObservationIgnored private let framing = AutoStack.Framing()
    @ObservationIgnored private let generation = Generation()

    struct Memory: Codable { var method = AutoStack.Method.time; var seconds = 60; var keepStacks = false }
    private static let key = "lr.autoStack"

    init(_ model: LibraryModel) {
        items = model.items
        stacks = Dictionary(model.items.compactMap { i in model.metadata(i.id).stack.map { (i.id, $0) } }, uniquingKeysWith: { a, _ in a })
        let m = LRSystem.harness ? Memory() : UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Memory.self, from: $0) } ?? Memory()
        method = m.method; seconds = m.seconds; keepStacks = m.keepStacks
        load()
    }

    private func load() {
        let items = items, generation = generation, token = generation.next()
        Task.detached(priority: .userInitiated) {
            final class Box: @unchecked Sendable { var list: [URL: AutoStack.Photo] = [:] }
            let box = Box()
            await BackgroundBatch.run(items, cancelled: { generation.current < token }, work: { AutoStack.Photo.read($0) }, deliver: { batch in
                for p in batch { box.list[p.item.id] = p }
                let n = box.list.count
                await MainActor.run { self.read = n }
            })
            let all = items.compactMap { box.list[$0.id] }
            await MainActor.run { self.photos = all; self.replan() }
        }
    }

    private func replan() {
        guard let photos else { return }
        let token = generation.next(), generation = generation, stacks = stacks, method = method, seconds = seconds, keep = keepStacks, framing = framing
        working = true
        Task.detached(priority: .userInitiated) {
            let p = AutoStack.plan(photos, stacks: stacks, method: method, seconds: seconds, keepStacks: keep) { a, b in
                generation.current == token ? framing.same(a, b) : nil          // a newer one is wanted: don't look at more pictures
            }
            await MainActor.run {
                guard generation.current == token else { return }
                self.plan = p
                self.working = false
            }
        }
    }

    func close() { generation.next() }

    func apply(to model: LibraryModel) {
        guard let plan else { return }
        if !LRSystem.harness, let d = try? JSONEncoder().encode(Memory(method: method, seconds: seconds, keepStacks: keepStacks)) { UserDefaults.standard.set(d, forKey: Self.key) }
        let open = Set(model.items.map(\.id))
        let list = AutoStack.changes(plan, photos: items, stacks: stacks).filter { open.contains($0.0.id) }.map { item, s -> (PhotoItem, LibraryMetadata) in
            var m = model.metadata(item.id)
            m.stack = s
            return (item, m)
        }
        let order = model.visibleItems.map(\.id)
        if let f = model.changeMarks(list, name: "Auto-Stack") { model.alert = f }
        model.keepCurrentVisible(order: order)
        model.catalog.showToast(plan.summary, seconds: 2.5)
        if LRSystem.harness { print("auto-stack:", plan.summary) }
    }
}

struct AutoStackSheet: View {
    let model: LibraryModel
    @Bindable var session: AutoStackSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Auto-Stack by Capture Time").font(.headline)
            Picker("Stack by", selection: $session.method) {
                ForEach(AutoStack.Method.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.radioGroup).horizontalRadioGroupLayout()
            Group {
                if session.method == .time {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Time Between Stacks:")
                            Spacer()
                            Text(AutoStack.text(session.seconds)).monospacedDigit()
                        }
                        Slider(value: Binding(get: { Double(AutoStack.index(of: session.seconds)) }, set: { session.seconds = AutoStack.intervals[Int($0.rounded())] }),
                               in: 0...Double(AutoStack.intervals.count - 1)) { Text("Time Between Stacks") } minimumValueLabel: {
                            Text("More Stacks").font(.caption).foregroundStyle(.secondary)
                        } maximumValueLabel: {
                            Text("Fewer Stacks").font(.caption).foregroundStyle(.secondary)
                        }
                        .labelsHidden()
                    }
                } else {
                    Text("Each stack is one bracket: photos of the same view at different exposures, one after another. Flash frames and test shots stay out. The middle exposure goes on top.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(height: 50, alignment: .topLeading)
            Toggle("Keep the stacks there now", isOn: $session.keepStacks).toggleStyle(.checkbox)
            HStack(spacing: 8) {
                if let p = session.plan {
                    Text(p.summary).font(.title3).monospacedDigit().opacity(session.working ? 0.5 : 1)
                } else {
                    Text("Reading \(session.read) of \(session.items.count) photos…").foregroundStyle(.secondary).monospacedDigit()
                }
                if session.working { ProgressView().controlSize(.small) }
            }
            .frame(height: 24)
            Text(note).font(.caption).foregroundStyle(.secondary).frame(height: 28, alignment: .topLeading).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { model.autoStack = nil }.keyboardShortcut(.cancelAction)
                Button("Stack") { session.apply(to: model); model.autoStack = nil }.keyboardShortcut(.defaultAction)
                    .disabled(session.plan == nil || session.working)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .onDisappear { session.close() }
    }

    private var note: String {
        guard let p = session.plan else { return "" }
        var s: [String] = []
        if !p.replaced.isEmpty { s.append("Takes the place of the \(p.replaced.count == 1 ? "stack" : "\(p.replaced.count) stacks") there now.") }
        if !session.keepStacks, !p.kept.isEmpty { s.append("\(p.kept.count) with a merged or enhanced photo on \(p.kept.count == 1 ? "it stays as it is" : "them stay as they are").") }
        return s.joined(separator: " ")
    }
}

extension LibraryModel {
    func openAutoStack() {
        guard isolatedPhoto == nil, items.count > 1 else { NSSound.beep(); return }
        autoStack = AutoStackSession(self)
    }

    /// Photo ▸ Stacking ▸ Collapse All Stacks / Expand All Stacks.
    func foldAllStacks(_ fold: Bool) {
        let list = items.compactMap { i -> (PhotoItem, LibraryMetadata)? in
            var m = metadata(i.id)
            guard let s = m.stack, s.collapsed != fold else { return nil }
            m.stack?.collapsed = fold
            return (i, m)
        }
        let order = visibleItems.map(\.id)
        if let f = catalog.set(list) { alert = f }
        keepCurrentVisible(order: order)
    }
}
