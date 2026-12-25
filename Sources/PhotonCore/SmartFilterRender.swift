import CoreGraphics
import CoreImage
import Foundation

// Smart filters in the compositor. `DocumentRenderPass.output` calls `smartFiltered` on a layer's
// placed content before its masks, Fill and styles, so the filters see the layer's own pixels
// (Photoshop's smart filters on a smart object) and the layer mask, vector mask and styles act
// on the filtered result.
//
// The filtered content is cached per (layer content, filter stack, render scale, canvas): moving
// a slider on another layer, the layer's opacity or blend mode, or painting its filter mask never
// re-runs the filters. The filter mask mixes unfiltered and filtered content afterwards.

extension DocumentRenderPass {
    /// `c` with the layer's smart filters applied, limited by its filter mask.
    func smartFiltered(_ l: DocLayer, _ c: Content, below acc: CIImage) -> Content {
        guard l.hasActiveSmartFilters else { return c }
        let filtered = filteredContent(l, c)
        var out = c
        if let fm = filterMask(l, below: acc, content: c, force: false) {
            out.placed = DocKernels.mix(c.placed, filtered, mask: fm, opacity: 1, extent: canvas)
        } else {
            out.placed = filtered
        }
        return out
    }

    /// The enabled filters run over the placed content, in order (cached).
    func filteredContent(_ l: DocLayer, _ c: Content) -> CIImage {
        var h = Hasher()
        h.combine("smart-filters")
        cache.hashContent(l, into: &h)
        h.combine(l.filters.filter(\.enabled)); h.combine(s); h.combine(doc.canvas.width); h.combine(doc.canvas.height)
        h.combine(doc.canvas.ppi); h.combine(doc.canvas.pixelFormat)
        for f in l.filters where f.enabled && f.kind == .plugIn { h.combine(f.plugInState) }
        let key = "\(h.finalize())" as NSString
        if let hit = cache.drawn.object(forKey: key) { return hit.image }
        var ctx = SmartFilterContext(scale: s, extent: canvas, bounds: filterBounds(l))
        if l.filters.contains(where: { $0.kind == .liquify || $0.kind == .puppetWarp || $0.kind == .perspectiveWarp || $0.kind == .blurGallery || $0.kind == .adaptiveWideAngle || $0.lensProfile != nil || $0.kind.isRandom || $0.kind == .lensFlare || $0.kind == .displace || $0.kind == .plugIn }) { ctx.layerFrame = LiquifyRender.frame(of: l, in: doc, scale: s) }
        ctx.picture = { [r] in r.fileImage(r.package.assetURL($0), raw: true) }
        ctx.lastResult = { [r, doc, s, canvas] in PlugInResults.image($0, l, in: doc, renderer: r, scale: s, canvas: canvas) }
        ctx.neural = { [r, doc, s, canvas] in NeuralFilters.image($0, l, in: doc, renderer: r, scale: s, canvas: canvas) }
        var img = c.placed
        for var f in l.filters where f.enabled {
            let received = img
            if isLab, SmartFilterKind.worksOnTheLook.contains(f.kind) {
                f.foreground = f.foreground.plain; f.background = f.background.plain
                img = encode(DocKernels.decode(SmartFilterEngine.apply(f, to: DocKernels.encode(decodeLab(img)), ctx)))
            } else if isLight, !f.kind.inFloat, f.kind != .liquify, f.kind != .puppetWarp, f.kind != .perspectiveWarp {      // one these documents don't have, put on before
                img = encode(DocKernels.decode(SmartFilterEngine.apply(f, to: DocKernels.encode(decode(img)), ctx)))
            } else {
                if hasOwnNumbers, f.kind.usesColors { f.foreground = numbers(f.foreground); f.background = numbers(f.background) }
                ctx.lab = isLab; ctx.light = isLight
                img = SmartFilterEngine.apply(f, to: img, ctx)
                // grey noise is Lightness's alone
                if isLab, f.kind == .addNoise, f.value("mono") > 0.5 { img = ColorChannels.red.only(img, over: received, lab: true, extent: canvas) }
            }
            if let c = plane?.channels(f.channels) ?? (plane == nil ? f.channels : nil) { img = c.only(img, over: received, lab: isLab, extent: canvas) }
            if f.staysGray { img = GrayProfile.gamma22.neutral(img) }
        }
        // no filter leaves a transparency or a colour past its ends (Reduce Noise rings below 0 at
        // edges); ones that only move pixels leave them exactly as they were
        if l.filters.contains(where: { $0.enabled && ($0.blend != .normal || ($0.kind != .liquify && $0.kind != .puppetWarp && $0.kind != .perspectiveWarp)) }) {
            img = SmartFilterKernels.color("sfClampPremul" + (isLight ? SmartFilterKernels.open : ""), canvas, [img.cropped(to: canvas)]) ?? img
        }
        img = grayed(img)                                            // coloured noise, a Camera Raw tint
        if plane != nil, !isLab { img = InkMixKernels.color("inkClean").apply(extent: canvas, arguments: [img]) ?? img }
        SmartFilterEngine.countRun()
        let (m, cost) = DocumentRenderCache.materialize(img.cropped(to: canvas), context: DocumentRenderer.context)
        guard cost > 0 else { return img.cropped(to: canvas) }       // too big to keep (full-size export): lazy
        cache.drawn.setObject(.init(m), forKey: key, cost: cost)
        return m
    }

