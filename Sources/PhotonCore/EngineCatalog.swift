import Foundation

/// Which Remove / Generative Fill engines are ready to use on this Mac.
public enum EngineCatalog {
    /// `cloud`: also the services with a key.
    public static func available(cloud: Bool = true) -> [InpaintEngine] {
        var list: [InpaintEngine] = [ContentAwareEngine()]
        list += extraEngines(cloud: cloud)
        return list
    }

    /// Engines that need setup (a downloaded model, an API key). Filled in by later steps.
    static func extraEngines(cloud: Bool) -> [InpaintEngine] {
        var list: [InpaintEngine] = []
        if let lama = LaMaModel.engine() { list.append(lama) }
        if cloud { list += CloudEngines.configured() }
        return list
    }
}
