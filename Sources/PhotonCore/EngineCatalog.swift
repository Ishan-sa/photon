import Foundation

/// Which Remove / Generative Fill engines are ready to use on this Mac.
public enum EngineCatalog {
    public static func available() -> [InpaintEngine] {
        var list: [InpaintEngine] = [ContentAwareEngine()]
        list += extraEngines()
        return list
    }

    /// Engines that need setup (a downloaded model, an API key). Filled in by later steps.
    static func extraEngines() -> [InpaintEngine] { [] }
}
