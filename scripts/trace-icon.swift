// Traces the flat-colour icon artwork into an SVG with potrace, one layer per colour.
//   swift scripts/trace-icon.swift <source.png> <out.svg> [colours]
// Pixels are grouped into a small palette (k-means), every colour is traced as a 1-bit layer
// ("this colour or anything stacked above it", so layers never leave gaps) and the layers are
// stacked back up. The near-white background outside the tile is dropped.
import AppKit
import Foundation

let args = CommandLine.arguments
let srcURL = URL(fileURLWithPath: args[1]), outURL = URL(fileURLWithPath: args[2])
let k = args.count > 3 ? Int(args[3])! : 14
let work = FileManager.default.temporaryDirectory.appendingPathComponent("trace-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: work) }

let cg = NSImage(contentsOf: srcURL)!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
let w = cg.width, h = cg.height
var px = [UInt8](repeating: 0, count: w * h * 4)
let bctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
bctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))   // memory row 0 = top row

typealias V = (Double, Double, Double)
func at(_ i: Int) -> V { (Double(px[i * 4]), Double(px[i * 4 + 1]), Double(px[i * 4 + 2])) }
func d2(_ a: V, _ b: V) -> Double { let x = a.0 - b.0, y = a.1 - b.1, z = a.2 - b.2; return x * x + y * y + z * z }

// k-means++ on a sample of pixels
var sample: [V] = []
for i in stride(from: 0, to: w * h, by: 7) { sample.append(at(i)) }
var centers: [V] = [sample[sample.count / 2]]
struct Seeded: RandomNumberGenerator {          // same palette every run
    var s: UInt64 = 0x9E3779B97F4A7C15
    mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
}
var rng = Seeded()
while centers.count < k {
    let ds = sample.map { s in centers.map { d2(s, $0) }.min()! }
    let total = ds.reduce(0, +)
    var r = Double.random(in: 0..<total, using: &rng)
    var pick = 0
    for (i, d) in ds.enumerated() { r -= d; if r <= 0 { pick = i; break } }
    centers.append(sample[pick])
}
for _ in 0..<25 {
    var sums = [V](repeating: (0, 0, 0), count: k), counts = [Int](repeating: 0, count: k)
    for s in sample {
        let c = (0..<k).min { d2(s, centers[$0]) < d2(s, centers[$1]) }!
        sums[c].0 += s.0; sums[c].1 += s.1; sums[c].2 += s.2; counts[c] += 1
    }
    for c in 0..<k where counts[c] > 0 { centers[c] = (sums[c].0 / Double(counts[c]), sums[c].1 / Double(counts[c]), sums[c].2 / Double(counts[c])) }
}

// label every pixel, then clean single-pixel speckle with a 3×3 majority pass
var label = [Int](repeating: 0, count: w * h)
for i in 0..<(w * h) { let p = at(i); label[i] = (0..<k).min { d2(p, centers[$0]) < d2(p, centers[$1]) }! }
var clean = label
for y in 1..<(h - 1) { for x in 1..<(w - 1) {
    var votes = [Int: Int]()
    for dy in -1...1 { for dx in -1...1 { votes[label[(y + dy) * w + x + dx], default: 0] += 1 } }
    let best = votes.max { $0.value < $1.value }!
    if best.value >= 5 { clean[y * w + x] = best.key }
} }
label = clean

// The background is the corner colour, but only where it's connected to the image edge:
// white inside the tile (gloves, eyes, scissors) is artwork and stays.
let bgColour = label[0]
let transparent = k                     // label for "outside the tile"
var stack = [Int]()
for x in 0..<w { stack.append(x); stack.append((h - 1) * w + x) }
for y in 0..<h { stack.append(y * w); stack.append(y * w + w - 1) }
while let i = stack.popLast() {
    guard label[i] == bgColour else { continue }
    label[i] = transparent
    let x = i % w, y = i / w
    if x > 0 { stack.append(i - 1) }; if x < w - 1 { stack.append(i + 1) }
    if y > 0 { stack.append(i - w) }; if y < h - 1 { stack.append(i + w) }
}
// The white background's soft edge leaves a light rim around the tile: anything within a few
// pixels of the outside that isn't the tile's dark colour goes too.
let tileColour = label[(h / 2) * w + 6]
var frontier = (0..<(w * h)).filter { label[$0] == transparent }
for _ in 0..<5 {
    var next: [Int] = []
    for i in frontier {
        let x = i % w, y = i / w
        for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, y > 0 ? i - w : -1, y < h - 1 ? i + w : -1]
        where j >= 0 && label[j] != transparent && label[j] != tileColour {
            label[j] = transparent; next.append(j)
        }
    }
    frontier = next
}
var area = [Int](repeating: 0, count: k + 1)
for l in label { area[l] += 1 }
// stacking order: biggest areas at the back
let order = (0..<k).filter { area[$0] > 30 }.sorted { area[$0] > area[$1] }

