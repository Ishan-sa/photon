import AppKit
import PhotonCore
import QuartzCore

/// `--perf-photos-smooth`: a slider, a brush stroke on a mask, panning and zooming in Develop at
/// 120 steps a second: the main thread's work per step, how many steps it keeps up with, and how
/// many frames of the photo come out. `--perf-photos-only a,b` runs some of them.
@MainActor enum PerfPhotos {
    static func run(_ model: LibraryModel) async {
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "timing")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        model.goToDevelop()
        for _ in 0..<600 where model.source == nil { try? await Task.sleep(for: .milliseconds(50)) }
        guard let src = model.source else { return }
        await PerfHarness.phase("photos-shown") {
            PerfHarness.flush()
            try? await Task.sleep(for: .milliseconds(1500))
            return [:]
        }

        // the first move of each slider, drawn: a kernel used for the first time is compiled then
        let firsts: [(String, (inout EditSettings) -> Void)] = [
            ("exposure", { $0.light.exposure = 0.1 }), ("shadows", { $0.light.shadows = 10 }), ("temperature", { $0.light.temperature = 5 }),
            ("vibrance", { $0.light.vibrance = 10 }), ("texture", { $0.light.texture = 10 }), ("clarity", { $0.light.clarity = 10 }),
            ("dehaze", { $0.light.dehaze = 10 }), ("curve", { $0.toneCurve.lights = 5 }), ("hsl", { $0.hsl.saturation[0] = 5 }),
            ("grading", { $0.colorGrading.shadows.saturation = 10 }), ("sharpen", { $0.detail.sharpenAmount = 20 }),
            ("noise", { $0.detail.noiseLuminance = 10 }), ("calibration", { $0.calibration.redHue = 5 }),
            ("vignette", { $0.effects.vignetteAmount = -10 }), ("grain", { $0.effects.grainAmount = 10 })]
        for (name, set) in firsts where wanted("photos-first") {
            await PerfHarness.phase("photos-first-" + name) {
                var e = model.edit; set(&e); model.edit = e
                try? await Task.sleep(for: .milliseconds(700))
                return [:]
            }
        }
        model.edit = EditSettings()
        try? await Task.sleep(for: .milliseconds(1500))
        model.beginChange(); PanelsWait.isOn = true          // as the sliders do
        await steps("photos-exposure") { t in model.edit.light.exposure = -1 + 2 * t }
        PanelsWait.isOn = false; model.endChange()
        model.beginChange(); PanelsWait.isOn = true          // as the sliders do
        await steps("photos-texture") { t in model.edit.light.texture = 60 * t }
        PanelsWait.isOn = false; model.endChange()

        model.brushSize = 200; model.brushHardness = 40
        let ws = model.edit.workingSize(src.size)
        var stroke = BrushStroke(points: [CurvePoint(0.3, 0.5)], size: 200 / ws.width, hardness: 0.4, flow: 1, opacity: 1)
        if wanted("photos-brush") {
            model.addLayer(.exposure)
            PanelsWait.isOn = true
            model.beginMaskItem(.stroke(stroke))
            var i = 0.0
            await steps("photos-brush") { _ in
                i += 1
                let a = i / 240 * 4 * .pi
                stroke.points.append(CurvePoint(0.5 - cos(a) * 0.2, 0.5 + sin(a * 1.5) * 0.2))
                model.updateLastMaskItem(.stroke(stroke))
            }
            PanelsWait.isOn = false; model.endChange()
        }
        model.setZoom(1, anchor: nil)
        try? await Task.sleep(for: .milliseconds(1500))
        await steps("photos-pan-100pct") { t in model.panBy(t < 0.5 ? 10 : -10, t < 0.5 ? 6 : -6) }
        model.beginChange(); PanelsWait.isOn = true          // as the sliders do
        await steps("photos-exposure-100pct") { t in model.edit.light.exposure = -1 + 2 * t }
        PanelsWait.isOn = false; model.endChange()
        model.zoom = nil
    }

    private static func wanted(_ name: String) -> Bool {
        guard let v = PSHarness.value(CommandLine.arguments, "--perf-photos-only") else { return true }
        return v.split(separator: ",").contains { name == $0 }
    }

    private static func steps(_ name: String, _ body: (Double) -> Void) async {
        guard wanted(name) else { return }
        PerfHarness.flush()
        try? await Task.sleep(for: .milliseconds(400))
        var work: [Double] = []
        await PerfHarness.phase(name) {
            let n = 240, t0 = CACurrentMediaTime(), frames = FrameClock.shared.count
            var i = 1
            // steps that come while the app is busy are joined into one, as the system does with a mouse's
            while i < n {
                let due = t0 + Double(i) / 120, now = CACurrentMediaTime()
                if now < due { try? await Task.sleep(for: .seconds(due - now)) } else { await Task.yield() }
                i = max(i, min(n - 1, Int((CACurrentMediaTime() - t0) * 120)))
                let t = CACurrentMediaTime(), x = Double(i) / Double(n)
                body(x < 0.5 ? 2 * x : 2 - 2 * x)
                PerfHarness.flush()
                work.append((CACurrentMediaTime() - t) * 1000)
                i += 1
            }
            let seconds = CACurrentMediaTime() - t0
            var out = PerfHarness.stats(work).reduce(into: [String: Any]()) { $0["event_" + $1.key] = $1.value }
            out["missedFrames120"] = work.filter { $0 > 8.3 }.count
            out["eventsPerSecond"] = Double(work.count) / seconds
            out["framesPerSecond"] = Double(FrameClock.shared.count - frames) / seconds
            return out
        }
        try? await Task.sleep(for: .milliseconds(300))
    }
}
