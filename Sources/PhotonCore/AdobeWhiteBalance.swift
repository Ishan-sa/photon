import Foundation

/// Lightroom's Temp and Tint as the RAW decoder's. Adobe and Apple describe the same light with different
/// numbers: Apple's Kelvin is about 5 % higher, and its tint runs steeper and starts lower. Taken as they
/// are, a photo with its own white balance came out too blue or too pink.
///
/// Measured on 19 Sony A7 IV pictures left As Shot (3,150 to 6,300 K, tint 9 to 49), where both programs name
/// the light the camera recorded: within 2 mired and 1.5 of tint on average (13 and 6 without this).
public enum AdobeWhiteBalance {
    public static func decoder(kelvin: Double, tint: Double) -> (kelvin: Double, tint: Double) {
        guard kelvin.isFinite, tint.isFinite, kelvin > 0 else { return (kelvin, tint) }
        let m = 1e6 / min(max(kelvin, 2000), 50000)
        let mired = max(7.22 + 0.933 * m - 0.152 * tint, 20)
        return ((1e6 / mired).rounded(), ((-29.84 + 0.077 * m + 1.353 * tint) * 10).rounded() / 10)
    }
}
