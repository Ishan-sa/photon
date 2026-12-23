import Foundation
import PhotonCore

/// What `slideshow` and `print` share: templates, settings changed with `set`, and photos by path.
enum ModuleTools {
    static func template<S: ModuleSettings>(_ n: String, _ store: ModuleTemplateStore<S>) throws -> ModuleTemplate<S> {
        guard let t = store.named(n) else {
            throw AgentError.notFound("There's no \(S.what) template “\(n)”. There are: \((S.builtIns + store.list()).map { "“\($0.name)”" }.joined(separator: ", ")).")
        }
        return t
    }

    /// `template` (or `base`) with `set`'s changes.
    static func settings<S: ModuleSettings>(_ a: Arguments, _ store: ModuleTemplateStore<S>, base: String, adjust: (inout S) throws -> Void = { _ in }) throws -> S {
        var s = try template(try a.optString("template") ?? base, store).settings
        try adjust(&s)
        guard var v = a.raw["set"], !v.isNull else { return s }
        if let t = v.string {
            guard let j = try? JSON.parse(t) else { throw AgentError.badArgument("“set” is a JSON object.") }
            v = j
        }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(v.serialized().utf8))) as? [String: Any] else { throw AgentError.badArgument("“set” is a JSON object.") }
        return try wrap { try s.merging(o) }
    }

    /// The photos named and those in the folders named, with their settings, and the folder they are in.
    static func photos(_ paths: [String]) throws -> (photos: [SlidePhoto], folder: URL) {
        var photos: [SlidePhoto] = [], seen = Set<URL>(), beside: URL?
        for p in paths {
            let u = Operations.path(p)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                beside = beside ?? u
                for i in try PhotoScanner.scan(u, virtualCopies: true) where seen.insert(i.id).inserted { photos.append(.init(i, try PhotoRef.resolve(i.id.path).settings())) }
            } else {
                let r = try PhotoRef.resolve(p)
                beside = beside ?? r.item.master.deletingLastPathComponent()
                if seen.insert(r.item.id).inserted { photos.append(.init(r.item, try r.settings())) }
            }
        }
        guard !photos.isEmpty, let beside else { throw AgentError.notFound("No photos found in \(paths.joined(separator: ", ")).") }
        return (photos, beside)
    }

    static func wrap<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as ModuleProblem { throw AgentError.badArgument(e.localizedDescription) }
    }
}
