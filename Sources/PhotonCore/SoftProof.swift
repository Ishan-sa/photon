import CoreImage

/// The output space a soft proof simulates.
public enum ProofProfile: Codable, Equatable, Hashable, Sendable {
    case sRGB, displayP3, adobeRGB
    /// An ICC profile file (printer/paper profiles).
    case icc(path: String)

    public var label: String {
        switch self {
        case .sRGB: "sRGB"
        case .displayP3: "Display P3"
        case .adobeRGB: "Adobe RGB (1998)"
        case .icc(let path): ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        }
    }
}

public enum ProofIntent: String, Codable, CaseIterable, Sendable {
    case perceptual, relative
}

/// Soft proofing state (a view setting, not saved with the photo).
public struct SoftProofSettings: Equatable, Hashable, Sendable {
    public var profile: ProofProfile = .sRGB
    public var intent: ProofIntent = .relative
    /// Simulate paper white and ink black (printer profiles).
    public var simulatePaper = false
    /// Mark colours the profile can't reproduce.
    public var gamutWarning = false
    public init() {}
}

/// STUB: returns the image unchanged until implemented. Runs on the finished preview.
public enum SoftProof {
    public static func apply(_ img: CIImage, _ s: SoftProofSettings) -> CIImage { img }
}