func hexColor(_ c: V) -> String { String(format: "#%02X%02X%02X", Int(c.0.rounded()), Int(c.1.rounded()), Int(c.2.rounded())) }

var layers: [String] = []
for (n, c) in order.enumerated() {
    // this colour plus everything drawn above it
    let above = Set(order[n...])
    var pbm = "P1\n\(w) \(h)\n"
    pbm.reserveCapacity(w * h * 2)
    for y in 0..<h {
        var row = ""
        row.reserveCapacity(w)
        for x in 0..<w { row.append(above.contains(label[y * w + x]) ? "1" : "0") }
        pbm += row + "\n"
    }
    let inFile = work.appendingPathComponent("l\(n).pbm"), svgFile = work.appendingPathComponent("l\(n).svg")
    try pbm.write(to: inFile, atomically: true, encoding: .ascii)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/potrace")
    p.arguments = ["-s", "--turdsize", "6", "--alphamax", "1.0", "--opttolerance", "0.25", "-o", svgFile.path, inFile.path]
    try p.run(); p.waitUntilExit()
    let svg = try String(contentsOf: svgFile, encoding: .utf8)
    // keep potrace's <g transform=...> and its paths, recoloured
    guard let gStart = svg.range(of: "<g transform="), let gEnd = svg.range(of: "</g>", options: .backwards) else { continue }
    var g = String(svg[gStart.lowerBound..<gEnd.upperBound])
    g = g.replacingOccurrences(of: "fill=\"#000000\"", with: "fill=\"\(hexColor(centers[c]))\" data-layer=\"\(n)\"")
    layers.append(g)
    FileHandle.standardError.write("layer \(n + 1)/\(order.count) \(hexColor(centers[c])) area \(area[c])\n".data(using: .utf8)!)
}

