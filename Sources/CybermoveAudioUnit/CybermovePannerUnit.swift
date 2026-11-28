import AudioToolbox
import AVFoundation
import CybermoveCore
import Synchronization

/// Cybermove as an audio unit (a music effect). Eight audio input channels are
/// panned over the eight outputs of a cube. Input channel n is driven by
/// signal n of the Cybermove system on MIDI channel 15: its position moves the
/// input towards the corners and sets its loudness (full at the origin, silent
/// on the faces of the cube), and its volume scales that. The "Volume"
/// parameter scales the whole output.
public final class CybermovePannerUnit: AUAudioUnit {
    public static let channelCount = CubeCornerLayout().outputCount
    /// The MIDI channel of the system that drives the inputs (Realtimer's default, 15).
    static let midiChannel: UInt8 = 14

    public static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_MusicEffect,
        componentSubType: fourCharCode("cmvm"),
        componentManufacturer: fourCharCode("CMov"),
        componentFlags: 0,
        componentFlagsMask: 0
    )

    /// Everything the audio and MIDI threads share. Kept behind a single lock,
    /// and read in short sections.
    private struct State {
        var decoder = CybermoveDecoder(config: CybermoveConfig(channels: [CybermovePannerUnit.midiChannel]))
        var parser = MidiParser()
        /// Gain from each input (row) to each output (column), row-major.
        var matrix = Array(repeating: 0.0, count: CybermovePannerUnit.channelCount * CybermovePannerUnit.channelCount)
        var master = 1.0
    }

    /// Shared with the render and MIDI blocks, which outlive any one access to `self`.
    /// `inputBuffer` is set only between `allocateRenderResources` and
    /// `deallocateRenderResources`, which the host never runs during a render.
    private final class Shared: @unchecked Sendable {
        let state = Mutex(State())
        var inputBuffer: AVAudioPCMBuffer?
    }

    private let shared = Shared()
    private let format: AVAudioFormat
    private var inputBusNode: AUAudioUnitBus?
    private var outputBusNode: AUAudioUnitBus?
    private var inputBusArray: AUAudioUnitBusArray?
    private var outputBusArray: AUAudioUnitBusArray?

    public override init(componentDescription: AudioComponentDescription,
                         options: AudioComponentInstantiationOptions = []) throws {
        let layout = AVAudioChannelLayout(
            layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(Self.channelCount)
        )!
        format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
            interleaved: false, channelLayout: layout
        )
        try super.init(componentDescription: componentDescription, options: options)

        inputBusNode = try AUAudioUnitBus(format: format)
        outputBusNode = try AUAudioUnitBus(format: format)
        inputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBusNode!])
        outputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBusNode!])

        let volume = AUParameterTree.createParameter(
            withIdentifier: "volume", name: "Volume", address: 0, min: 0, max: 1,
            unit: .generic, unitName: nil, flags: [.flag_IsReadable, .flag_IsWritable],
            valueStrings: nil, dependentParameters: nil
        )
        volume.value = 1
        let tree = AUParameterTree.createTree(withChildren: [volume])
        let shared = self.shared
        tree.implementorValueObserver = { _, value in
            shared.state.withLock { $0.master = Double(value) }
        }
        parameterTree = tree
    }

    public override var inputBusses: AUAudioUnitBusArray { inputBusArray! }
    public override var outputBusses: AUAudioUnitBusArray { outputBusArray! }

    public override var canProcessInPlace: Bool { false }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maximumFramesToRender) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FailedInitialization))
        }
        shared.inputBuffer = buffer
    }

    public override func deallocateRenderResources() {
        shared.inputBuffer = nil
        super.deallocateRenderResources()
    }

    /// The MIDI from the host drives the signals. The bytes are parsed here,
    /// so each message updates the decoder and then the gain matrix.
    public override var scheduleMIDIEventBlock: AUScheduleMIDIEventBlock? {
        let shared = self.shared
        return { _, _, length, bytes in
            let data = Array(UnsafeBufferPointer(start: bytes, count: length))
            shared.state.withLock { state in
                for message in state.parser.feed(data) {
                    state.decoder.apply(message)
                }
                Self.rebuildMatrix(&state)
            }
        }
    }

    /// The gain from input `i` to output `o`: the cube weights of the signal's
    /// position, times its volume.
    private static func rebuildMatrix(_ state: inout State) {
        let layout = CubeCornerLayout()
        var gains = Array(repeating: 0.0, count: layout.outputCount)
        for input in 0..<Self.channelCount {
            let signal = state.decoder.systems[0][input]
            layout.gains(at: signal.unitPosition, into: &gains)
            for output in 0..<Self.channelCount {
                state.matrix[input * Self.channelCount + output] = gains[output] * signal.unitVolume
            }
        }
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let shared = self.shared
        return { _, timestamp, frameCount, _, outputData, _, pullInput in
            guard let pullInput else { return kAudioUnitErr_NoConnection }
            let (matrix, master) = shared.state.withLock { ($0.matrix, $0.master) }
            guard let buffer = shared.inputBuffer, let inputs = buffer.floatChannelData else { return kAudioUnitErr_Uninitialized }

            var flags = AudioUnitRenderActionFlags()
            buffer.frameLength = frameCount
            let status = pullInput(&flags, timestamp, frameCount, 0, buffer.mutableAudioBufferList)
            guard status == noErr else { return status }

            let frames = Int(frameCount)
            let outputs = UnsafeMutableAudioBufferListPointer(outputData)
            for output in 0..<min(Self.channelCount, outputs.count) {
                guard let destination = outputs[output].mData?.assumingMemoryBound(to: Float.self) else { continue }
                for frame in 0..<frames { destination[frame] = 0 }
                for input in 0..<Self.channelCount {
                    let gain = Float(matrix[input * Self.channelCount + output] * master)
                    guard gain != 0 else { continue }
                    let source = inputs[input]
                    for frame in 0..<frames { destination[frame] += source[frame] * gain }
                }
            }
            return noErr
        }
    }
}

private func fourCharCode(_ text: String) -> FourCharCode {
    text.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
}
