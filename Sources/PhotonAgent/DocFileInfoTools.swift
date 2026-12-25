import Foundation
import PhotonCore

/// `doc file-info`: File ▸ File Info….
enum DocFileInfoTools {
    private static func prop(_ type: JSON, _ d: String, _ extra: [String: JSON] = [:]) -> JSON { DocColorTools.prop(type, d, extra) }

    static let all: [Tool] = [
        Tool(name: "photon_doc_file_info", command: "doc file-info",
             summary: "File ▸ File Info: what a document says about itself (title, author, copyright, keywords, rating, where it was made, how to reach its creator). Shows it, or changes it with set, keywords, rating and copyright_status. A document made from a photo starts with the photo's. It goes along, as XMP and IPTC, into the files doc export and doc export-psd write.",
             properties: [
                "doc": DocTools.doc,
                "set": prop(["array", "string"], "field=text, one or more; an empty text takes it away. Fields: \(FileInfo.Field.allCases.map(\.rawValue).joined(separator: ", ")).", ["items": ["type": "string"]]),
                "keywords": prop(["array", "string"], "The keywords, in place of the ones there (an empty one: none).", ["items": ["type": "string"]]),
                "rating": prop("integer", "Stars, 0 to 5."),
                "copyright_status": prop("string", "unknown, copyrighted or publicDomain.", ["enum": .array(FileInfo.CopyrightStatus.allCases.map { .string($0.rawValue) })]),
                "clear": prop("boolean", "Takes everything away first."),
             ], required: ["doc"], positionals: ["doc"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a), i = try a.bool("clear") ? FileInfo() : d.doc.fileInfo ?? FileInfo()
        if a.has("set") {
            for s in try a.strings("set") {
                guard let eq = s.firstIndex(of: "=") else { throw AgentError.badArgument("“\(s)” isn't field=text.") }
                let name = s[..<eq].trimmingCharacters(in: .whitespaces)
                guard let f = FileInfo.Field.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame }) else {
                    throw AgentError.badArgument("No field “\(name)”. Use \(FileInfo.Field.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                i[f] = String(s[s.index(after: eq)...])
            }
        }
        if a.has("keywords") { i.keywords = try a.strings("keywords") }
        if let r = try a.optInt("rating") {
            guard (0...5).contains(r) else { throw AgentError.badArgument("rating is 0 to 5.") }
            i.rating = r
        }
        if let s = try a.optString("copyright_status") {
            guard let v = FileInfo.CopyrightStatus.allCases.first(where: { $0.rawValue.lowercased() == s.lowercased() }) else {
                throw AgentError.badArgument("copyright_status is unknown, copyrighted or publicDomain.")
            }
            i.copyrightStatus = v
        }
        let wanted = i.isEmpty ? nil : i, changed = wanted != d.doc.fileInfo
        if changed { d.doc.fileInfo = wanted; try DocOperations.save(d) }
        var o: [String: JSON] = ["doc": .string(d.url.path), "changed": .bool(changed), "rating": .number(Double(i.rating)), "copyrightStatus": .string(i.copyrightStatus.rawValue),
                                 "keywords": .array(i.keywords.map { .string($0) })]
        for f in FileInfo.Field.allCases where !i[f].isEmpty { o[f.rawValue] = .string(i[f]) }
        return ToolOutput(.object(o))
    }
}
