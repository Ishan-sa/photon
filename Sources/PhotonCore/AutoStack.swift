import Foundation
import ImageIO

/// Photo ▸ Stacking ▸ Auto-Stack by Capture Time…: which photos of a folder make a stack, by the
/// time between them as Lightroom Classic does, or by exposure bracket (`ExposureBrackets`).
public enum AutoStack {
    public enum Method: String, Codable, CaseIterable, Sendable {
        case time, bracket
        public var label: String { self == .time ? "Capture time" : "Exposure brackets" }
    }

    /// Lightroom's slider: 0 seconds to 1 hour, finer at the short end.
    public static let intervals: [Int] = Array(0...60) + stride(from: 70, through: 600, by: 10) + stride(from: 660, through: 3600, by: 60)

    /// "0:01:05".
    public static func text(_ seconds: Int) -> String { String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }

    /// The slider's place for a time (the nearest it has).
    public static func index(of seconds: Int) -> Int { intervals.indices.min { abs(intervals[$0] - seconds) < abs(intervals[$1] - seconds) }! }

    /// A photo as auto-stacking sees it.
    public struct Photo: Sendable {
        public var item: PhotoItem
        public var shot: ExposureBrackets.Shot
        /// A photo Photon made from others here (a merge, Enhance): never part of a bracket itself.
        public var isMade: Bool
        public init(item: PhotoItem, shot: ExposureBrackets.Shot, isMade: Bool = false) { self.item = item; self.shot = shot; self.isMade = isMade }

        public static func read(_ item: PhotoItem) -> Photo {
            let s = CGImageSourceCreateWithURL(item.master as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            let p = s.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
            var shot = ExposureBrackets.Shot(id: item.id, file: item.master, properties: p)
            if shot.time == nil, let c = item.companion { shot.time = PhotoInfo.read(c).captureDate }
            return Photo(item: item, shot: shot, isMade: item.master.pathExtension.lowercased() == "dng" && PhotoStacks.isMade(item.master))
        }
    }

    /// The stacks a folder would get.
    public struct Plan: Sendable, Equatable {
        public struct Stack: Sendable, Equatable { public var ids: [URL]; public var top: URL }
        /// New stacks, in capture order.
        public var stacks: [Stack] = []
        /// Stacks there already that stay as they are, by id.
        public var kept: Set<String> = []
        /// Stacks there already that these take the place of.
        public var replaced: Set<String> = []
        /// Photos in no stack afterwards.
        public var unstacked = 0
        public var stackCount: Int { stacks.count + kept.count }
        /// "12 stacks, 3 unstacked", as Lightroom's dialog counts them.
        public var summary: String { "\(stackCount) stack\(stackCount == 1 ? "" : "s"), \(unstacked) unstacked" }
    }

    /// `photos`: what's open, any order. Stacks never reach across folders. `keepStacks`: every stack
    /// there now stays; otherwise only the ones holding a photo made from the others in it (a merge,
    /// Enhance) do, because which photos those came from is worth keeping.
    /// `sameFraming`: see `ExposureBrackets.groups`.
    public static func plan(_ photos: [Photo], stacks: [URL: PhotoStack], method: Method, seconds: Int = 60, keepStacks: Bool = false,
                            sameFraming: (Photo, Photo) -> Bool? = { _, _ in nil }) -> Plan {
        var plan = Plan()
        var members: [String: [Photo]] = [:]
        for p in photos { if let s = stacks[p.item.id] { members[s.id, default: []].append(p) } }
        for (id, m) in members where m.count > 1 {
            if keepStacks || m.contains(where: \.isMade) { plan.kept.insert(id) } else { plan.replaced.insert(id) }
        }
        let free = photos.filter { p in stacks[p.item.id].map { !plan.kept.contains($0.id) } ?? true }
        var stacked = photos.count - free.count
        let folders = Dictionary(grouping: free) { $0.item.master.deletingLastPathComponent() }
        for folder in folders.keys.sorted(by: { $0.path < $1.path }) {
            let list = folders[folder]!
            for s in method == .time ? byTime(list, seconds: seconds) : byBracket(list, sameFraming) { plan.stacks.append(s); stacked += s.ids.count }
        }
        plan.unstacked = photos.count - stacked
        return plan
    }

