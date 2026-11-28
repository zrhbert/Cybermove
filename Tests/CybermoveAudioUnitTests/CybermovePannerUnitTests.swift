import AudioToolbox
import AVFoundation
import Testing
@testable import CybermoveAudioUnit

@Suite struct CybermovePannerUnitTests {
    /// A Note On for `signal` (0 to 31) and `axis` (0 X, 1 Y, 2 Z, 3 volume) on Realtimer's channel 15.
    private func noteOn(signal: Int, axis: Int, value: UInt8) -> [UInt8] {
        [0x9E, UInt8(signal * 4 + axis), value]
    }

    @Test func anInputFollowsItsSignalToTheCorner() throws {
        let unit = try CybermovePannerUnit(componentDescription: CybermovePannerUnit.componentDescription)
        try unit.allocateRenderResources()
        let send = try #require(unit.scheduleMIDIEventBlock)

        // Signal 0 at the back-top-left corner: x -63, y +63, z -63 (output 6), full volume.
        for bytes in [
            noteOn(signal: 0, axis: 0, value: 1),
            noteOn(signal: 0, axis: 1, value: 127),
            noteOn(signal: 0, axis: 2, value: 1),
            noteOn(signal: 0, axis: 3, value: 127),
        ] {
            bytes.withUnsafeBufferPointer { send(0, 0, bytes.count, $0.baseAddress!) }
        }

        let frames: AUAudioFrameCount = 64
        let input = try #require(AVAudioPCMBuffer(pcmFormat: unit.inputBusses[0].format, frameCapacity: frames))
        let output = try #require(AVAudioPCMBuffer(pcmFormat: unit.outputBusses[0].format, frameCapacity: frames))
        input.frameLength = frames
        output.frameLength = frames
        // Every input channel carries a constant 1.0; only input 0 is driven.
        let pull: AURenderPullInputBlock = { _, _, _, _, data in
            for buffer in UnsafeMutableAudioBufferListPointer(data) {
                let samples = buffer.mData!.assumingMemoryBound(to: Float.self)
                for frame in 0..<Int(frames) { samples[frame] = 1 }
            }
            return noErr
        }

        var flags = AudioUnitRenderActionFlags()
        var timestamp = AudioTimeStamp()
        timestamp.mFlags = .sampleTimeValid
        let render = try #require(unit.internalRenderBlock as AUInternalRenderBlock?)
        let status = render(&flags, &timestamp, frames, 0, output.mutableAudioBufferList, nil, pull)
        #expect(status == noErr)

        let outputs = UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList)
        for channel in 0..<outputs.count {
            let samples = outputs[channel].mData!.assumingMemoryBound(to: Float.self)
            let expected: Float = channel == 5 ? 1 : 0
            #expect(abs(samples[0] - expected) < 1e-6, "output \(channel + 1)")
        }
    }
}
