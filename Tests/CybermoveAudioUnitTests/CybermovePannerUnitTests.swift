import AudioToolbox
import AVFoundation
import Testing
@testable import CybermoveAudioUnit

@Suite struct CybermovePannerUnitTests {
    /// A Note On for `signal` (0 to 31) and `axis` (0 X, 1 Y, 2 Z, 3 volume) on Realtimer's channel 15.
    private func noteOn(signal: Int, axis: Int, value: UInt8) -> [UInt8] {
        [0x9E, UInt8(signal * 4 + axis), value]
    }

    /// Sends `messages` to a new unit, feeds a constant 1.0 into every input,
    /// and returns the first sample of each output.
    private func render(_ messages: [[UInt8]]) throws -> [Float] {
        let unit = try CybermovePannerUnit(componentDescription: CybermovePannerUnit.componentDescription)
        try unit.allocateRenderResources()
        let send = try #require(unit.scheduleMIDIEventBlock)
        for bytes in messages {
            bytes.withUnsafeBufferPointer { send(0, 0, bytes.count, $0.baseAddress!) }
        }

        let frames: AUAudioFrameCount = 64
        let input = try #require(AVAudioPCMBuffer(pcmFormat: unit.inputBusses[0].format, frameCapacity: frames))
        let output = try #require(AVAudioPCMBuffer(pcmFormat: unit.outputBusses[0].format, frameCapacity: frames))
        output.frameLength = frames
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
        #expect(render(&flags, &timestamp, frames, 0, output.mutableAudioBufferList, nil, pull) == noErr)

        let outputs = UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList)
        return (0..<outputs.count).map { outputs[$0].mData!.assumingMemoryBound(to: Float.self)[0] }
    }

    @Test func anInputAtTheOriginIsSpreadEquallyAtFullLoudness() throws {
        // Position 64 on each axis is 0; volume 127 is full.
        let samples = try render([
            noteOn(signal: 0, axis: 0, value: 64),
            noteOn(signal: 0, axis: 1, value: 64),
            noteOn(signal: 0, axis: 2, value: 64),
            noteOn(signal: 0, axis: 3, value: 127),
        ])
        for (channel, sample) in samples.enumerated() {
            #expect(abs(sample - Float(1.0 / 8).squareRoot()) < 1e-6, "output \(channel + 1)")
        }
    }

    @Test func anInputOnAFaceIsSilent() throws {
        // A corner, at full volume: x -63, y +63, z -63.
        let samples = try render([
            noteOn(signal: 0, axis: 0, value: 1),
            noteOn(signal: 0, axis: 1, value: 127),
            noteOn(signal: 0, axis: 2, value: 1),
            noteOn(signal: 0, axis: 3, value: 127),
        ])
        #expect(samples.allSatisfy { $0 == 0 })
    }
}
