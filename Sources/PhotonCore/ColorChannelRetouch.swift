import CoreGraphics
import Foundation

// The retouching tools with only some colour channels selected in the Channels panel. What they make
// is a layer (a Retouch layer, Dodge & Burn, a patch) or a paint item, and both can hold back to some
// channels (ColorChannels.swift): the others stay as they were, and it can all be changed later.

extension DocLayer {
    /// Whether what's put on the layer shows in exactly these channels (nil = all of them).
    public func shows(only c: ColorChannels?, in space: DocColorSpace) -> Bool {
        var other = self
        other.blend(only: c ?? .all, in: space)
        return (other.advancedBlending ?? AdvancedBlending()) == (advancedBlending ?? AdvancedBlending())
    }

    var isRetouchLayer: Bool { if case .adjustment(.retouch) = content { true } else { false } }
}

extension PhotonDocument {
    /// The active layer when it's a Retouch layer for these channels: strokes and patches go on it.
    public func retouchLayer(active: UUID?, channels: ColorChannels?) -> UUID? {
        guard let a = active, let l = layer(a), l.isRetouchLayer, l.shows(only: channels, in: canvas.colorSpace) else { return nil }
        return a
    }

    /// A layer made for an edit to these channels.
    public func holding(_ l: DocLayer, to channels: ColorChannels?) -> DocLayer {
        guard let channels, channels != .all else { return l }
        var l = l
        l.blend(only: channels, in: canvas.colorSpace)
        return l
    }
}

extension DodgeBurn {
    /// Whether strokes for these channels can go on `l`.
    public static func isOwnLayer(_ l: DocLayer, sponge: Bool, channels: ColorChannels?, in space: DocColorSpace) -> Bool {
        isOwnLayer(l, sponge: sponge) && l.shows(only: channels, in: space)
    }
}
