import CoreGraphics
import Foundation

/// File ▸ Export ▸ Data Sets as Files: the document with each data set applied, a PSD for each.
public struct DataSetExport: Codable, Equatable, Sendable {
    /// File Naming: up to six parts one after another. One of `parts` stands for what it says; anything else is itself.
    public var naming = ["Document Name", "_", "Data Set Name"]
    public var startingSerial = 1
    public init(naming: [String]? = nil, startingSerial: Int = 1) { if let naming { self.naming = naming }; self.startingSerial = startingSerial }

    /// The parts Photoshop's pop-ups offer.
    public static let parts = [
        "Document Name", "document name", "DOCUMENT NAME", "Data Set Name", "data set name", "DATA SET NAME", "Data Set Number",
        "1 Digit Serial Number", "2 Digit Serial Number", "3 Digit Serial Number", "4 Digit Serial Number", "Serial Letter (a, b, c…)", "Serial Letter (A, B, C…)",
        "mmddyy (date)", "mmdd (date)", "yyyymmdd (date)", "yymmdd (date)", "yyddmm (date)", "ddmmyy (date)", "ddmm (date)",
    ]

    static func letters(_ n: Int) -> String {
        var n = max(n, 1), s = ""
        while n > 0 { n -= 1; s = String(UnicodeScalar(UInt8(97 + n % 26))) + s; n /= 26 }
        return s
    }

    /// The name, without its extension, for the data set that is number `index` (from 0) of the document's and `turn` of those exported.
    public func name(document: String, set: DataSet, index: Int, turn: Int, date: Date = Date()) -> String {
        let serial = startingSerial + turn
        let s = naming.map { p -> String in
            switch p {
            case "Document Name": return document
            case "document name": return document.lowercased()
            case "DOCUMENT NAME": return document.uppercased()
            case "Data Set Name": return set.name
            case "data set name": return set.name.lowercased()
            case "DATA SET NAME": return set.name.uppercased()
            case "Data Set Number": return String(index + 1)
            case "Serial Letter (a, b, c…)": return Self.letters(serial)
            case "Serial Letter (A, B, C…)": return Self.letters(serial).uppercased()
            case _ where p.hasSuffix(" Digit Serial Number"): return String(format: "%0\(Int(p.prefix(1)) ?? 1)d", serial)
            case _ where p.hasSuffix(" (date)") && Self.parts.contains(p):
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = String(p.dropLast(7)).replacingOccurrences(of: "mm", with: "MM")
                return f.string(from: date)
            default: return p
            }
        }.joined()
        let safe = ArtboardOps.fileName(s.components(separatedBy: .newlines).joined(separator: " "))
        return safe.hasPrefix(".") ? "_" + safe.dropFirst() : String(safe.prefix(200))
    }

    /// What's wrong with the naming, for the dialog.
    public func problem(_ sets: [DataSet]) -> String? {
        if naming.joined().trimmingCharacters(in: .whitespaces).isEmpty { return "The files need a name." }
        if naming.count > 6 { return "A name has up to six parts." }
        if startingSerial < 0 { return "The serial number starts at 0 or more." }
        return nil
    }

    public struct Made: Sendable {
        public var files: [URL] = []
        public var notes: [String] = []
        /// Data sets that couldn't be done, and why.
        public var failed: [(name: String, why: String)] = []
    }

    /// Writes a file for each of `ids` (none: all of them) in `folder`. Every one starts from the document as it is,
    /// which doesn't change. A name that's taken gets a number.
    public func run(_ source: ContactSheet.Source, sets ids: [UUID] = [], to folder: URL, progress: (Int) -> Bool = { _ in true }) throws -> Made {
        let o = try OpenedSource(source)
        let sets = o.doc.dataSets.enumerated().filter { ids.isEmpty || ids.contains($0.element.id) }
        guard !sets.isEmpty else { throw DocExporter.Failure("The document has no data sets.") }
        if let p = problem(sets.map(\.element)) { throw DocExporter.Failure(p) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = PSDExport.needsLarge(o.doc.canvas) ? "psb" : "psd"
        var out = Made()
        for (turn, (index, s)) in sets.enumerated() {
            guard progress(turn) else { throw CancellationError() }
            autoreleasepool {
                do {
                    var d = try s.apply(to: o.doc, package: o.package)
                    d.dropVariables()
                    let url = DocActionPlayer.uniqueURL(folder.appendingPathComponent(name(document: o.stem, set: s, index: index, turn: turn) + "." + ext))
                    try SafeFiles.checkOutput(url, madeFrom: [o.url])
                    out.notes += try PSDExport.write(d, renderer: DocumentRenderer(package: o.package), to: url).notes.map { "\(url.lastPathComponent): \($0)" }
                    out.files.append(url)
                } catch { out.failed.append((s.name, error.localizedDescription)) }
                o.package.collectGarbage(keeping: o.doc)           // the pictures of the one just written
            }
        }
        _ = progress(sets.count)
        return out
    }
}

extension PhotonDocument {
    /// Without its variables and data sets.
    mutating func dropVariables() {
        dataSets = []; appliedDataSet = nil
        for l in allLayers where l.variables != nil { update(l.id) { $0.variables = nil } }
    }
}
