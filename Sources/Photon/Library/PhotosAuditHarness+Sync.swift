import AppKit
import PhotonCore

/// The audit suite's part on Auto Sync, developed thumbnails, Upright, User Order under a filter, and
/// photos moved in the Finder (run by --lr-audit-suite).
extension PhotosAuditSuite {
    func syncThumbnailsAndPlaces() async {
        await autoSync()
        await autoSyncManyPhotos()
        await quickDevelop()
        await developedThumbnails()
        await uprightAndSync()
        await orderUnderAFilter()
        await hdrExposure()
        await missingPhotos()
    }

    private func edit(_ name: String) -> EditSettings { item(name).map { m.settings(for: $0.id) } ?? EditSettings() }
    private func ready() async { await wait("the photo") { self.m.source != nil && !self.m.loadingSource } }

    private func autoSync() async {
        let d = folder("auto", ["a.jpg", "b.jpg", "c.jpg", "d.jpg"])
        m.open(d)
        m.goToDevelop()
        await settle(500)
        pick("b.jpg"); m.change { $0.light.contrast = 40 }
        pick("a.jpg", "b.jpg", "c.jpg")
        await ready()
        m.change { $0.light.exposure = 0.5 }
        check(edit("b.jpg").light.exposure == 0, "without Auto Sync a change stays on its photo")
        m.toggleAutoSync()
        check(m.autoSyncActive && m.autoSyncOthers.count == 2, "Auto Sync goes to the other two selected photos")
        // a drag: one step
        m.beginChange()
        for v in [0.6, 0.8, 1.0] { var e = m.edit; e.light.exposure = v; m.edit = e }
        m.endChange()
        check(["a.jpg", "b.jpg", "c.jpg"].allSatisfy { edit($0).light.exposure == 1 } && edit("d.jpg").light.exposure == 0, "a drag reaches every selected photo, and no other")
        check(edit("b.jpg").light.contrast == 40, "only the slider that moved goes")
        m.undoLast()
        check(edit("a.jpg").light.exposure == 0.5 && edit("b.jpg").light.exposure == 0 && edit("c.jpg").light.exposure == 0, "one ⌘Z takes it back from all")
        m.redoLast()
        check(["a.jpg", "b.jpg", "c.jpg"].allSatisfy { edit($0).light.exposure == 1 }, "and ⇧⌘Z makes it again on all")
        m.change { $0.crop = CropRect(x: 0.1, y: 0.1, w: 0.8, h: 0.8) }
        check(edit("c.jpg").crop.w == 0.8, "a crop goes when it's what changed")
        var c = edit("c.jpg"); c.crop = CropRect(x: 0, y: 0, w: 0.5, h: 1)
        m.change(on: item("c.jpg")!.id) { $0 = c }
        m.change { $0.light.shadows = 10 }
        check(edit("c.jpg").crop.w == 0.5 && edit("c.jpg").light.shadows == 10, "and stays out of it when it isn't")
        let preset = Preset(name: "Audit", from: { var e = EditSettings(); e.light.shadows = 10; e.light.clarity = 30; return e }(), groups: [.light])
        m.change(on: item("b.jpg")!.id) { $0.light.shadows = 0 }
        m.applyPreset(preset)
        check(edit("b.jpg").light.shadows == 10 && edit("b.jpg").light.clarity == 30, "a preset goes whole, also what the photo being edited had already")
        // away from the selection, or with the filter hiding some
        m.select(item("d.jpg")!.id)
        m.change { $0.light.blacks = -5 }
        check(!m.autoSyncActive && edit("a.jpg").light.blacks == 0, "with one photo selected it goes nowhere")
        m.resetAll()
        pick("a.jpg", "b.jpg")
        m.resetAll()
        check(edit("a.jpg").isDefault && edit("b.jpg").isDefault && !edit("c.jpg").isDefault, "Reset resets the selected ones whole")
        m.toggleAutoSync()
        m.flushSaves()
        check(Sidecar.peek(for: item("c.jpg")!.id)?.light.shadows == 10 && Sidecar.peek(for: item("b.jpg")!.id) == nil, "what was synced is what's saved")
    }

