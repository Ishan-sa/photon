import Testing
@testable import PhotonCore

@Suite struct PipelineWarmUpTests {
    @Test func drawsAPictureForEverySection() {
        #expect(PipelineWarmUp.run())
        for (name, set) in PipelineWarmUp.steps {
            var e = EditSettings()
            set(&e)
            #expect(!e.isDefault, "\(name) changes nothing")
        }
    }
}
