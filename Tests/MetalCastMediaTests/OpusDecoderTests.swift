import Foundation
import MetalCastMedia
import Testing

struct OpusDecoderTests {
    @Test("Decode a synthetic 440 Hz stereo packet without opening an audio device")
    func opusDecoding() throws {
        let decoder = try #require(OpusDecoder())
        let file = try #require(Bundle.module.url(forResource: "tone", withExtension: "opusframe",
                                                   subdirectory: "Fixtures"))
        let packet = try Data(contentsOf: file)
        #expect(!decoder.enqueue(Data()) { _ in })
        #expect(!decoder.enqueue(Data(count: 4097)) { _ in })
        let ready = DispatchSemaphore(value: 0)
        try #require(decoder.enqueue(packet) { pcm in
            #expect((3200...3840).contains(pcm.count))
            #expect(pcm.contains(where: { $0 != 0 }))
            ready.signal()
        })
        #expect(ready.wait(timeout: .now() + 2) == .success)
    }
}
