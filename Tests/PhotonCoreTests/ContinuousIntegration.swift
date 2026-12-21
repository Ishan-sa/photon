import Foundation

/// Continuous integration (GitHub Actions and most CI services set `CI=true`). A test that needs
/// something a CI runner doesn't have is disabled there, with the reason, and always runs locally:
///
///     @Test(.disabled(if: ContinuousIntegration.isRunning, "why it can't run on CI"))
///
/// CONTRIBUTING.md lists every test gated this way; add new ones there too.
enum ContinuousIntegration {
    static let isRunning: Bool = {
        guard let v = ProcessInfo.processInfo.environment["CI"]?.lowercased() else { return false }
        return !v.isEmpty && v != "0" && v != "false"
    }()
}