    /// The layer's bounds on the canvas at this scale (CI, y up), within the canvas; the whole
    /// canvas for a layer without bounds.
    func filterBounds(_ l: DocLayer) -> CGRect {
        guard let b = DocumentRenderer.bounds(of: l, in: doc) else { return canvas }
        let H = CGFloat(doc.canvas.height)
        let r = CGRect(x: b.minX * s, y: (H - b.maxY) * s, width: b.width * s, height: b.height * s).intersection(canvas)
        return r.isNull || r.width < 1 || r.height < 1 ? canvas : r
    }

    /// The filter mask on the canvas (grey), like a layer mask: linked ones follow the layer.
    func filterMask(_ l: DocLayer, below acc: CIImage, content c: Content?, force: Bool) -> CIImage? {
        guard let fm = l.filterMask else { return nil }
        var t = l
        t.mask = fm
        return layerMask(t, below: acc, content: c, force: force)
    }
}

extension DocumentRenderer {
    /// The layer's filter mask as rendered (grey, canvas extent at `scale`), for its thumbnail and
    /// overlay; shown even while disabled. nil when the layer has none.
    public func filterMaskImage(_ layerID: UUID, in doc: PhotonDocument, scale: CGFloat) -> CIImage? {
        guard let l = doc.layer(layerID), l.filterMask != nil else { return nil }
        let inks = doc.canvas.hasPlanes && plane == nil
        let pass = DocumentRenderPass(inks ? planeRenderer(.cmy) : self, doc, scale: scale, prefixCache: false)
        if inks { pass.share = InkShare() }
        return pass.filterMask(l, below: pass.clear, content: pass.content(l), force: true)
    }

    /// One layer as the filter dialog previews it: its content with `filters` (instead of its own)
    /// and its filter mask, on transparency, at `scale` over `rect` (canvas px, top-left origin).
    /// Decoded (linear), ready for a CGImage.
    public func filterPreview(_ layerID: UUID, in doc: PhotonDocument, filters: [SmartFilter], scale: CGFloat, rect: CGRect) -> CIImage? {
        guard var l = doc.layer(layerID), l.canHaveSmartFilters else { return nil }
        l.filters = filters
        l.visible = true
        var d = doc
        d.update(layerID) { $0 = l }
        if doc.canvas.hasPlanes, plane == nil {
            return inkPlanes(d, scale: scale) { pass in
                pass.content(l).map { pass.smartFiltered(l, $0, below: pass.clear).placed.cropped(to: pass.pixels(rect)) }
            }?.look
        }
        let pass = DocumentRenderPass(self, d, scale: scale, prefixCache: false)
        guard let c = pass.content(l) else { return nil }
        let out = pass.smartFiltered(l, c, below: pass.clear)
        let H = CGFloat(doc.canvas.height)
        let r = CGRect(x: rect.minX * scale, y: (H - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale).integral
        return pass.decode(out.placed.cropped(to: r))
    }
}
