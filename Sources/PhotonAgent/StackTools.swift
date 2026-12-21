import Foundation
import PhotonCore

/// Auto-stacking and HDR on many stacks, from the command line and MCP: a listing's brackets to
/// merged photos in two commands.
///
///     photon-cli auto-stack ~/shoot --by bracket --dry-run
///     photon-cli auto-stack ~/shoot --by time --seconds 10
///     photon-cli merge-stacks ~/shoot --deghost low
enum StackTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_auto_stack", command: "auto-stack",
             summary: """
             Photo ▸ Stacking ▸ Auto-Stack by Capture Time (Lightroom Classic) on a folder. by time: photos less than `seconds` apart are one stack. \
             by bracket: each exposure bracket is one, told apart by exposure steps, camera, lens, pauses, flash and whether the photos show the same view; the middle exposure goes on top. \
             Takes the place of the stacks there, except ones holding a merged or enhanced photo (keep_stacks keeps all). Returns the stacks and how many photos are in none.
             """,
             properties: [
                "folder": prop("string", "The folder of photos."),
                "by": prop("string", "time (default) or bracket.", ["enum": ["time", "bracket"]]),
                "seconds": prop("integer", "by time: Time Between Stacks, 0–3600 (default 60). 0: photos of the same second."),
                "keep_stacks": prop("boolean", "Leave every stack there now as it is."),
                "ignore_framing": prop("boolean", "by bracket: go by the camera's data alone, without looking at the pictures."),
                "dry_run": prop("boolean", "Only say what it would do."),
             ],
             required: ["folder"], positionals: ["folder"], aliases: [:], run: autoStack),
        Tool(name: "photon_merge_stacks", command: "merge-stacks",
             summary: """
             Photo Merge ▸ HDR on many stacks (Lightroom Classic merges each when several are selected): every stack of a folder, or the stacks of the photos named, becomes "<first>-HDR.dng" on top of its stack. \
             One after another, so memory stays that of one merge. A stack merged already is skipped unless `again`. One that fails is reported and the rest go on.
             """,
             properties: [
                "paths": prop(["array", "string"], "A folder (all its stacks), or photos in the stacks to merge.", ["items": ["type": "string"]]),
                "auto_align": prop("boolean", "Auto Align (default true)."),
                "auto_settings": prop("boolean", "Auto Settings: Auto Tone on the result (default true)."),
                "deghost": prop("string", "Deghost Amount (default none).", ["enum": ["none", "low", "medium", "high"]]),
                "again": prop("boolean", "Also stacks that have a merge already: a second one is made."),
             ],
             required: ["paths"], positionals: ["paths"], aliases: [:], run: mergeStacks),
    ]

    private static func scan(_ folder: URL) throws -> [PhotoItem] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { throw AgentError.notFound("No folder at \(folder.path).") }
        return try PhotoScanner.scan(folder, virtualCopies: true)
    }

    private static func stacks(_ items: [PhotoItem]) -> [URL: PhotoStack] {
        Dictionary(items.compactMap { i in LibraryMetadataXMP.shown(for: i.id).stack.map { (i.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    static func autoStack(_ a: Arguments) async throws -> ToolOutput {
        let folder = Operations.path(try a.string("folder"))
        let items = try scan(folder)
        let by = try a.optString("by")?.lowercased() ?? "time"
        guard let method = AutoStack.Method(rawValue: by) else { throw AgentError.badArgument("“by” is time or bracket, not “\(by)”.") }
        let seconds = method == .time ? try a.optInt("seconds") ?? 60 : 60
        guard (0...3600).contains(seconds) else { throw AgentError.badArgument("“seconds” is 0…3600, got \(seconds).") }
        final class Box: @unchecked Sendable { var list: [URL: AutoStack.Photo] = [:] }
        let box = Box()
        await BackgroundBatch.run(items, work: { AutoStack.Photo.read($0) }, deliver: { for p in $0 { box.list[p.item.id] = p } })
        let look = AutoStack.Framing(), blind = method == .bracket ? try a.bool("ignore_framing") : false
        let had = stacks(items)
        let plan = AutoStack.plan(items.compactMap { box.list[$0.id] }, stacks: had, method: method, seconds: seconds, keepStacks: try a.bool("keep_stacks"),
                                  sameFraming: { blind ? nil : look.same($0, $1) })
        let dry = try a.bool("dry_run")
        if !dry {
            for (item, s) in AutoStack.changes(plan, photos: items, stacks: had) {
                try FileLock.hold(Sidecar.url(for: item.id)) {
                    var m = LibraryMetadataXMP.shown(for: item.id)
                    m.stack = s
                    try Sidecar.saveMetadata(m.isEmpty ? nil : m, for: item.id)
                }
            }
        }
        return ToolOutput(.object([
            "folder": .string(folder.path), "summary": .string(plan.summary), "dryRun": .bool(dry),
            "stackCount": .number(Double(plan.stackCount)), "unstacked": .number(Double(plan.unstacked)),
            "kept": .number(Double(plan.kept.count)), "replaced": .number(Double(plan.replaced.count)),
            "stacks": .array(plan.stacks.map { s in
                .object(["top": .string(s.top.lastPathComponent), "photos": .array(s.ids.map { .string($0.lastPathComponent) })])
            }),
        ]))
    }

    static func mergeStacks(_ a: Arguments) throws -> ToolOutput {
        var selected = Set<URL>(), photos: [StackMerge.Photo] = [], folders = Set<URL>()
        func add(_ folder: URL) throws -> [PhotoItem] {
            let items = try scan(folder)
            guard folders.insert(folder.standardizedFileURL).inserted else { return items }
            let s = stacks(items)
            photos += items.map { StackMerge.Photo(item: $0, stack: s[$0.id]) }
            return items
        }
        for p in try a.strings("paths") {
            let u = Operations.path(p)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue { selected.formUnion(try add(u).map(\.id)) } else {
                let ref = try PhotoRef.resolve(p)
                let items = try add(ref.master.deletingLastPathComponent())
                // the folder's own spelling of the photo
                selected.formUnion(items.filter { $0.id.resolvingSymlinksInPath() == ref.id.resolvingSymlinksInPath() }.map(\.id))
            }
        }
        let jobs = StackMerge.jobs(selected: selected, photos: photos)
        guard !jobs.isEmpty else { throw AgentError.badArgument("None of those photos are in a stack. Make them first: auto-stack <folder> --by bracket, or stack.") }
        var o = HDRMergeOptions()
        o.autoAlign = try PhotoMergeTools.optBool(a, "auto_align", true)
        o.autoSettings = try PhotoMergeTools.optBool(a, "auto_settings", true)
        if let d = try a.optString("deghost") {
            guard let v = HDRMergeOptions.Deghost(rawValue: d.lowercased()) else { throw AgentError.badArgument("deghost is none, low, medium or high.") }
            o.deghost = v
        }
        let start = Date()
        let progress = Operations.exportProgress
        let results = StackMerge.run(jobs, options: o, again: try a.bool("again"), started: { n, _ in progress?(n, jobs.count) })
        progress?(jobs.count, jobs.count)
        return ToolOutput(.object([
            "summary": .string(StackMerge.summary(results, of: jobs.count)),
            "stacks": .number(Double(jobs.count)), "merged": .number(Double(results.filter { $0.output != nil }.count)),
            "failed": .number(Double(results.filter(\.failed).count)), "seconds": .number((Date().timeIntervalSince(start) * 10).rounded() / 10),
            "results": .array(results.map { r in
                var j: [String: JSON] = ["photos": .array(r.job.sources.map { .string($0.lastPathComponent) })]
                switch r.outcome {
                case .merged(let m):
                    j["file"] = .string(m.url.path); j["width"] = .number(Double(m.width)); j["height"] = .number(Double(m.height))
                    j["seconds"] = .number((m.seconds * 100).rounded() / 100)
                case .skipped(let s): j["skipped"] = .string(s)
                case .failed(let s): j["error"] = .string(s)
                }
                return .object(j)
            }),
        ]))
    }
}