// ---- Smooth gradients: the nib's cyan→pink blend comes out as stripes when quantised, so its
// pixels are traced as one shape and filled with a gradient measured from the original pixels.
func isBlendColour(_ c: V) -> Bool { c.2 > 200 && (c.0 > 120 || c.1 > 200) && !(c.0 > 230 && c.1 > 230) }
let blend = Set((0..<k).filter { isBlendColour(centers[$0]) })
// the nib = where the in-between tones (lavender/purple, not pure cyan or pure pink) live
let midTones = blend.filter { let c = centers[$0]; return c.0 > 100 && c.1 > 90 }
var bx0 = w, by0 = h, bx1 = 0, by1 = 0
for i in 0..<(w * h) where midTones.contains(label[i]) {
    let x = i % w, y = i / w
    bx0 = min(bx0, x); bx1 = max(bx1, x); by0 = min(by0, y); by1 = max(by1, y)
}
var defs = ""
if bx1 > bx0 {
    bx0 = max(0, bx0 - 40); by0 = max(0, by0 - 40); bx1 = min(w - 1, bx1 + 40); by1 = min(h - 1, by1 + 40)
    var mask = [Bool](repeating: false, count: w * h)
    var pts: [(Double, Double, Double, V)] = []        // x, y, t, colour
    for y in by0...by1 { for x in bx0...bx1 {
        let i = y * w + x
        guard blend.contains(label[i]) else { continue }
        let c = at(i)
        guard c.2 > 190 else { continue }                // keeps the tongue and outlines out
        mask[i] = true
        pts.append((Double(x), Double(y), (c.0 - c.1 + 255) / 510, c))
    }}
    // keep only the biggest connected piece (the nib), not stray marks or glove edges
    var comp = [Int](repeating: -1, count: w * h)
    var sizes: [Int] = []
    for start in 0..<(w * h) where mask[start] && comp[start] < 0 {
        var st = [start]; comp[start] = sizes.count; var n = 0
        while let i = st.popLast() {
            n += 1
            let x = i % w, y = i / w
            for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, y > 0 ? i - w : -1, y < h - 1 ? i + w : -1] where j >= 0 && mask[j] && comp[j] < 0 {
                comp[j] = sizes.count; st.append(j)
            }
        }
        sizes.append(n)
    }
    let biggest = sizes.indices.max { sizes[$0] < sizes[$1] } ?? 0
    for i in 0..<(w * h) where mask[i] && comp[i] != biggest { mask[i] = false }
    pts = pts.filter { comp[Int($0.1) * w + Int($0.0)] == biggest }
    // least-squares plane t = a·x + b·y + c → gradient direction
    let n = Double(pts.count)
    let mx = pts.map(\.0).reduce(0, +) / n, my = pts.map(\.1).reduce(0, +) / n, mt = pts.map(\.2).reduce(0, +) / n
    var sxx = 0.0, sxy = 0.0, syy = 0.0, sxt = 0.0, syt = 0.0
    for p in pts { let dx = p.0 - mx, dy = p.1 - my, dt = p.2 - mt; sxx += dx * dx; sxy += dx * dy; syy += dy * dy; sxt += dx * dt; syt += dy * dt }
    let det = sxx * syy - sxy * sxy
    let ga = (sxt * syy - syt * sxy) / det, gb = (syt * sxx - sxt * sxy) / det
    let len = (ga * ga + gb * gb).squareRoot()
    let ux = ga / len, uy = gb / len
    let proj = pts.map { ($0.0 - mx) * ux + ($0.1 - my) * uy }
    let sorted = proj.sorted()
    let p0 = sorted[Int(Double(sorted.count) * 0.02)], p1 = sorted[Int(Double(sorted.count) * 0.98)]
    var stops = ""
    for s in [0.0, 0.25, 0.5, 0.75, 1.0] {
        let target = p0 + (p1 - p0) * s, band = (p1 - p0) * 0.06
        let near = pts.indices.filter { abs(proj[$0] - target) < band }
        guard !near.isEmpty else { continue }
        var acc: V = (0, 0, 0)
        for i in near { acc.0 += pts[i].3.0; acc.1 += pts[i].3.1; acc.2 += pts[i].3.2 }
        let m = Double(near.count)
        stops += "<stop offset=\"\(s)\" stop-color=\"\(hexColor((acc.0 / m, acc.1 / m, acc.2 / m)))\"/>"
    }
    // potrace's paths live in a flipped, ×10 space: express the gradient line there too
    func pot(_ x: Double, _ y: Double) -> (Double, Double) { (x * 10, (Double(h) - y) * 10) }
    let a = pot(mx + ux * p0, my + uy * p0), b = pot(mx + ux * p1, my + uy * p1)
    defs = "<defs><linearGradient id=\"blend\" gradientUnits=\"userSpaceOnUse\" x1=\"\(a.0)\" y1=\"\(a.1)\" x2=\"\(b.0)\" y2=\"\(b.1)\">\(stops)</linearGradient></defs>"
    var pbm = "P1\n\(w) \(h)\n"
    for y in 0..<h { var row = ""; for x in 0..<w { row.append(mask[y * w + x] ? "1" : "0") }; pbm += row + "\n" }
    let inFile = work.appendingPathComponent("blend.pbm"), svgFile = work.appendingPathComponent("blend.svg")
    try pbm.write(to: inFile, atomically: true, encoding: .ascii)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/potrace")
    p.arguments = ["-s", "--turdsize", "6", "--alphamax", "1.0", "--opttolerance", "0.25", "-o", svgFile.path, inFile.path]
    try p.run(); p.waitUntilExit()
    let svg = try String(contentsOf: svgFile, encoding: .utf8)
    if let gStart = svg.range(of: "<g transform="), let gEnd = svg.range(of: "</g>", options: .backwards) {
        layers.append(String(svg[gStart.lowerBound..<gEnd.upperBound]).replacingOccurrences(of: "fill=\"#000000\"", with: "fill=\"url(#blend)\" data-layer=\"gradient\""))
    }
    FileHandle.standardError.write("gradient over \(pts.count) px, box \(bx0),\(by0)–\(bx1),\(by1)\n".data(using: .utf8)!)
}

let out = """
<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="\(w)" height="\(h)" viewBox="0 0 \(w) \(h)">
\(defs)
\(layers.joined(separator: "\n"))
</svg>
"""
try out.write(to: outURL, atomically: true, encoding: .utf8)
print("palette:", order.map { hexColor(centers[$0]) }.joined(separator: " "))
print("wrote", outURL.path)
