import Foundation
import PhotonCore

/// The Remove tool: paint over something, an engine fills it, the fill lands on a Retouch layer.
extension LibraryModel {
    var currentEngine: InpaintEngine? { engines.first { $0.id == removeEngineID } ?? engines.first }

    /// Rebuilds the engine list in the background (loading LaMa takes a few seconds).
    func refreshEngines() {
        Task.detached(priority: .utility) {
            // an automated run reads no keys, so it has nothing that sends, unless it names its engine
            let list = EngineCatalog.available(cloud: !QuietRun.on || CommandLine.arguments.contains("--engine"))
            await MainActor.run { self.engines = list }
        }
    }

    func applyRemove() {
        guard !removing, !removeStrokes.isEmpty, let item = current, let engine = currentEngine else { return }
        let strokes = removeStrokes
        let prompt = removePrompt.trimmingCharacters(in: .whitespaces).isEmpty ? nil : removePrompt
        // the fill goes on the selected Retouch layer, or a new "Remove" layer on top of the selection
        var e = edit
        let targetIndex: Int
        if let i = selectedLayerIndex, case .retouch = e.layers[i].adjustment {
            targetIndex = i
        } else {
            let at = selectedLayerIndex.map { $0 + 1 } ?? e.layers.count
            e.layers.insert(Layer(.retouch(Retouch()), name: "Remove"), at: min(at, e.layers.count))
            targetIndex = min(at, e.layers.count - 1)
        }
        // the photo as it looks under the fill: Develop + the layers below, plus this layer's own work so far
        var below = e
        below.layers = Array(e.layers.prefix(targetIndex + 1))
        below.crop = CropRect()
        let layerID = e.layers[targetIndex].id
        let id = item.id
        removing = true
        Task.detached(priority: .userInitiated) {
            let result: Result<FillPatch, Error>
            do {
                let src = try SourceImage(url: item.master, isRAW: item.isRAW)
                let composite = Pipeline.render(src, below, maxDimension: nil, crop: false)
                result = .success(try await Remover.run(engine: engine, composite: composite, strokes: strokes, prompt: prompt, photo: item.master))
            } catch {
                result = .failure(error)
            }
            await MainActor.run {
                self.removing = false
                switch result {
                case .success(let patch):
                  let apply = {
                    // on the photo it was painted on, whichever is current by now
                    self.change(on: id) { s in
                        if !s.layers.contains(where: { $0.id == layerID }) {
                            let at = min(targetIndex, s.layers.count)
                            var l = e.layers[targetIndex]
                            l.adjustment = .retouch(Retouch())
                            s.layers.insert(l, at: at)
                        }
                        guard let i = s.layers.firstIndex(where: { $0.id == layerID }), case .retouch(var r) = s.layers[i].adjustment else { return }
                        r.fills.append(patch)
                        s.layers[i].adjustment = .retouch(r)
                    }
                    guard self.currentID == id else { return }
                    self.selectedLayerID = layerID
                    self.removeStrokes = []
                  }
                  // never fold the fill into a drag that's in progress: give it its own undo step
                  if self.isChanging { self.afterGesture.append(apply) } else { apply() }
                case .failure(let err):
                    self.alert = err.localizedDescription
                }
            }
        }
    }
}