    private func quickDevelop() async {
        let d = folder("quick", ["a.jpg", "b.jpg", "c.jpg", "d.jpg"])
        m.open(d)
        m.goToGrid()
        await settle(500)
        pick("a.jpg"); m.change { $0.light.exposure = -0.5 }
        pick("b.jpg"); m.change { $0.light.exposure = 1; $0.light.contrast = 10 }
        pick("a.jpg", "b.jpg", "c.jpg")
        m.quickNudge(.exposure, by: 1)
        check(edit("a.jpg").light.exposure == 0.5 && edit("b.jpg").light.exposure == 2 && edit("c.jpg").light.exposure == 1 && edit("d.jpg").isDefault, "Quick Develop moves each selected photo from where it is")
        m.undoLast()
        check(edit("a.jpg").light.exposure == -0.5 && edit("b.jpg").light.exposure == 1 && edit("c.jpg").isDefault, "one ⌘Z takes it back from all")
        m.quickDevelop("Crop Ratio") { item, e in self.m.photoInfo(item).pixelSize.map { QuickDevelop.crop(e, .r1x1, sourceSize: $0) } ?? e }
        check(["a.jpg", "b.jpg", "c.jpg"].allSatisfy { edit($0).crop.ratio == .r1x1 && !edit($0).crop.isFull }, "Crop Ratio crops each by its own size")
        m.quickAuto(tone: true)
        await wait("Auto Tone on three photos", seconds: 60) { !self.m.quickAutoRunning }
        check(["a.jpg", "b.jpg", "c.jpg"].allSatisfy { m.history[item($0)!.id]?.undo.last?.label == "Auto Tone" } && edit("d.jpg").isDefault, "Auto sets each selected photo by itself")
        check(edit("b.jpg").crop.ratio == .r1x1, "and leaves the rest of it")
        m.undoLast()
        check(edit("a.jpg").light.exposure == -0.5 && edit("b.jpg").light.contrast == 10, "one ⌘Z takes Auto back from all")
        m.goToDevelop()
    }

    private func autoSyncManyPhotos() async {
        let names = (0..<80).map { String(format: "m%02d.jpg", $0) }
        let d = folder("many", names)
        m.open(d)
        await settle(500)
        m.select(m.items[0].id); m.selection = Set(m.items.map(\.id))
        await ready()
        m.autoSync = true
        m.change { $0.light.exposure = 0.7 }
        await wait("the saves") { !self.m.hasUnsavedEdits }
        check(m.items.allSatisfy { Sidecar.peek(for: $0.id)?.light.exposure == 0.7 }, "80 photos changed together are saved, in the background")
        await settle(900)                    // the folder watcher has seen them by now
        check(m.history[m.items[5].id]?.undo.count == 1, "their own saves aren't taken for another program's")
        m.change { $0.light.exposure = 0.9 }
        m.open(d)                            // away at once: nothing is lost
        await settle(300)
        check(m.items.allSatisfy { Sidecar.peek(for: $0.id)?.light.exposure == 0.9 }, "nor lost when the folder closes right after")
        m.autoSync = false
    }

