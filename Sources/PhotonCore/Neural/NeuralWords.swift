import Foundation

extension NeuralFilter {
    /// key=value settings, by key or by label, as the Smart Filters take them.
    public mutating func apply(_ pairs: [(String, String)]) throws {
        func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        for (k, v) in pairs {
            guard let p = kind.params.first(where: { $0.key == plain(k) || plain($0.label) == plain(k) }) else {
                throw SmartFilterParams.BadValue("\(kind.label) has no “\(k)” (keys: \(kind.params.isEmpty ? "none" : kind.params.map(\.key).joined(separator: ", ")))")
            }
            if p.isToggle { self[p.key] = try SmartFilterParams.bool(v) ? 1 : 0; continue }
            if !p.choices.isEmpty {
                guard let i = Int(v).flatMap({ p.choices.indices.contains($0) ? $0 : nil }) ?? p.choices.firstIndex(where: { plain($0) == plain(v) }) else {
                    throw SmartFilterParams.BadValue("“\(v)”: \(p.label) is one of \(p.choices.joined(separator: ", "))")
                }
                self[p.key] = Double(i)
                continue
            }
            let n = try SmartFilterParams.number(v)
            guard n >= p.min, n <= p.max else { throw SmartFilterParams.BadValue("“\(v)”: \(p.label) goes from \(p.format(p.min)) to \(p.format(p.max))") }
            self[p.key] = n
        }
    }
}
