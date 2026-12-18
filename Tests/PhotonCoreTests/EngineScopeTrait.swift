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
        let name = "com.ishansachdeva.photon.tests.engines-\(UUID().uuidString)"
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("photon-engines-\(UUID().uuidString)", isDirectory: true)
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubProtocol.self]
        let scope = EngineScope(keys: .init(), store: UserDefaults(suiteName: name)!, session: URLSession(configuration: c),
                                subjectMasks: tmp.appendingPathComponent("masks"), models: tmp.appendingPathComponent("models"))
        defer {
            UserDefaults.standard.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: tmp)
        }
        try await EngineScope.$current.withValue(scope) { try await function() }
    }
}

extension Trait where Self == IsolatedEngines {
    static var isolatedEngines: Self { Self() }
}
