import AppKit
import PhotonCore
import SwiftUI

// Two small Photoshop behaviours shared by Compose mode's dialogs and number fields:
// - holding ⌥ in a dialog turns its Cancel button into Reset, which puts every value back to what
//   the dialog opened with and leaves the dialog open (PSCancelButton);
// - with a number field focused, ↑ / ↓ step its value, ⇧ by ten (psArrowSteps; the arithmetic is
//   PhotonCore's FieldStepping).

// MARK: - Cancel / Reset

/// Whether ⌥ is down, kept live while a dialog is on screen.
@MainActor @Observable final class PSOptionKeyWatcher {
    private(set) var down = false
    /// The harness holds ⌥ down without a keyboard (PHOTON_HARNESS_OPTION=1; nil: the real key).
    static var harnessDown: Bool? = ProcessInfo.processInfo.environment["PHOTON_HARNESS_OPTION"].map { $0 == "1" }
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    func start() {
        refresh(NSEvent.modifierFlags)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            let f = e.modifierFlags
            MainActor.assumeIsolated { self?.refresh(f) }
            return e
        }
        // ⌥ may have gone up or down while another app or window had the keyboard
        for name in [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh(NSEvent.modifierFlags) }
            })
        }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        down = false
    }

    private func refresh(_ f: NSEvent.ModifierFlags) {
        let on = Self.harnessDown ?? f.contains(.option)
        if on != down { down = on }
    }
}

/// A dialog's Cancel button, as in Photoshop: with ⌥ held it reads "Reset" and clicking it puts
/// the dialog's values back to how they were when it opened (the dialog stays open). Esc always
/// cancels.
struct PSCancelButton: View {
    let cancel: () -> Void
    let reset: () -> Void
    @State private var option = PSOptionKeyWatcher()

    init(cancel: @escaping () -> Void, reset: @escaping () -> Void) {
        self.cancel = cancel
        self.reset = reset
    }

    var body: some View {
        Button(option.down ? "Reset" : "Cancel") {
            // Esc reaches the button as its cancel shortcut: that is Cancel, ⌥ or not
            if option.down, NSApp.currentEvent?.type != .keyDown { reset() } else { cancel() }
        }
        .keyboardShortcut(.cancelAction)
        .help(option.down ? "Put every value back to how it was when the dialog opened" : "Hold ⌥ to reset the values instead")
        .onAppear { option.start() }
        .onDisappear { option.stop() }
    }
}

// MARK: - ↑ / ↓ in number fields

/// A keyboard monitor that hands ↑ / ↓ to the focused number field (the field editor would
/// otherwise move the caret). Only for the window the field was focused in.
@MainActor final class PSFieldArrowKeys {
    /// (up, shift) for each press; replaced on every render so it sees the field's current value.
    var handler: ((Bool, Bool) -> Void)?
    nonisolated(unsafe) private var monitor: Any?
    private weak var window: NSWindow?

    func attach() {
        window = NSApp.keyWindow
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard e.keyCode == 126 || e.keyCode == 125,
                  e.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return e }
            let up = e.keyCode == 126, shift = e.modifierFlags.contains(.shift), number = e.windowNumber
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let handler = self.handler, let w = self.window, w.windowNumber == number,
                      w.firstResponder is NSTextView else { return false }
                handler(up, shift)
                return true
            }
            return handled ? nil : e
        }
    }

    func detach() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        window = nil
    }

    deinit {
        if let m = monitor { NSEvent.removeMonitor(m) }
    }
}

private struct PSArrowSteps: ViewModifier {
    let focused: Bool
    let step: (Bool, Bool) -> Void
    @State private var keys = PSFieldArrowKeys()

    func body(content: Content) -> some View {
        keys.handler = step
        return content
            .onChange(of: focused, initial: true) { _, f in if f { keys.attach() } else { keys.detach() } }
            .onDisappear { keys.detach() }
    }
}

extension View {
    /// Photoshop's ↑ / ↓ in a focused number field: `step(up, shift)` for each press.
    func psArrowSteps(focused: Bool, _ step: @escaping (_ up: Bool, _ shift: Bool) -> Void) -> some View {
        modifier(PSArrowSteps(focused: focused, step: step))
    }
}