    /// Adobe: contiguous photos with capture times less than the time apart are one stack; a new one
    /// starts when the next is that time or more after the last. At 0, photos of the same second.
    static func byTime(_ photos: [Photo], seconds: Int) -> [Plan.Stack] {
        let order = ExposureBrackets.order(photos.map(\.shot)).map { photos[$0] }.filter { $0.shot.time != nil }
        var out: [[Photo]] = []
        for p in order {
            if let last = out.last?.last?.shot.time, let t = p.shot.time,
               seconds == 0 ? t.timeIntervalSince1970.rounded(.down) == last.timeIntervalSince1970.rounded(.down) : t.timeIntervalSince(last) < Double(seconds) {
                out[out.count - 1].append(p)
            } else { out.append([p]) }
        }
        return out.filter { $0.count > 1 }.map { g in Plan.Stack(ids: g.map(\.item.id), top: (g.first(where: \.isMade) ?? g[0]).item.id) }
    }

    /// Brackets, the middle exposure on top; virtual copies and a merge made earlier go with their photos.
    static func byBracket(_ photos: [Photo], _ sameFraming: (Photo, Photo) -> Bool?) -> [Plan.Stack] {
        let real = photos.filter { !$0.isMade && !$0.item.isVirtualCopy }
        var out: [Plan.Stack] = []
        for g in ExposureBrackets.groups(real.map(\.shot), sameFraming: { sameFraming(real[$0], real[$1]) }) where g.count > 1 {
            let frames = g.map { real[$0] }, masters = Set(frames.map(\.item.master)), stems = Set(frames.map(\.item.displayName))
            let byLight = frames.sorted { $0.shot.exposureEV! < $1.shot.exposureEV! }
            let made = photos.filter { p in p.isMade && !p.item.isVirtualCopy && (PhotoStacks.sourceStem(p.item.displayName).map(stems.contains) ?? false) }
            let copies = photos.filter { $0.item.isVirtualCopy && masters.contains($0.item.master) }
            out.append(Plan.Stack(ids: (made + frames + copies).map(\.item.id), top: (made.first ?? byLight[byLight.count / 2]).item.id))
        }
        return out
    }

    /// Each photo whose stack changes, with its new one (nil: none), collapsed as ⌘G makes them.
    public static func changes(_ plan: Plan, photos: [PhotoItem], stacks: [URL: PhotoStack]) -> [(PhotoItem, PhotoStack?)] {
        var new: [URL: PhotoStack] = [:]
        for s in plan.stacks {
            let id = UUID().uuidString
            for (n, u) in ([s.top] + s.ids.filter { $0 != s.top }).enumerated() { new[u] = PhotoStack(id: id, top: n == 0, collapsed: true, place: n) }
        }
        return photos.compactMap { p in
            if let s = new[p.id] { return (p, s) }
            if let old = stacks[p.id], !plan.kept.contains(old.id) { return (p, nil) }
            return nil
        }
    }

    /// Small pictures for the framing check, each made once.
    public final class Framing: @unchecked Sendable {
        private let lock = NSLock()
        private var pictures: [URL: FramingCheck.Picture?] = [:]
        private var answers: [Set<URL>: Bool?] = [:]
        public init() {}

        private func picture(_ u: URL) -> FramingCheck.Picture? {
            if let p = lock.withLock({ pictures[u] }) { return p }
            let p = autoreleasepool { FramingCheck.Picture(u) }
            lock.withLock { pictures[u] = p }
            return p
        }

        public func same(_ a: Photo, _ b: Photo) -> Bool? {
            let key: Set<URL> = [a.item.master, b.item.master]
            if let v = lock.withLock({ answers[key] }) { return v }
            let v: Bool? = if let p = picture(a.item.master), let q = picture(b.item.master) { FramingCheck.same(p, q) } else { nil }
            lock.withLock { answers[key] = v }
            return v
        }
    }
}

/// What the photos of a stack are to each other.
public enum PhotoStacks {
    /// A merge or an Enhance result: made by Photon from photos beside it.
    public static func isMade(_ url: URL) -> Bool { LinearDNG.isMerged(url) || isEnhanced(url) }

    static func isEnhanced(_ url: URL) -> Bool {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] else { return false }
        return EnhanceDNGWriter.note(inDescription: tiff[kCGImagePropertyTIFFImageDescription] as? String) != nil
    }

    /// The name of the photo a made one is called after: "IMG_1-HDR-2" → "IMG_1", "IMG_1-Enhanced-NR" → "IMG_1".
    static func sourceStem(_ name: String) -> String? {
        guard let r = name.range(of: #"-(HDR|Pano|HDR-Pano|Enhanced.*)(-\d+)?$"#, options: .regularExpression) else { return nil }
        return String(name[..<r.lowerBound])
    }
}
