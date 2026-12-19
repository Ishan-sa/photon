import Testing
@testable import PhotonCore

/// Select ▸ Color Range's dialog: Cancel puts the shared settings back as they were when it
/// opened; OK keeps the dialog's changes; ⌥ Reset returns to the opening settings.
struct ColorRangeDialogTests {
    let opening = ColorRangeSettings(mode: .sampled, fuzziness: 40, invert: false, samples: [RGB(1, 0, 0)], subtract: [])
    var edited: ColorRangeSettings {
        ColorRangeSettings(mode: .highlights, fuzziness: 150, invert: true, samples: [RGB(1, 0, 0), RGB(0, 1, 0)], subtract: [RGB(0, 0, 1)])
    }

    @Test func cancelRestoresTheOpeningSettings() {
        var d = ColorRangeDialogSession()
        #expect(!d.isOpen)
        d.open(opening)
        #expect(d.isOpen)
        #expect(d.close(keep: false, current: edited) == opening)
        #expect(!d.isOpen)
    }

    @Test func okKeepsTheChanges() {
        var d = ColorRangeDialogSession()
        d.open(opening)
        #expect(d.close(keep: true, current: edited) == edited)
        #expect(!d.isOpen)
    }

    @Test func resetReturnsToTheOpeningAndStaysOpen() {
        var d = ColorRangeDialogSession()
        #expect(d.reset() == nil)
        d.open(opening)
        #expect(d.reset() == opening)
        #expect(d.isOpen)
        // after a Reset and more changes, Cancel still goes back to the opening settings
        #expect(d.close(keep: false, current: edited) == opening)
    }

    @Test func closingWhenNotOpenChangesNothing() {
        var d = ColorRangeDialogSession()
        #expect(d.close(keep: false, current: edited) == edited)
    }
}
