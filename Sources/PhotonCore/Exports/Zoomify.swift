import CoreGraphics
import CoreImage
import Foundation

/// File ▸ Export ▸ Zoomify…: a big picture as a pyramid of small JPEGs that a web page loads as you
/// zoom, in the layout every Zoomify reader knows:
///
///     name.html                     a page that shows it (Photon's own viewer: no other files, no network)
///     name_img/ImageProperties.xml  its size, tile size and number of tiles
///     name_img/TileGroup0/0-0-0.jpg <level>-<column>-<row>.jpg, 256 tiles to a group; level 0 is one tile
public struct ZoomifyExport: Codable, Equatable, Sendable {
    public enum Background: String, Codable, CaseIterable, Sendable {
        case black, white, gray
        public var label: String { rawValue.capitalized }
        var css: String { self == .black ? "#000" : self == .white ? "#fff" : "#808080" }
    }

    /// Image Tile Options: 0–12.
    public var quality = 8
    /// Browser Options: the viewer on the page, in px.
    public var width = 800
    public var height = 600
    public var background = Background.black
    /// The small picture of the whole in a corner.
    public var navigator = true
    public init() {}

    static let tile = 256

    public struct Made: Sendable {
        public var page: URL
        public var folder: URL
        public var tiles: Int
        /// Smallest first.
        public var levels: [CGSize]
    }

    /// Each level half the one above it, rounded up, down to one that fits a tile; smallest first.
    static func levels(_ w: Int, _ h: Int) -> [(w: Int, h: Int)] {
        var out = [(w: w, h: h)]
        while let l = out.last, l.w > tile || l.h > tile { out.append((w: (l.w + 1) / 2, h: (l.h + 1) / 2)) }
        return out.reversed()
    }
    static func across(_ l: (w: Int, h: Int)) -> (Int, Int) { ((l.w + tile - 1) / tile, (l.h + tile - 1) / tile) }

    /// How many tiles a document makes.
    public static func count(_ c: DocCanvas) -> Int { levels(c.width, c.height).map(across).reduce(0) { $0 + $1.0 * $1.1 } }

    public func problem() -> String? {
        if !(0...12).contains(quality) { return "The quality is 0 to 12." }
        if !(100...10_000).contains(width) || !(100...10_000).contains(height) { return "The viewer is 100 to 10000 px each way." }
        return nil
    }

    /// Writes the page and the folder of tiles into `folder`. An earlier export of the same name is replaced once
    /// the new one is complete. `progress` counts tiles.
    public func run(_ doc: PhotonDocument, renderer: DocumentRenderer, to folder: URL, name: String, progress: (_ done: Int, _ total: Int) -> Bool = { _, _ in true }) throws -> Made {
        if let p = problem() { throw DocExporter.Failure(p) }
        let fm = FileManager.default, base = ArtboardOps.fileName(name)
        let page = folder.appendingPathComponent(base + ".html"), images = folder.appendingPathComponent(base + "_img")
        try SafeFiles.checkOutput(page, madeFrom: doc.sourceFiles)
        if fm.fileExists(atPath: images.path), !fm.fileExists(atPath: images.appendingPathComponent("ImageProperties.xml").path) {
            throw DocExporter.Failure("There is a “\(images.lastPathComponent)” here that isn't a Zoomify folder. Choose another name.")
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let W = doc.canvas.width, H = doc.canvas.height, levels = Self.levels(W, H)
        let counts = levels.map { let a = Self.across($0); return a.0 * a.1 }, total = counts.reduce(0, +)
        var img = renderer.picture(doc, scale: 1)
        if doc.canvas.isFloat { img = (doc.canvas.floatPreview ?? FloatPreview()).shown(img) }
        img = img.composited(over: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: W, height: H)))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var done = 0

