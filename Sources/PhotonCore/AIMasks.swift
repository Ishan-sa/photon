import CoreImage

/// Parts of a person that Select People can mask (Lightroom's list).
public enum PersonPart: String, Codable, CaseIterable, Sendable {
    case body, face, skin, hair, eyebrows, eyes, lips, teeth, clothes
}

/// Select People: which people (nil = everyone) and which parts.
public struct PeopleSelection: Codable, Equatable, Hashable, Sendable {
    /// Indices into the people detected on the photo, left to right; nil = all people.
    public var people: [Int]?
    public var parts: [PersonPart] = [.body]
    public init(people: [Int]? = nil, parts: [PersonPart] = [.body]) { self.people = people; self.parts = parts }
}

/// Renders the AI mask shapes (sky, background, people, object). Masks are greyscale images
/// (white = selected) with the extent of `base`, the developed photo. `key` identifies the photo
/// and its geometry, for caching detection results.
/// STUB: returns an empty (black) mask until implemented.
public enum AIMasks {
    public static func render(_ shape: MaskShape, base: CIImage, key: String) -> CIImage {
        CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: base.extent)
    }
}
