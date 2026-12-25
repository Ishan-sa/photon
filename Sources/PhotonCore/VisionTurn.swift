import CoreML
import Vision

/// Runs every Vision request on one thread of its own (see `OwnThread` for why: called from
/// Swift concurrency's workers, Vision can freeze the app). Requests run one after another, which
/// costs little, since they share one GPU and Neural Engine.
///
/// On a busy Mac the Neural Engine may refuse a request ("e5rt … call failed"). It is then run again on the
/// processor (text: after a moment), so a feature doesn't find nothing where there is something.
///
/// Every Vision call in Photon goes through here (`everyVisionCallUsesItsThread` checks the source).
public enum VisionTurn {
    static func perform(_ requests: [VNRequest], on handler: VNImageRequestHandler) throws {
        try OwnThread.vision.sync {
            try again({ try handler.perform(requests) }, prepare: { requests.map(onProcessor).contains(true) })
        }
    }

    /// The lines of text in a picture.
    ///
    /// The system's text reader does part of its work in Swift tasks, so it needs one of Swift concurrency's workers to be
    /// free, whatever thread it's called from. Hence no `sync` here, which would hold the caller's worker, and a
    /// thread apart from the other requests': workers that wait for those would never be let go behind a text.
    public static func readText(_ cg: CGImage, correcting: Bool = true) async throws -> [VNRecognizedTextObservation] {
        try await OwnThread.text.run {
            // The processor is no way out here: the reader keeps to what it has loaded. A busy Mac gets a moment instead.
            try patiently { _ in
                let r = VNRecognizeTextRequest()
                r.recognitionLevel = .accurate
                r.usesLanguageCorrection = correcting
                try VNImageRequestHandler(cgImage: cg).perform([r])
                return r.results ?? []
            }
        }
    }

    /// `work`, and once more if it fails and `prepare` could change how it runs. The first error is the one told.
    static func again(_ work: () throws -> Void, prepare: () -> Bool) throws {
        do { try work() } catch {
            guard prepare() else { throw error }
            do { try work() } catch _ { throw error }
        }
    }

    /// `work` from the start, up to once more after each pause (in seconds). The first error is the one told.
    static func patiently<T>(pauses: [TimeInterval] = [0.3, 2], _ work: (_ attempt: Int) throws -> T) throws -> T {
        var first: Error?
        for n in 0...pauses.count {
            if n > 0 { Thread.sleep(forTimeInterval: pauses[n - 1]) }
            do { return try work(n) } catch { first = first ?? error }
        }
        throw first!
    }

    /// Moves what can run on the processor there. false: nothing could be moved.
    static func onProcessor(_ r: VNRequest) -> Bool {
        guard let stages = try? r.supportedComputeStageDevices else { return false }
        var moved = false
        for (stage, devices) in stages {
            guard let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) else { continue }
            r.setComputeDevice(cpu, for: stage)
            moved = true
        }
        return moved
    }
}
