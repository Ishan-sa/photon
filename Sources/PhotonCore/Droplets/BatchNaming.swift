import Foundation

/// Batch's File Naming: up to six parts, each one of these or any text. The extension follows the format.
public enum BatchNaming {
    public static let parts = ["document name", "Document Name", "DOCUMENT NAME", "1 Digit Serial Number", "2 Digit Serial Number", "3 Digit Serial Number",
                               "4 Digit Serial Number", "Serial Letter (a, b, c…)", "Serial Letter (A, B, C…)", "mmddyy (date)", "mmdd (date)", "yyyymmdd (date)",
                               "yymmdd (date)", "yyddmm (date)", "ddmmyy (date)", "ddmm (date)"]
    public static let standard = ["Document Name"]

    /// A part as it is written in `parts`: "3 digit serial", "a", "yyyymmdd" and "serial letter (a, b, c...)" are short for theirs.
    /// The document's name is told apart by its capitals alone.
    public static func part(_ s: String) -> String {
        if parts.contains(s) { return s }
        let t = s.lowercased().replacingOccurrences(of: "...", with: "…")
        for n in 1...4 where ["\(n) digit serial", "\(n) digit serial number"].contains(t) { return "\(n) Digit Serial Number" }
        if s.replacingOccurrences(of: "...", with: "…").hasSuffix("(a, b, c…)") { return parts[7] }
        if s.replacingOccurrences(of: "...", with: "…").hasSuffix("(A, B, C…)") { return parts[8] }
        return parts.first { $0 == t + " (date)" } ?? s
    }

    /// The name, without an extension, of the file numbered `serial`.
    public static func name(_ naming: [String], document: String, serial: Int, date: Date = Date(), calendar: Calendar = .current) -> String {
        let out = naming.map(part).map { p -> String in
            guard let i = parts.firstIndex(of: p) else { return p }
            switch i {
            case 0: return document.lowercased()
            case 1: return document
            case 2: return document.uppercased()
            case 3...6: return String(format: "%0\(i - 2)d", serial)
            case 7: return letters(serial)
            case 8: return letters(serial).uppercased()
            default:
                let c = calendar.dateComponents([.year, .month, .day], from: date)
                let two = { (n: Int?) in String(format: "%02d", (n ?? 0) % 100) }
                return String(p.prefix { $0 != " " }).replacingOccurrences(of: "yyyy", with: String(format: "%04d", c.year ?? 0))
                    .replacingOccurrences(of: "yy", with: two(c.year)).replacingOccurrences(of: "mm", with: two(c.month)).replacingOccurrences(of: "dd", with: two(c.day))
            }
        }.joined().replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return out.trimmingCharacters(in: .whitespaces).isEmpty ? document : out
    }

    /// 1 is a, 26 z, 27 aa.
    static func letters(_ n: Int) -> String {
        var n = max(1, n), s = ""
        while n > 0 { n -= 1; s = String(UnicodeScalar(UInt8(97 + n % 26))) + s; n /= 26 }
        return s
    }
}
