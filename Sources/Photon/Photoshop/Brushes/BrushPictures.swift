import AppKit
import PhotonCore
import SwiftUI

// The brush pictures of the panels and pickers. They are drawn off the main thread and kept, so
// a drag on a slider or a scroll through the presets never waits for one.

@MainActor enum BrushPictures {
    struct Key: Hashable, Sendable {
        var brush: BrushSettings
        /// Pixels.
        var width: Int, height: Int
        /// The tip on its own rather than a stroke.
        var tip = false
    }
    private static var made: [Key: CGImage] = [:]
    private static var order: [Key] = []

    static func ready(_ k: Key) -> CGImage? { made[k] }

    static func make(_ k: Key) async -> CGImage? {
        if let i = made[k] { return i }
        let i = await Task.detached(priority: .userInitiated) {
            k.tip ? k.brush.tipPicture(side: min(k.width, k.height)) : k.brush.strokePicture(width: k.width, height: k.height)
        }.value
        guard let i else { return nil }
        if made.updateValue(i, forKey: k) == nil { order.append(k) }
        while order.count > 400 { made[order.removeFirst()] = nil }
        return i
    }
}

/// A brush's stroke, or its tip, drawn when it's ready; the last one stays until then.
struct BrushPicture: View {
    let brush: BrushSettings
    let width: CGFloat, height: CGFloat
    var tip = false
    @Environment(\.displayScale) private var scale
    @State private var image: CGImage?

    var body: some View {
        let k = BrushPictures.Key(brush: brush, width: max(Int(width * scale), 8), height: max(Int(height * scale), 8), tip: tip)
        Group {
            if let i = BrushPictures.ready(k) ?? image { Image(decorative: i, scale: scale).resizable().interpolation(.high).aspectRatio(contentMode: .fit) } else { Color.clear }
        }
        .frame(width: width, height: height)
        .task(id: k) {
            // while a slider moves only the last one is drawn
            if image != nil { try? await Task.sleep(for: .milliseconds(12)) }
            if !Task.isCancelled, let i = await BrushPictures.make(k), !Task.isCancelled { image = i }
        }
    }
}
