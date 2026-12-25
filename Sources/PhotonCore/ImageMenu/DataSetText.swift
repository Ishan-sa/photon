import Foundation

/// File ▸ Import ▸ Variable Data Sets: a comma- or tab-delimited text file whose first line has the
/// variables' names, and each line after it a data set. Values with a comma, a tab, a return or a quote in
/// them are in double quotes, a quote in one doubled.
public struct DataSetText: Equatable, Sendable {
    public enum Encoding: String, Codable, CaseIterable, Sendable {
        case automatic, utf8, utf16, windows, latin1, macRoman, shiftJIS
        public var label: String {
            switch self {
            case .automatic: "Automatic"
            case .utf8: "Unicode (UTF-8)"
            case .utf16: "Unicode (UTF-16)"
            case .windows: "Western (Windows Latin 1)"
            case .latin1: "Western (ISO Latin 1)"
            case .macRoman: "Western (Mac OS Roman)"
            case .shiftJIS: "Japanese (Shift JIS)"
            }
        }

        func text(_ d: Data) -> String? {
            let s: String?
            switch self {
            case .automatic: return Self.guess(d)
            case .utf8: s = String(data: d, encoding: .utf8)
            case .utf16:
                let marked = d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF])
                s = String(data: d, encoding: marked ? .utf16 : Self.bigEndian(d) ? .utf16BigEndian : .utf16LittleEndian)
            case .windows: s = String(data: d, encoding: .windowsCP1252)
            case .latin1: s = String(data: d, encoding: .isoLatin1)
            case .macRoman: s = String(data: d, encoding: .macOSRoman)
            case .shiftJIS: s = String(data: d, encoding: .shiftJIS)
            }
            return s.map { $0.hasPrefix("\u{FEFF}") ? String($0.dropFirst()) : $0 }
        }

        /// UTF-16 has a zero byte in most Western letters; which half says the order.
        private static func bigEndian(_ d: Data) -> Bool {
            let b = [UInt8](d.prefix(400)), n = b.enumerated().filter { $0.element == 0 }
            return n.filter { $0.offset % 2 == 0 }.count > n.filter { $0.offset % 2 == 1 }.count
        }

        private static func guess(_ d: Data) -> String? {
            if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) || d.prefix(400).contains(0) { return Encoding.utf16.text(d) }
            return Encoding.utf8.text(d) ?? Encoding.windows.text(d) ?? Encoding.latin1.text(d)
        }
    }

    public struct Row: Equatable, Sendable {
        public var line: Int
        public var fields: [String]
    }
    public var names: [String]
    public var rows: [Row]

    /// Like Photoshop's own message, with what's wrong.
    static func refuse(_ why: String) -> DocExporter.Failure { DocExporter.Failure("Could not parse the file contents as a data set. " + why) }

    public init(_ url: URL, encoding: Encoding = .automatic) throws {
        let d: Data
        do { d = try Data(contentsOf: url) } catch { throw DocExporter.Failure("\(url.lastPathComponent) couldn't be read: \(error.localizedDescription)") }
        guard let s = encoding.text(d) else { throw Self.refuse("It isn't in \(encoding.label).") }
        try self.init(s)
    }

    public init(_ s: String) throws {
        var all = try Self.split(s)
        guard !all.isEmpty else { throw Self.refuse("It is empty.") }
        names = all.removeFirst().fields.map { $0.trimmingCharacters(in: .whitespaces) }
        rows = all
    }

    /// The lines' fields; blank lines are left out.
    static func split(_ s: String) throws -> [Row] {
        let u = Array(s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").unicodeScalars)
        // a tab in the first line means tabs
        let tab = u.prefix { $0 != "\n" }.contains("\t")
        let mark: Unicode.Scalar = tab ? "\t" : ","
        var out: [Row] = [], fields: [String] = [], f = String.UnicodeScalarView(), quoted = false, was = false, line = 1, start = 1, i = 0
        func end() {
            fields.append(String(f))
            if fields.count > 1 || was || !fields[0].trimmingCharacters(in: .whitespaces).isEmpty { out.append(Row(line: start, fields: fields)) }
            fields = []; f = .init(); was = false
        }
        while i < u.count {
            let c = u[i]
            if quoted {
                if c == "\"" { if i + 1 < u.count, u[i + 1] == "\"" { f.append(c); i += 1 } else { quoted = false } } else {
                    if c == "\n" { line += 1 }
                    f.append(c)
                }
            } else if c == "\"", f.allSatisfy({ $0 == " " }), !was { f = .init(); quoted = true; was = true } else if c == mark { fields.append(String(f)); f = .init(); was = false } else if c == "\n" { end(); line += 1; start = line } else { f.append(c) }
            i += 1
        }
        if quoted { throw refuse("Line \(start) has a quote that isn't closed.") }
        if !f.isEmpty || !fields.isEmpty || was { end() }
        return out
    }

    /// The lines as data sets for this document's variables. Paths are looked for beside the text file.
    /// `firstColumn`: Use First Column For Data Set Names.
    public func sets(for doc: PhotonDocument, folder: URL, firstColumn: Bool, replacing: Bool) throws -> [DataSet] {
        let vars = doc.variables
        guard !vars.isEmpty else { throw DocExporter.Failure("The document has no variables. Define them first (Image ▸ Variables ▸ Define…).") }
        var kinds: [LayerVariables.Kind?] = []
        for (n, name) in names.enumerated() {
            if names.firstIndex(of: name) != n { throw Self.refuse("“\(name)” is in the first line twice.") }
            let k = vars.first { $0.name == name }?.kind
            // a first column that only names the sets needn't be a variable
            guard k != nil || (n == 0 && firstColumn) else { throw Self.refuse("“\(name)” in the first line isn't one of the document's variables: \(vars.map(\.name).joined(separator: ", ")).") }
            kinds.append(k)
        }
        let missing = vars.map(\.name).filter { !names.contains($0) }
        guard missing.isEmpty else { throw Self.refuse("There were not enough variable names in the first line of the text file: \(missing.joined(separator: ", ")) \(missing.count == 1 ? "is" : "are") missing.") }
        guard !rows.isEmpty else { throw Self.refuse("There are no lines after the variables' names.") }
        var out: [DataSet] = [], lost: [String] = []
        for r in rows {
            guard r.fields.count == names.count else { throw Self.refuse("Line \(r.line) has \(r.fields.count) value\(r.fields.count == 1 ? "" : "s") for \(names.count) variables.") }
            var s = DataSet(name: "")
            for (n, v) in r.fields.enumerated() {
                guard let k = kinds[n] else { continue }
                switch k {
                case .text: s.values[names[n]] = v
                case .visibility:
                    guard let on = DataSet.visible(v) else { throw Self.refuse("Line \(r.line): “\(names[n])” is true or false, not “\(v)”.") }
                    s.values[names[n]] = on ? "true" : "false"
                case .pixels:
                    let p = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    let u = p.isEmpty ? nil : Self.file(p, in: folder)
                    if let u, !FileManager.default.fileExists(atPath: u.path) { lost.append("line \(r.line), \(p)") }
                    s.values[names[n]] = u?.path ?? ""
                }
            }
            let own = firstColumn ? r.fields[0].components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces) : ""
            let there = Set(((replacing ? [] : doc.dataSets) + out).map(\.name))
            if own.isEmpty {
                var n = out.count + (replacing ? 0 : doc.dataSets.count) + 1
                while there.contains("Data Set \(n)") { n += 1 }
                s.name = "Data Set \(n)"
            } else {
                var name = own, n = 2
                while there.contains(name) { name = "\(own) \(n)"; n += 1 }
                s.name = name
            }
            out.append(s)
        }
        guard lost.isEmpty else {
            throw Self.refuse("\(lost.count) picture\(lost.count == 1 ? " isn't" : "s aren't") there: " + lost.prefix(5).joined(separator: "; ") + (lost.count > 5 ? " and \(lost.count - 5) more." : "."))
        }
        return out
    }

    static func file(_ p: String, in folder: URL) -> URL {
        if p.hasPrefix("file://"), let u = URL(string: p) { return u.standardizedFileURL }
        let s = (p as NSString).expandingTildeInPath
        return (s.hasPrefix("/") ? URL(fileURLWithPath: s) : folder.appendingPathComponent(s)).standardizedFileURL
    }
}

extension PhotonDocument {
    /// Import: the file's data sets after the document's, or instead of them. Gives the new ones.
    @discardableResult
    public mutating func importDataSets(_ file: URL, encoding: DataSetText.Encoding = .automatic, firstColumn: Bool, replacing: Bool) throws -> [DataSet] {
        let made = try DataSetText(file, encoding: encoding).sets(for: self, folder: file.deletingLastPathComponent(), firstColumn: firstColumn, replacing: replacing)
        dataSets = (replacing ? [] : dataSets) + made
        return made
    }
}
