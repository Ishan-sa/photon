import AppKit
import PhotonCore
import QuartzCore

/// Phases of --perf-library that are only run when asked for (docs/performance.md):
///   --perf-phases edited     the developed thumbnails: until every edited photo on screen shows its own,
///                            then a scroll through edited photos, an edit until its thumbnail shows it, and an undo
///   --perf-phases autosync   Auto Sync on 200 selected photos: a drag's ticks, its end, one more change, ⌘Z
///                            (writes sidecars: use a copy of the folder)
extension PerfHarness {
    static func thumbnailsAndSync(_ model: LibraryModel, speed: Double) async {
        if phases.contains("edited") { await edited(model, speed: speed) }
        if phases.contains("autosync") { await autoSync(model) }
    }

    private static func ms(_ t: Double) -> Double { (CACurrentMediaTime() - t) * 1000 }

    private static func wait(_ seconds: Double, _ done: () -> Bool) async -> Double {
        let t = CACurrentMediaTime()
        while !done(), CACurrentMediaTime() - t < seconds { try? await Task.sleep(for: .milliseconds(4)) }
        return ms(t)
    }

    private static func edited(_ model: LibraryModel, speed: Double) async {
        model.goToGrid()
        flush()
        let all = model.items.filter { model.isEdited($0.id) }
        await phase("edited-visible") {
            let t = await wait(60) { model.developedThumbnails.isIdle }
            let on = LibraryCollection.photosOnScreen().shown.filter { model.isEdited($0.id) }
            return ["untilAllShowMs": t, "editedOnScreen": on.count, "shown": on.filter { model.developed[$0.id] != nil }.count,
                    "edited": all.count, "fromDisk": model.developedThumbnails.perf.fromDisk, "drawn": model.developedThumbnails.perf.drawn]
        }
        let before = model.developedThumbnails.perf
        await gridScroll(model, name: "edited-scroll", frames: 600, speed: speed)
        await phase("edited-scroll-settle") {
            let t = await wait(60) { model.developedThumbnails.isIdle }
            let p = model.developedThumbnails.perf
            return ["untilAllShowMs": t, "drawn": p.drawn - before.drawn, "fromDisk": p.fromDisk - before.fromDisk, "stopped": p.stopped - before.stopped]
        }
        // an edit in Develop, until the filmstrip shows it
        guard let item = all.first ?? model.items.first else { return }
        model.select(item.id)
        model.goToDevelop()
        _ = await wait(10) { model.source != nil && !model.loadingSource }
        try? await Task.sleep(for: .milliseconds(600))
        var edits: [Double] = [], undos: [Double] = []
        await phase("edited-update", extra: ["steps": 10]) {
            for i in 0..<10 {
                var was = model.developed[item.id], t = CACurrentMediaTime()
                model.change { $0.light.exposure = 0.31 + Double(i) * 0.1 }
                _ = await wait(10) { model.developed[item.id] !== was }
                edits.append(ms(t))
                was = model.developed[item.id]; t = CACurrentMediaTime()
                model.undoLast()
                _ = await wait(10) { model.developed[item.id] !== was || !model.isEdited(item.id) }
                undos.append(ms(t))
            }
            return stats(edits).reduce(into: stats(undos).reduce(into: [:]) { $0["undo_" + $1.key] = $1.value }) { $0["edit_" + $1.key] = $1.value }
        }
    }

    private static func autoSync(_ model: LibraryModel) async {
        let shown = model.visibleItems
        guard shown.count >= 200, let first = shown.first else { return }
        model.goToDevelop()
        model.select(first.id)
        _ = await wait(10) { model.source != nil && !model.loadingSource }
        model.selection = Set(shown.prefix(200).map(\.id))
        flush()
        await phase("autosync-on") {
            let t = CACurrentMediaTime()
            model.toggleAutoSync()
            flush()
            let on = ms(t)
            try? await Task.sleep(for: .milliseconds(800))
            return ["callMs": on]
        }
        var ticks: [Double] = [], ends: [Double] = []
        await phase("autosync-drag", extra: ["selected": 200]) {
            for round in 0..<3 {
                model.beginChange()
                for i in 1...30 {
                    let t = CACurrentMediaTime()
                    var e = model.edit; e.light.exposure = Double(i) / 30 + Double(round); model.edit = e
                    flush()
                    ticks.append(ms(t))
                    try? await Task.sleep(for: .milliseconds(8))
                }
                let t = CACurrentMediaTime()
                model.endChange()
                flush()
                ends.append(ms(t))
                try? await Task.sleep(for: .milliseconds(200))
            }
            return stats(ticks).reduce(into: stats(ends).reduce(into: [:]) { $0["end_" + $1.key] = $1.value }) { $0["tick_" + $1.key] = $1.value }
        }
        await phase("autosync-save") {
            _ = await wait(20) { !model.hasUnsavedEdits }
            let want = model.edit.light.exposure
            return ["onDisk": shown.prefix(200).filter { Sidecar.peek(for: $0.id)?.light.exposure == want }.count]
        }
        await phase("autosync-undo") {
            let t = CACurrentMediaTime()
            model.undoLast()
            flush()
            let took = ms(t)
            let back = shown.prefix(200).filter { model.settings(for: $0.id).light.exposure == model.edit.light.exposure }.count
            _ = await wait(20) { !model.hasUnsavedEdits }
            return ["undoAndDrawMs": took, "together": back]
        }
        model.toggleAutoSync()
        model.select(first.id)
    }
}