        try SafeFiles.replacing(images) { dir in
            for g in 0...((total - 1) / 256) { try fm.createDirectory(at: dir.appendingPathComponent("TileGroup\(g)"), withIntermediateDirectories: true) }

            /// The rows of tiles of one level, and its half-size picture for the next one down. `strip` gives a row's pixels.
            func write(level: Int, strip: (_ y: Int, _ h: Int) throws -> [UInt8]) throws -> [UInt8] {
                let (w, h) = levels[level], (cols, rows) = Self.across(levels[level]), before = counts[..<level].reduce(0, +)
                let hw = (w + 1) / 2, hh = (h + 1) / 2
                var half = level > 0 ? [UInt8](repeating: 255, count: hw * hh * 4) : []
                for row in 0..<rows {
                    try autoreleasepool {
                        let y = row * Self.tile, sh = min(Self.tile, h - y)
                        let px = try strip(y, sh)
                        guard let provider = CGDataProvider(data: Data(px) as CFData),
                              let cg = CGImage(width: w, height: sh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw DocExporter.Failure("The tiles couldn't be made.") }
                        for col in 0..<cols {
                            guard progress(done, total) else { throw CancellationError() }
                            let x = col * Self.tile
                            guard let t = cg.cropping(to: CGRect(x: x, y: 0, width: min(Self.tile, w - x), height: sh)) else { throw DocExporter.Failure("The tiles couldn't be made.") }
                            let data = WebEncoders.stripICC(ImageWriter.encode(t, format: .jpeg, quality: ImageProcessor.jpegQuality(quality), metadata: [:]))
                            guard !data.isEmpty else { throw DocExporter.Failure("The tiles couldn't be made.") }
                            let n = before + row * cols + col
                            try data.write(to: dir.appendingPathComponent("TileGroup\(n / 256)/\(level)-\(col)-\(row).jpg"))
                            done += 1
                        }
                        if level > 0 { Self.halve(px, w, sh, into: &half, hw, at: y / 2) }
                    }
                }
                return half
            }

            var below = try write(level: levels.count - 1) { y, h in
                var px = [UInt8](repeating: 255, count: W * h * 4)
                DocumentRenderer.context.render(img, toBitmap: &px, rowBytes: W * 4, bounds: CGRect(x: 0, y: H - y - h, width: W, height: h), format: .RGBA8, colorSpace: space)
                return px
            }
            for l in stride(from: levels.count - 2, through: 0, by: -1) {
                let w = levels[l].w, from = below
                below = try write(level: l) { y, h in Array(from[(y * w * 4)..<((y + h) * w * 4)]) }
            }
            try Data("<IMAGE_PROPERTIES WIDTH=\"\(W)\" HEIGHT=\"\(H)\" NUMTILES=\"\(total)\" NUMIMAGES=\"1\" VERSION=\"1.8\" TILESIZE=\"\(Self.tile)\" />\n".utf8)
                .write(to: dir.appendingPathComponent("ImageProperties.xml"))
        }
        try Data(html(title: name, folder: images.lastPathComponent, W, H).utf8).write(to: page, options: .atomic)
        _ = progress(total, total)
        return Made(page: page, folder: images, tiles: total, levels: levels.map { CGSize(width: $0.w, height: $0.h) })
    }

    /// Every four pixels as one; an odd last row or column counts twice.
    private static func halve(_ px: [UInt8], _ w: Int, _ h: Int, into out: inout [UInt8], _ hw: Int, at top: Int) {
        px.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { o in
                for y in 0..<((h + 1) / 2) {
                    let a = 2 * y * w * 4, b = min(2 * y + 1, h - 1) * w * 4
                    for x in 0..<hw {
                        let l = 2 * x * 4, r = min(2 * x + 1, w - 1) * 4, d = ((top + y) * hw + x) * 4
                        for k in 0..<3 {
                            let above = Int(p[a + l + k]) + Int(p[a + r + k]), under = Int(p[b + l + k]) + Int(p[b + r + k])
                            o[d + k] = UInt8((above + under + 2) / 4)
                        }
                    }
                }
            }
        }
    }

    // MARK: The page

    func html(title: String, folder: String, _ w: Int, _ h: Int) -> String {
        func text(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;") }
        let path = folder.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/'\"<>&"))) ?? folder
        let ink = background == .white ? "#222" : "#fff"
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(text(title))</title>
        <style>
          body { margin: 0; padding: 16px; background: \(background.css); color: \(ink); font: 13px -apple-system, system-ui, sans-serif; }
          #viewer { position: relative; width: \(width)px; max-width: 100%; height: \(height)px; margin: 0 auto; overflow: hidden; border: 1px solid \(ink)4; box-sizing: border-box; touch-action: none; cursor: grab; outline: none; }
          #viewer:focus-visible { border-color: #4a9eff; }
          #viewer.dragging { cursor: grabbing; }
          #viewer > canvas { position: absolute; left: 0; top: 0; width: 100%; height: 100%; }
          #map { position: absolute; left: 8px; top: 8px; border: 1px solid #fff; background: #0006; box-shadow: 0 0 0 1px #0008; cursor: pointer; }
          #buttons { position: absolute; right: 8px; bottom: 8px; display: flex; gap: 4px; }
          #buttons button { min-width: 30px; height: 30px; padding: 0 9px; border: 1px solid #fff6; border-radius: 6px; background: #222c; color: #fff; font: inherit; cursor: pointer; }
          #buttons button:hover { background: #444e; }
        </style>
        </head>
        <body>
        <div id="viewer" tabindex="0" role="img" aria-label="\(text(title))">
          <canvas id="picture"></canvas>
          <canvas id="map"\(navigator ? "" : " hidden")></canvas>
          <div id="buttons"><button id="out" title="Zoom out (−)">−</button><button id="in" title="Zoom in (+)">+</button><button id="fit" title="The whole picture (0)">Fit</button></div>
        </div>
        <script>
        // Zoomify tiles: <folder>/TileGroup<n>/<level>-<column>-<row>.jpg, 256 tiles a group.
        (() => {
          const folder = "\(path)", W = \(w), H = \(h), T = \(Self.tile);
          const levels = [[W, H]];
          while (levels[0][0] > T || levels[0][1] > T) levels.unshift(levels[0].map(v => Math.ceil(v / 2)));
          let tiles = 0;
          const first = levels.map(([w, h]) => { const n = tiles; tiles += Math.ceil(w / T) * Math.ceil(h / T); return n; });
          const $ = id => document.getElementById(id), box = $("viewer"), canvas = $("picture"), map = $("map"), g = canvas.getContext("2d");
          const kept = new Map();                               // the tiles loaded, least recently used first
          let vw = 0, vh = 0, dpr = 1, zoom = 0, cx = W / 2, cy = H / 2, drawing = false;

          const fit = () => Math.min(vw / W, vh / H);
          const least = () => Math.min(fit(), 1), most = () => Math.max(2, fit());

          function tile(l, c, r) {
            const key = l + "-" + c + "-" + r;
            let t = kept.get(key);
            if (t) { kept.delete(key); kept.set(key, t); return t; }
            const n = first[l] + r * Math.ceil(levels[l][0] / T) + c;
            t = new Image(); t.onload = draw; t.src = folder + "/TileGroup" + Math.floor(n / 256) + "/" + key + ".jpg";
            kept.set(key, t);
            if (kept.size > 600) for (const k of kept.keys()) { if (kept.size <= 500) break; if (k !== "0-0-0") kept.delete(k); }
            return t;
          }

          function draw() { if (!drawing) { drawing = true; requestAnimationFrame(paint); } }

          function paint() {
            drawing = false;
            const s = zoom * dpr, X = canvas.width / 2 - cx * s, Y = canvas.height / 2 - cy * s;
            g.setTransform(1, 0, 0, 1, 0, 0);
            g.fillStyle = "\(background.css)"; g.fillRect(0, 0, canvas.width, canvas.height);
            g.imageSmoothingEnabled = s < 3; g.imageSmoothingQuality = "high";
            let best = levels.length - 1;
            while (best > 0 && levels[best - 1][0] / W >= s) best--;
            // smaller levels first: they fill in until the sharp ones have loaded
            for (let l = 0; l <= best; l++) {
              if (l !== best && l !== 0 && l < best - 2) continue;
              const [w, h] = levels[l], kx = W * s / w, ky = H * s / h;
              const c0 = Math.max(0, Math.floor(-X / kx / T)), c1 = Math.min(Math.ceil(w / T) - 1, Math.floor((canvas.width - X) / kx / T));
              const r0 = Math.max(0, Math.floor(-Y / ky / T)), r1 = Math.min(Math.ceil(h / T) - 1, Math.floor((canvas.height - Y) / ky / T));
              for (let r = r0; r <= r1; r++) for (let c = c0; c <= c1; c++) {
                const t = l === best || l === 0 ? tile(l, c, r) : kept.get(l + "-" + c + "-" + r);
                if (!t || !t.complete || !t.naturalWidth) continue;
                const x = Math.round(X + c * T * kx), y = Math.round(Y + r * T * ky);
                g.drawImage(t, x, y, Math.round(X + Math.min((c + 1) * T, w) * kx) - x, Math.round(Y + Math.min((r + 1) * T, h) * ky) - y);
              }
            }
            if (!map.hidden) {
              const m = map.getContext("2d"), t = tile(0, 0, 0), k = map.width / W;
              m.clearRect(0, 0, map.width, map.height);
              if (t.complete && t.naturalWidth) m.drawImage(t, 0, 0, map.width, map.height);
              m.strokeStyle = "#ff3b30"; m.lineWidth = 2 * dpr;
              const x0 = Math.max(0, cx - vw / zoom / 2) * k, y0 = Math.max(0, cy - vh / zoom / 2) * k;
              const x1 = Math.min(W, cx + vw / zoom / 2) * k, y1 = Math.min(H, cy + vh / zoom / 2) * k;
              m.strokeRect(x0 + dpr, y0 + dpr, Math.max(2, x1 - x0 - 2 * dpr), Math.max(2, y1 - y0 - 2 * dpr));
            }
          }

          function settle() {
            zoom = Math.min(Math.max(zoom, least()), most());
            const hold = (v, size, view) => size * zoom <= view ? size / 2 : Math.min(Math.max(v, view / zoom / 2), size - view / zoom / 2);
            cx = hold(cx, W, vw); cy = hold(cy, H, vh);
            draw();
          }

          // zoom by `k` with the point (x, y) of the viewer staying put
          function zoomBy(k, x = vw / 2, y = vh / 2) {
            const px = cx + (x - vw / 2) / zoom, py = cy + (y - vh / 2) / zoom;
            zoom = Math.min(Math.max(zoom * k, least()), most());
            cx = px - (x - vw / 2) / zoom; cy = py - (y - vh / 2) / zoom;
            settle();
          }

          function resize() {
            const whole = !zoom || Math.abs(zoom - least()) < 1e-9;
            dpr = window.devicePixelRatio || 1; vw = box.clientWidth; vh = box.clientHeight;
            canvas.width = Math.round(vw * dpr); canvas.height = Math.round(vh * dpr);
            const k = Math.min(150 / Math.max(W, H), vw / 4 / W);
            map.style.width = W * k + "px"; map.style.height = H * k + "px";
            map.width = Math.max(1, Math.round(W * k * dpr)); map.height = Math.max(1, Math.round(H * k * dpr));
            if (whole) zoom = least();
            settle();
          }

          const at = e => { const r = canvas.getBoundingClientRect(); return [e.clientX - r.left, e.clientY - r.top]; };
          const fingers = new Map();
          canvas.addEventListener("pointerdown", e => { canvas.setPointerCapture(e.pointerId); fingers.set(e.pointerId, at(e)); box.classList.add("dragging"); });
          canvas.addEventListener("pointermove", e => {
            const was = fingers.get(e.pointerId); if (!was) return;
            const now = at(e), other = [...fingers].find(([id]) => id !== e.pointerId);
            if (other) {
              const d = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1]) || 1;
              zoomBy(d(now, other[1]) / d(was, other[1]), (now[0] + other[1][0]) / 2, (now[1] + other[1][1]) / 2);
            } else { cx -= (now[0] - was[0]) / zoom; cy -= (now[1] - was[1]) / zoom; settle(); }
            fingers.set(e.pointerId, now);
          });
          const up = e => { fingers.delete(e.pointerId); if (!fingers.size) box.classList.remove("dragging"); };
          canvas.addEventListener("pointerup", up); canvas.addEventListener("pointercancel", up);
          canvas.addEventListener("dblclick", e => zoomBy(e.altKey ? 0.5 : 2, ...at(e)));
          box.addEventListener("wheel", e => { e.preventDefault(); zoomBy(Math.exp(-e.deltaY * (e.ctrlKey ? 0.01 : 0.002)), ...at(e)); }, { passive: false });
          const jump = e => { const r = map.getBoundingClientRect(); cx = (e.clientX - r.left) / r.width * W; cy = (e.clientY - r.top) / r.height * H; settle(); };
          map.addEventListener("pointerdown", e => { map.setPointerCapture(e.pointerId); jump(e); });
          map.addEventListener("pointermove", e => { if (e.buttons) jump(e); });
          $("in").onclick = () => zoomBy(1.5); $("out").onclick = () => zoomBy(1 / 1.5); $("fit").onclick = () => { zoom = least(); settle(); };
          box.addEventListener("keydown", e => {
            const step = 60 / zoom, go = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step] }[e.key];
            if (go) { cx += go[0]; cy += go[1]; settle(); }
            else if (e.key === "+" || e.key === "=") zoomBy(1.5);
            else if (e.key === "-") zoomBy(1 / 1.5);
            else if (e.key === "0") { zoom = least(); settle(); }
            else return;
            e.preventDefault();
          });
          window.addEventListener("resize", resize);
          resize();
        })();
        </script>
        </body>
        </html>

        """
    }
}
