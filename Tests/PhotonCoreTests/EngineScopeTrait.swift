import Foundation
import Testing
@testable import PhotonCore

/// Runs each test in its own `EngineScope`: in-memory keys (never the Keychain), its own
/// settings, the fake server and temporary model / subject folders. Tests in other suites (and
/// the agent tests, in the same process) never see them.
struct IsolatedEngines: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { try await function(); return }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("photon-engines-\(UUID().uuidString)", isDirectory: true)
        // a suite name that is a path keeps the settings file in the temporary folder, so
        // no empty plist is left in ~/Library/Preferences after the test
        let name = tmp.appendingPathComponent("settings").path
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubProtocol.self]
        let scope = EngineScope(keys: .init(), store: UserDefaults(suiteName: name)!, session: URLSession(configuration: c),
                                subjectMasks: tmp.appendingPathComponent("masks"), models: tmp.appendingPathComponent("models"))
        defer {
            try? FileManager.default.removeItem(at: tmp)
        }
        try await EngineScope.$current.withValue(scope) { try await function() }
    }
}

extension Trait where Self == IsolatedEngines {
    static var isolatedEngines: Self { Self() }
}
