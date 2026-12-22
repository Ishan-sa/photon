import AppKit

/// Work a view found out about while it was being laid out or drawn, done once that has finished.
///
/// Changing observable data from `layout()`, `updateNSView` or `draw(_:)` makes SwiftUI ask for
/// another layout pass in the middle of the current one. AppKit allows only so many, then stops the
/// app: a document shown in two windows did that. Asks from one view before the next turn of the run loop become one.
@MainActor enum AfterLayout {
    private static var waiting: Set<ObjectIdentifier> = []

    static func run<V: NSView>(_ view: V, _ body: @escaping @MainActor (V) -> Void) {
        let id = ObjectIdentifier(view)
        guard waiting.insert(id).inserted else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                waiting.remove(id)
                body(view)
            }
        }
    }
}
