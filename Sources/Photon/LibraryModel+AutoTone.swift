import Foundation
import PhotonCore

/// Photos whose Auto tone estimate is running (a second click waits for the first).
@MainActor private var autoToneRunning: Set<URL> = []

extension LibraryModel {
    /// Basic panel's Auto button: sets the tone sliders for this photo, as one undo step.
    /// Measured on a separate copy of the photo off the main thread (SourceImage isn't thread-safe),
    /// like Auto white balance; applied only if the same photo is still selected.
    func autoTone() {
        guard let item = current, !autoToneRunning.contains(item.id) else { return }
        let settings = edit
        let id = item.id
        autoToneRunning.insert(id)
        Task.detached(priority: .userInitiated) {
            let start = Date()
            let light = (try? SourceImage(url: item.master, isRAW: item.isRAW)).map { AutoTone.estimate($0, settings) }
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            await MainActor.run {
                autoToneRunning.remove(id)
                guard let l = light, self.currentID == id else { return }
                if ProcessInfo.processInfo.arguments.contains("--harness") {
                    print("auto-tone (\(ms) ms): exposure \(l.exposure) contrast \(l.contrast) highlights \(l.highlights) shadows \(l.shadows) whites \(l.whites) blacks \(l.blacks)")
                }
                self.change(label: "Auto Tone") {
                    $0.light.exposure = l.exposure; $0.light.contrast = l.contrast
                    $0.light.highlights = l.highlights; $0.light.shadows = l.shadows
                    $0.light.whites = l.whites; $0.light.blacks = l.blacks
                }
            }
        }
    }
}
