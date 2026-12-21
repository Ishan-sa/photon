import Vision

/// Runs every Vision request on one thread of its own (see `OwnThread` for why: called from
/// Swift concurrency's workers, Vision can freeze the app). Requests run one after another, which
/// costs little, since they share one GPU and Neural Engine.
///
/// Every Vision call in Photon goes through here (`everyVisionCallUsesItsThread` checks the source).
enum VisionTurn {
    static func perform(_ requests: [VNRequest], on handler: VNImageRequestHandler) throws {
        try OwnThread.vision.sync { try handler.perform(requests) }
    }
}