    private func color(_ img: NSImage?) -> Double {
        guard let cg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return -1 }
        var px = [UInt8](repeating: 0, count: 4)
        CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(px[0]) + Double(px[1]) + Double(px[2])
    }

    private func developedThumbnails() async {
        let d = folder("thumbs", ["a.jpg", "b.jpg", "c.jpg"])
        var e = EditSettings(); e.light.exposure = -2; e.crop = CropRect(x: 0, y: 0, w: 0.25, h: 1)
        try? Sidecar.save(e, for: d.appendingPathComponent("b.jpg"))
        m.open(d)
        m.goToGrid()
        await wait("b's thumbnail") { self.m.developed[self.item("b.jpg")!.id] != nil }
        await wait("the files' own thumbnails") { self.m.items.allSatisfy { self.m.thumbnails[$0.id] != nil } }      // (compared with; they load on their own)
        let b = item("b.jpg")!.id, a = item("a.jpg")!.id
        let t = m.thumbnail(b)
        check((t.map { $0.size.width / $0.size.height } ?? 9) < 0.5 && color(t) < color(m.thumbnails[b]) * 0.75, "an edited photo's thumbnail shows its crop and exposure")
        check(m.developed[a] == nil && m.thumbnail(a) != nil, "an unedited one is the file's own")
        let drawn = m.developedThumbnails.perf.drawn
        m.open(d)
        await wait("b's thumbnail again") { self.m.developed[b] != nil }
        check(m.developedThumbnails.perf.drawn == drawn, "opened again it comes from the disk")
        // an edit, an undo, a paste, another program
        await ready()
        func follows(_ what: String, _ id: URL, brighter: Bool, _ body: () -> Void) async {
            let was = color(m.thumbnail(id)), img = m.thumbnail(id)
            body()
            await wait(what, seconds: 5) { self.m.thumbnail(id) !== img }
            let now = color(m.thumbnail(id))
            check(brighter ? now > was + 10 : now < was - 10, "the thumbnail follows \(what) (\(Int(was)) → \(Int(now)))")
        }
        m.select(a)
        await ready()
        await wait("the files' own thumbnails") { self.m.items.allSatisfy { self.m.thumbnails[$0.id] != nil } }
        await follows("an edit", a, brighter: true) { m.change { $0.light.exposure = 1.2 } }
        await follows("an undo", a, brighter: false) { m.undoLast() }
        check(m.developed[a] == nil, "back to no edits, back to the file's own")
        m.redoLast(); m.copySettings(); pick("c.jpg")
        await follows("a paste", item("c.jpg")!.id, brighter: true) { m.pasteSettings() }
        m.flushSaves()
        await settle(800)
        await follows("photon-cli", b, brighter: true) { var x = e; x.light.exposure = 1; try? Sidecar.save(x, for: b) }
        await follows("photon-cli on a photo that's been open", a, brighter: false) { var x = EditSettings(); x.light.exposure = -1; try? Sidecar.save(x, for: a) }
        pick("a.jpg", "b.jpg", "c.jpg")
        await follows("a rotation", item("a.jpg")!.id, brighter: true) { m.change { $0.light.exposure = 1.5 } }
        m.rotate(clockwise: true)
        await wait("the turn") { (self.m.thumbnail(self.m.currentID!)?.size.height ?? 0) > (self.m.thumbnail(self.m.currentID!)?.size.width ?? 0) }
        check((m.thumbnail(m.currentID!)?.size.height ?? 0) > (m.thumbnail(m.currentID!)?.size.width ?? 0), "and a turn turns it")
    }

    /// Doors leaning one way, or the other.
    private func doors(_ u: URL, lean: CGFloat) {
        let w = 900, h = 600
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        c.setFillColor(gray: 0.85, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for (i, x) in [CGFloat(120), 400, 700].enumerated() {
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x + (450 - x) * y / 600 * 0.12 * lean + y * 0.03 * lean, y: y) }
            c.setFillColor(gray: 0.3 + 0.1 * CGFloat(i), alpha: 1)
            c.addLines(between: [at(x, 60), at(x + 90, 60), at(x + 90, 520), at(x, 520)]); c.fillPath()
        }
        if let img = c.makeImage() { try? CIContext().writeJPEGRepresentation(of: CIImage(cgImage: img), to: u, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) }
    }

    private func uprightAndSync() async {
        let d = folder("doors", ["plain.jpg"])
        doors(d.appendingPathComponent("l.jpg"), lean: 1); doors(d.appendingPathComponent("r.jpg"), lean: -1)
        m.open(d)
        m.goToDevelop()
        pick("l.jpg", "r.jpg", "plain.jpg")
        await ready()
        m.autoSync = true
        m.setUpright(.vertical)
        await wait("Upright") { self.m.uprightBusy.isEmpty && !self.edit("r.jpg").transform.upright.isPending && self.edit("r.jpg").transform.upright.mode == .vertical }
        let l = edit("l.jpg").transform.upright, r = edit("r.jpg").transform.upright, p = edit("plain.jpg").transform.upright
        check(l.matrix != nil && r.matrix != nil && !l.noLines && !r.noLines && l.matrix != r.matrix, "Auto Sync works Upright out for each photo from its own lines")
        check(p.noLines && edit("plain.jpg").transform.isIdentity, "one without lines stays as it is")
        m.undoLast()
        check(["l.jpg", "r.jpg", "plain.jpg"].allSatisfy { edit($0).transform.upright.mode == .off }, "one ⌘Z takes Upright off all of them")
        m.redoLast()
        await settle(400)
        check(edit("r.jpg").transform.upright.matrix != nil, "and it's back after ⇧⌘Z")
        m.autoSync = false
        pick("l.jpg")
        await ready()
        // guides: two along the first door's sides
        m.setUpright(.off)
        await wait("Off") { self.m.uprightBusy.isEmpty }
        m.change { $0.guides = [Guide(x1: 198, y1: 80, x2: 136, y2: 540)]; self.m.straightenWithGuides(&$0) }
        check(m.edit.transform.isIdentity && m.edit.transform.upright.mode == .guided, "one guide waits for a second")
        m.change { $0.guides.append(Guide(x1: 682, y1: 80, x2: 698, y2: 540)); self.m.straightenWithGuides(&$0) }
        let e = m.edit, H = Geometry.outputMatrix(e.transform, width: 900, height: 600)
        check(e.guides.allSatisfy { abs(Upright.residualAngle($0, H)) * 180 / .pi < 0.05 }, "two straighten the photo as they're drawn")
        m.resetAll()
    }

    private func orderUnderAFilter() async {
        let d = folder("order", ["a.jpg", "b.jpg", "c.jpg", "d.jpg", "e.jpg"])
        m.open(d)
        await settle(400)
        pick("a.jpg", "c.jpg", "e.jpg"); m.applyLibrary(.rating(5))
        m.updateFilter { $0.rating = 5; $0.ratingOperator = .atLeast }
        m.select(item("e.jpg")!.id)
        m.dropInUserOrder(item("e.jpg")!.id, gap: 1)          // between a and c
        check(names(m.visibleItems) == ["a.jpg", "e.jpg", "c.jpg"], "dropped between a and c: \(names(m.visibleItems))")
        m.clearFilter()
        check(names(m.visibleItems) == ["a.jpg", "b.jpg", "e.jpg", "c.jpg", "d.jpg"], "the photos the filter hid stayed where they were: \(names(m.visibleItems))")
        m.setSort(.fileName, ascending: true)
    }

    private func hdrExposure() async {
        let d = folder("hdrpaste", ["n.jpg"])
        bracket(in: d)
        m.open(d)
        await settle(500)
        m.selection = Set(brackets().map(\.id))
        PhotoMergeController.shared.headless(.hdr, model: m)
        await merged()
        guard let hdr = m.items.first(where: { $0.master.pathExtension == "dng" }) else { check(false, "made an HDR"); return }
        m.select(hdr.id); await ready()
        m.change { $0.light.exposure = 8 }
        m.copySettings()
        pick("n.jpg"); m.pasteSettings()
        check(edit("n.jpg").light.exposure == 5, "Exposure +8 from an HDR is +5 on a normal photo (\(edit("n.jpg").light.exposure))")
        m.select(hdr.id); m.pasteSettings()
        check(m.edit.light.exposure == 8, "and stays +8 on the HDR")
    }

    private func missingPhotos() async {
        let d = folder("moved", ["a.jpg", "b.jpg", "c.jpg"])
        m.open(d)
        await settle(400)
        pick("a.jpg", "b.jpg", "c.jpg")
        m.collections.createCollection("Moves", in: nil, includeSelected: true, virtualCopies: false, makeTarget: false, model: m)
        guard let c = m.collections.lib.find("Moves") else { check(false, "made a collection"); return }
        let away = dir.appendingPathComponent("moved-away", isDirectory: true), fm = FileManager.default
        try? fm.removeItem(at: away); try? fm.createDirectory(at: away, withIntermediateDirectories: true)
        for n in ["a.jpg", "b.jpg"] { try? fm.moveItem(at: d.appendingPathComponent(n), to: away.appendingPathComponent(n)) }
        m.collections.lookForMissing(m)
        await wait("the missing photos") { self.m.collections.missing[c.id]?.count == 2 }
        check(m.collections.missing[c.id]?.count == 2 && m.collections.count(m.collections.lib[c.id]!) == 1, "photos moved in the Finder are missing, and not counted")
        if let key = m.collections.missing[c.id]?.first { m.collections.locate(key, at: away, in: c.id, model: m) }
        await wait("Locate") { self.m.collections.missing[c.id] == nil }
        check(m.collections.missing[c.id] == nil && m.collections.count(m.collections.lib[c.id]!) == 3, "Locate finds one, and the other that moved with it")
        m.collections.delete(c.id, model: m)
    }
}
